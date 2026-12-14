import Foundation

/// 目录条目 → 可播放条目的桥。
///
/// 纪律：
///   - 点击时才解析；不预解析整屏（12 张 × 12 源 = 144 次搜索）。
///   - **按源质量分批**：`SourcePlanner.ranked` 已经把源按健康分（延迟 / 吞吐 / 成功率先验）排好，
///     这里按设置里的并发数（`searchConcurrency`）切成一批一批发出去 —— 第一批没出结果才发第二批，
///     出够 2 个高置信匹配就停。源很多时不会一次全打出去，也不会只打第一批就放弃。
///   - **结果增量回传**：每有一条命中就立刻 `onUpdate`，UI 边搜边显示，不等整轮结束。
///   - 标题 + 年份 + 类型 + 季号四重校验；低置信只展示候选，不自动跳转。
///   - 结果正负都缓存（正 24h / 负 6h）。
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
        /// 实际搜过的源数（含失败）。
        var tried: Int = 0
        /// 其中失败的源数。
        var failed: Int = 0
        var fromCache = false
        /// 是否因为已够 2 个命中而提前收工（UI 据此显示「已找到足够来源」）。
        var stoppedEarly = false
    }

    /// 解析过程的一次快照，边搜边推给 UI。
    struct Progress: Sendable {
        var matches: [Match]
        /// 已经搜完的源数。
        var tried: Int
        /// 这一轮计划要搜多少个源（`sites` 的总数）。
        var total: Int
        /// 当前批次序号（从 1 开始）与总批次数。
        var batch: Int
        var batches: Int
        /// 正在搜的源名（给 UI 显示“正在查 XX”）。
        var running: [String]
        var finished: Bool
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

    /// 找到这么多个高置信来源就收工（再多也只是噪音）。
    private let enoughMatches = 2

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

    // MARK: - 解析（分批 + 增量）

    /// 跨源搜索。`onUpdate` 每搜完一个源就回调一次（含增量命中），供半屏页边搜边显示。
    ///
    /// `sites` 的顺序就是搜索顺序 —— 调用方应传 `SourcePlanner` 已排好序的列表
    /// （`AppStore.searchableSites` 就是）。批次大小由 `batchSize`（设置里的并发数）决定。
    func resolve(_ work: CatalogWork,
                 sites: [Site],
                 batchSize: Int = 8,
                 onUpdate: (@Sendable (Progress) -> Void)? = nil) async -> Outcome {
        var outcome = Outcome()
        if let cached = cachedMatches(for: work) {
            outcome.matches = cached
            outcome.fromCache = true
            outcome.tried = sites.count
            onUpdate?(Progress(matches: cached, tried: sites.count, total: sites.count,
                               batch: 1, batches: 1, running: [], finished: true))
            return outcome
        }
        let queries = searchQueries(for: work)
        guard !queries.isEmpty, !sites.isEmpty else {
            onUpdate?(Progress(matches: [], tried: 0, total: sites.count,
                               batch: 1, batches: 1, running: [], finished: true))
            return outcome
        }

        let chunk = max(1, min(batchSize, sites.count))
        let batches = Int(ceil(Double(sites.count) / Double(chunk)))
        var best: [Match] = []
        var seenKeys: Set<String> = []
        var attempted = 0
        var failed = 0
        // 首次有候选再准备，跨源复用，不挡首批请求或别名回退。
        lazy var targets = matchTargets(for: work)

        for batchIndex in 0..<batches {
            if Task.isCancelled { break }
            if best.count >= enoughMatches {
                outcome.stoppedEarly = true
                break
            }
            let slice = sites[batchIndex * chunk ..< min(sites.count, (batchIndex + 1) * chunk)]
            // 记录「这一批还在查的源」，按 siteKey 与源名一起比对（同名源不能互相顶掉）。
            var runningNames: [String] = slice.map(\.presentableName)

            await withTaskGroup(of: (Site, Result<[Movie], Error>).self) { group in
                for site in slice {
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
                    if let index = runningNames.firstIndex(of: site.presentableName) {
                        runningNames.remove(at: index)
                    }
                    switch result {
                    case .success(let list):
                        var scanned = list
                        for extra in queries.dropFirst() where !extra.isEmpty {
                            if scanned.count >= 12 { break }
                            if let page = try? await SourceService().search(site: site, keyword: extra, page: 1) {
                                scanned.append(contentsOf: page.list)
                            }
                        }
                        if !scanned.isEmpty, let hit = scan(scanned, work: work, targets: targets).first,
                           seenKeys.insert(site.key).inserted {
                            best.append(hit)
                            best.sort { $0.score > $1.score }
                        }
                    case .failure:
                        failed += 1
                    }
                    onUpdate?(Progress(matches: Array(best.prefix(enoughMatches)),
                                       tried: attempted, total: sites.count,
                                       batch: batchIndex + 1, batches: batches,
                                       running: runningNames,
                                       finished: false))
                    // 够数就收工：跳出 `for await` 前必须 `group.cancelAll()` ——
                    // 跳出循环**不会**自动取消子任务，group 仍会等它们跑完；主动取消才能让
                    // 用户不必等慢源。
                    if best.count >= enoughMatches {
                        group.cancelAll()
                        break
                    }
                }
            }
            // 批次结束：够数了下一次循环会 break，不满就继续下一批。
        }

        outcome.matches = Array(best.prefix(enoughMatches))
        outcome.tried = attempted
        outcome.failed = failed
        if best.count >= enoughMatches { outcome.stoppedEarly = true }
        // ★被取消（半屏关掉、换条目）时不写缓存：只搜过一小半的结果会变成 6 小时负缓存，
        //   下一轮会直接拿到「没有来源」的旧结论。缓存只由完整跑完的搜索写。
        if !Task.isCancelled {
            store(outcome.matches, for: work)
        }
        onUpdate?(Progress(matches: outcome.matches, tried: attempted, total: sites.count,
                           batch: batches, batches: batches, running: [], finished: true))
        return outcome
    }

    // MARK: - 匹配评分

    /// 站内扫描：先按片名找到候选，再靠年份/类型/季号打分。
    func scan(_ list: [Movie], work: CatalogWork) -> [Match] {
        guard !list.isEmpty else { return [] }
        return scan(list, work: work, targets: matchTargets(for: work))
    }

    private func scan(_ list: [Movie], work: CatalogWork, targets: [Target]) -> [Match] {
        guard !targets.isEmpty else { return [] }
        var hits: [Match] = []
        for movie in list where !movie.name.isEmpty {
            let score = score(movie: movie, work: work, targets: targets)
            if score >= 0.5 {
                hits.append(Match(siteKey: movie.siteKey, movie: movie, score: score))
            }
        }
        hits.sort { $0.score > $1.score }
        return hits
    }

    private func score(movie: Movie, work: CatalogWork, targets: [Target]) -> Double {
        let candidate = TitleMeta.normalized(movie.name)
        guard !candidate.isEmpty else { return 0 }
        lazy var candidateSeries = TitleKey.seriesKey(movie.name)
        var best = 0.0
        for target in targets {
            let key = target.key
            if candidate == key {
                best = max(best, target.isPrimary ? 0.55 : 0.45)
            } else if !target.series.isEmpty, candidateSeries == target.series {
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

    private typealias Target = (title: String, key: String, series: String, isPrimary: Bool)

    private func matchTargets(for work: CatalogWork) -> [Target] {
        var targets: [Target] = []
        func add(_ title: String, primary: Bool = false) {
            guard !title.isEmpty, !targets.contains(where: { $0.title == title }) else { return }
            let key = TitleMeta.normalized(title)
            targets.append((title, key, key.isEmpty ? "" : TitleKey.seriesKey(title), primary))
        }
        add(work.title, primary: true)
        for alias in work.aliases { add(alias) }
        add(work.originalTitle)
        // 先按原文去重，再排除空键；同一归一名可能对应不同的系列键。
        targets.removeAll { $0.key.isEmpty }
        return targets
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
