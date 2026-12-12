import Foundation

/// 目录条目 → 可播放条目的桥。
///
/// 纪律：
///   - 点击时才解析；不预解析整屏（12 张 × 12 源 = 144 次搜索）。
///   - 当前源优先，找到 2 个高置信匹配即停止；结果正负都缓存（正 24h / 负 6h）。
///   - 标题 + 年份 + 类型 + 季号四重校验；低置信只展示候选，不自动跳转。
actor CatalogResolver {
    static let shared = CatalogResolver()

    struct Match: Identifiable, Sendable {
        var id: String { "\(siteKey)|\(movie.vodId)" }
        /// 站点 key 而不是整个 `Site`：缓存里不能存凭据，调用方用 `store.site(for:)` 再解析。
        var siteKey: String
        var movie: Movie
        var score: Double
    }

    struct Outcome: Sendable {
        var matches: [Match] = []
        var tried: Int = 0
        var failed: Int = 0
        var fromCache = false
    }

    private struct Stored: Codable, Sendable {
        var matches: [StoredMatch]
        var storedAt: Double
    }

    private struct StoredMatch: Codable, Sendable {
        var siteKey: String
        var movie: Movie
        var score: Double
    }

    private let prefix = "catalogresolve_v1|"
    private let positiveTTL: TimeInterval = 24 * 3600
    private let negativeTTL: TimeInterval = 6 * 3600

    /// 解析缓存的状态（三态，供「只看可播放」区分「没解析过」与「确认没有」）。
    enum CacheState: Sendable {
        /// 没有缓存或已过期：不知道能不能播。
        case unknown
        /// 有缓存但为空：上次确实搜过、没有命中（负缓存 6h 内）。
        case none
        /// 有命中：可直接进详情。
        case matches([Match])
    }

    func cacheState(for work: CatalogWork) -> CacheState {
        guard let entry = MetaCache.value("\(prefix)\(work.id)", as: Stored.self) else { return .unknown }
        let ttl = entry.matches.isEmpty ? negativeTTL : positiveTTL
        guard Date().timeIntervalSince1970 - entry.storedAt < ttl else { return .unknown }
        guard !entry.matches.isEmpty else { return .none }
        return .matches(entry.matches.map {
            Match(siteKey: $0.siteKey, movie: $0.movie, score: $0.score)
        })
    }

    /// 已缓存的匹配（命中即直接进详情，不弹半屏）。负缓存与无缓存都返回 nil。
    func cachedMatches(for work: CatalogWork) -> [Match]? {
        if case .matches(let list) = cacheState(for: work) { return list }
        return nil
    }

    /// 跨源搜索。`onProgress` 每完成一个源回调一次，供半屏页显示进度。
    func resolve(_ work: CatalogWork,
                 sites: [Site],
                 onProgress: (@Sendable (Int, Int) -> Void)? = nil) async -> Outcome {
        var outcome = Outcome()
        if let cached = cachedMatches(for: work) {
            outcome.matches = cached
            outcome.fromCache = true
            return outcome
        }
        let queries = searchQueries(for: work)
        guard !queries.isEmpty else { return outcome }

        var best: [Match] = []
        var seenKeys: Set<String> = []
        var attempted = 0
        var failed = 0

        await withTaskGroup(of: (Site, Result<[Movie], Error>).self) { group in
            for site in sites {
                let keyword = queries[0]
                group.addTask {
                    do {
                        let page = try await SourceService().search(site: site, keyword: keyword, page: 1)
                        return (site, .success(page.list))
                    } catch {
                        return (site, .failure(error))
                    }
                }
            }
            for await (site, result) in group {
                attempted += 1
                switch result {
                case .success(let list):
                    var scanned = list
                    for extra in queries.dropFirst() where !extra.isEmpty {
                        if scanned.count >= 12 { break }
                        if let page = try? await SourceService().search(site: site, keyword: extra, page: 1) {
                            scanned.append(contentsOf: page.list)
                        }
                    }
                    let hits = scan(scanned, work: work)
                    if let hit = hits.first, !seenKeys.contains(site.key) {
                        seenKeys.insert(site.key)
                        best.append(hit)
                    }
                case .failure:
                    failed += 1
                }
                onProgress?(attempted, sites.count)
                if best.count >= 2 { break }
            }
        }

        best.sort { $0.score > $1.score }
        outcome.matches = Array(best.prefix(2))
        outcome.tried = attempted
        outcome.failed = failed
        store(outcome.matches, for: work)
        return outcome
    }

    // MARK: - 匹配评分

    /// 站内扫描：先按片名找到候选，再靠年份/类型/季号打分。
    func scan(_ list: [Movie], work: CatalogWork) -> [Match] {
        var hits: [Match] = []
        for movie in list where !movie.name.isEmpty {
            let score = score(movie: movie, work: work)
            if score >= 0.5 {
                hits.append(Match(siteKey: movie.siteKey, movie: movie, score: score))
            }
        }
        hits.sort { $0.score > $1.score }
        return hits
    }

    private func score(movie: Movie, work: CatalogWork) -> Double {
        let targets = normalizedTitles(work)
        guard !targets.isEmpty else { return 0 }
        let candidate = TitleMeta.normalized(movie.name)
        guard !candidate.isEmpty else { return 0 }
        var best = 0.0
        for (title, isPrimary) in targets {
            let key = TitleMeta.normalized(title)
            guard !key.isEmpty else { continue }
            if candidate == key {
                best = max(best, isPrimary ? 0.55 : 0.45)
            } else if TitleKey.seriesKey(movie.name).nonEmptyEquals(TitleKey.seriesKey(title)) {
                best = max(best, 0.45)
            } else if candidate.contains(key) || key.contains(candidate) {
                let shorter = min(candidate.count, key.count)
                if shorter >= 2, abs(candidate.count - key.count) <= 3 {
                    best = max(best, 0.2)
                }
            }
        }
        guard best > 0 else { return 0 }

        // 年份
        let movieYear = TitleMeta.year(movie)
        if let workYear = work.year, movieYear > 0 {
            if movieYear == workYear { best += 0.2 }
            else if abs(movieYear - workYear) <= 1 { best += 0.1 }
            else { best -= 0.1 }
        } else {
            best += 0.08
        }

        // 类型
        let typeText = movie.typeName
        let kindWords: [String]
        switch work.kind {
        case .movie: kindWords = ["电影", "影片", "片"]
        case .tv: kindWords = ["剧", "连续剧", "电视剧"]
        case .anime: kindWords = ["动画", "动漫", "番"]
        case .variety: kindWords = ["综艺", "真人秀"]
        case .documentary: kindWords = ["纪录"]
        }
        if !typeText.isEmpty, kindWords.contains(where: { typeText.contains($0) }) { best += 0.1 }

        // 季号：电视/动画类没有季号时默认第 1 季，出现更高季给低分。
        if work.kind == .tv || work.kind == .anime {
            let season = max(1, TitleKey.seasonOf(movie.name))
            if season > 1 { best -= 0.12 }
        }
        return min(1.0, max(0, best))
    }

    private func normalizedTitles(_ work: CatalogWork) -> [(String, Bool)] {
        var output: [(String, Bool)] = [(work.title, true)]
        for alias in work.aliases where !alias.isEmpty {
            if !output.contains(where: { $0.0 == alias }) { output.append((alias, false)) }
        }
        if !work.originalTitle.isEmpty, !output.contains(where: { $0.0 == work.originalTitle }) {
            output.append((work.originalTitle, false))
        }
        return output
    }

    private func searchQueries(for work: CatalogWork) -> [String] {
        var queries: [String] = []
        func push(_ value: String) {
            // MyAnimeList# 编号是给相似推荐/人工参考用的，不做搜索词。
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.hasPrefix("MyAnimeList#") else { return }
            if !text.isEmpty, !queries.contains(text) { queries.append(text) }
        }
        push(work.title)
        push(TitleKey.displayBase(work.title))
        if !work.originalTitle.isEmpty { push(work.originalTitle) }
        // AniList 的英文名是罗马音，下一步的日文名交给别名。
        for alias in work.aliases where !queries.contains(alias) { push(alias) }
        return Array(queries.prefix(3))
    }

    private func store(_ matches: [Match], for work: CatalogWork) {
        let stored = Stored(matches: matches.map { StoredMatch(siteKey: $0.siteKey, movie: $0.movie, score: $0.score) },
                           storedAt: Date().timeIntervalSince1970)
        MetaCache.store("\(prefix)\(work.id)", stored)
        MetaCache.trim(prefix: prefix, keep: 300)
    }
}

private extension String {
    var nonEmptyEquals: (String) -> Bool {
        return { other in !self.isEmpty && other == self }
    }
}
