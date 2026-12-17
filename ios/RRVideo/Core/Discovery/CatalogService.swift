import Foundation

/// 目录服务：provider 注册表 + 缓存 + 逐源失败隔离 + 双主源合并。
///
/// ★页面只消费 `CatalogWork`，不直接碰 provider。
/// ★单个 provider 失败只影响自己那一路，不拖垮整个首页。
actor CatalogService {
    static let shared = CatalogService()

    private let douban = DoubanProvider()
    private let tmdb = TMDBProvider()
    private let imdb = IMDbProvider()
    private let anilist = AniListProvider()

    private let listTTL: TimeInterval = 30 * 60
    private let detailTTL: TimeInterval = 7 * 24 * 3600

    private func provider(_ source: CatalogSource) -> any CatalogProvider {
        switch source {
        case .douban: return douban
        case .tmdb: return tmdb
        case .imdb: return imdb
        case .anilist: return anilist
        }
    }

    // MARK: - 片单

    /// 取一个片单的一页。缓存命中时立即返回；刷新失败时返回缓存（逐区降级）。
    func playlist(_ playlist: CatalogPlaylist, offset: Int, limit: Int, cursor: String? = nil,
                  forceRefresh: Bool = false) async -> CatalogPage {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-offlineOnboarding") {
            let rowIndex = HomeCatalog.rows.firstIndex { $0.id == playlist.id } ?? 0
            let works = (0..<min(6, limit)).map { index in
                let catalogNumber = ((rowIndex + offset + index) % 14) + 1
                return CatalogMerger.single(CatalogRecord(
                    source: .douban,
                    sourceID: "onboarding-\(playlist.id)-\(offset + index)",
                    title: String(format: "首页新片·%02d", catalogNumber),
                    year: 2026,
                    rating: 8.5,
                    kind: .movie,
                    genres: ["剧情"]
                ))
            }
            return CatalogPage(works: works, hasMore: false, total: works.count)
        }
        // 固定本地目录用于 UI 回归。绕开真实 provider 及持久缓存，保留原本的在线 mock 路径。
        if arguments.contains("-offlinePosterWall") {
            if arguments.contains("-offlinePlaylistPagination"), playlist.id == "douban.showing" {
                return offlinePaginatedPlaylist(playlist, offset: offset)
            }
            let works = (0..<min(6, limit)).map { i in
                CatalogMerger.single(CatalogRecord(source: .douban,
                    sourceID: "test-\(playlist.id)-\(offset + i)",
                    title: "\(playlist.title) 样片\(offset + i)号", year: 2025, kind: .movie))
            }
            return CatalogPage(works: works, hasMore: false, total: works.count)
        }
        #endif
        var key = "playlist|\(playlist.id)|\(offset)|\(limit)"
        if let season = playlist.query.season, let year = playlist.query.seasonYear {
            key += "|\(season)|\(year)"
        }
        if let cursor { key += "|\(cursor)" }
        if !forceRefresh, let cached = CatalogCache.shared.read(key, as: CachedPage.self, ttl: listTTL) {
            return cached.page
        }
        do {
            var page: CatalogPage
            if playlist.source == .imdb {
                page = try await imdb.fetch(playlist.query, offset: offset, limit: limit, cursor: cursor)
            } else {
                page = try await provider(playlist.source).fetch(playlist.query, offset: offset, limit: limit)
            }
            // IMDb / AniList：英文、日文条目先用豆瓣换成中文条目（查不到就保留原文 + 「译」）。
            if playlist.source == .imdb || playlist.source == .anilist {
                page.works = await chineseRecords(page.works)
            }
            CatalogCache.shared.write(key, CachedPage(page: page))
            return page
        } catch {
            if let stale = CatalogCache.shared.read(key, as: CachedPage.self, ttl: 7 * 24 * 3600) {
                return stale.page
            }
            return .empty
        }
    }

    #if DEBUG
    private func offlinePaginatedPlaylist(_ playlist: CatalogPlaylist, offset: Int) -> CatalogPage {
        let slots: [Int]
        switch offset {
        case 0: slots = [0, 1, 3, 4, 5]  // 原始位置 2 没有可展示的作品。
        case 6: slots = [4, 7, 8, 9]     // 下一页重复返回第 4 条。
        default: return .empty
        }
        let works = slots.map { slot in
            let sourceList = slot == 0 ? "douban.weekly" : playlist.id
            let title = slot == 0 ? "一周口碑榜" : playlist.title
            var work = CatalogMerger.single(CatalogRecord(source: .douban,
                sourceID: "test-\(sourceList)-\(slot)", title: "\(title) 样片\(slot)号",
                year: 2025, rating: 7.5, kind: .movie, genres: slot == 3 ? ["爱情"] : ["剧情"]))
            work.rank = slot + 1
            return work
        }
        return CatalogPage(works: works, hasMore: offset == 0, total: 10,
                           nextOffset: offset == 0 ? 6 : nil)
    }
    #endif

    // MARK: - 发现（类型 / 年代 / 地区）

    /// 双主源发现：TMDB 为主，豆瓣补充；TMDB 失败时整页回退豆瓣。
    ///
    /// `kind` 为 nil 时按电影取（「为你推荐 → 全部」没有指定内容形态时）。
    func discover(kind: CatalogKind?, genres: [String] = [], regions: [String] = [],
                  yearFrom: Int? = nil, yearTo: Int? = nil,
                  offset: Int, limit: Int, sort: String = "S") async -> CatalogPage {
        let kind = kind ?? .movie
        var tmdbQuery = CatalogQuery(source: .tmdb)
        tmdbQuery.kind = kind
        tmdbQuery.genres = genres
        tmdbQuery.regions = regions
        tmdbQuery.yearFrom = yearFrom
        tmdbQuery.yearTo = yearTo
        tmdbQuery.sort = sort

        let key = "discover|\(kind.rawValue)|\(genres.joined(separator: ","))|\(regions.joined(separator: ","))|\(yearFrom ?? 0)|\(yearTo ?? 0)|\(sort)|\(offset)"
        if let cached = CatalogCache.shared.read(key, as: CachedPage.self, ttl: listTTL) {
            return cached.page
        }

        if TMDBProvider.Credentials.isConfigured {
            if let page = try? await provider(.tmdb).fetch(tmdbQuery, offset: offset, limit: limit) {
                CatalogCache.shared.write(key, CachedPage(page: page))
                return page
            }
        }

        // 回退豆瓣：内容形态 + 题材 + 地区 + 年份
        var doubanQuery = CatalogQuery(source: .douban)
        doubanQuery.kind = kind
        doubanQuery.genres = genres
        doubanQuery.regions = regions
        doubanQuery.yearFrom = yearFrom
        doubanQuery.yearTo = yearTo
        doubanQuery.sort = sort
        do {
            let page = try await provider(.douban).fetch(doubanQuery, offset: offset, limit: limit)
            CatalogCache.shared.write(key, CachedPage(page: page))
            return page
        } catch {
            if let stale = CatalogCache.shared.read(key, as: CachedPage.self, ttl: 7 * 24 * 3600) {
                return stale.page
            }
            return .empty
        }
    }

    /// 按片单取一页（类型/年代/片单页共用）。
    func page(for playlist: CatalogPlaylist, offset: Int, limit: Int, cursor: String? = nil) async -> CatalogPage {
        await self.playlist(playlist, offset: offset, limit: limit, cursor: cursor)
    }

    // MARK: - 详情

    func detail(for work: CatalogWork) async -> CatalogWork {
        let key = "detail|\(work.id)"
        if let cached = CatalogCache.shared.read(key, as: CatalogWork.self, ttl: detailTTL) {
            return cached
        }
        var records = work.sources
        for index in records.indices {
            let record = records[index]
            guard record.source == .douban || record.source == .tmdb else { continue }
            if let enriched = try? await provider(record.source).detail(record) {
                records[index] = enriched
            }
        }
        var updated = CatalogMerger.build(records)
        updated.rank = work.rank
        CatalogCache.shared.write(key, updated)
        return updated
    }

    // MARK: - 中文补全

    /// 中文桥接缓存：`源:ID` → 豆瓣条目（或「确认没有」）。内存 + 跨行共享，
    /// 首页有 IMDb Top 250 / IMDb 热门 / 当季新番三行，同一部片可能出现在多行，
    /// 不能每行都去豆瓣查一遍。负结果也缓存（一段时间内不重复打豆瓣）。
    private var bridgeCache: [String: BridgedEntry] = [:]
    private let bridgeTTL: TimeInterval = 7 * 24 * 3600
    /// 豆瓣限流后的整体冷却（秒）。限流期间所有行都不再尝试桥接 ——
    /// 否则 3 个 IMDb/AniList 行 × 每行 8 条 × 2 请求会把配额越打越死。
    private var bridgeCooldownUntil = Date.distantPast
    private let bridgeCooldown: TimeInterval = 180

    struct BridgedEntry: Sendable {
        var record: CatalogRecord?
        var storedAt: Double
    }

    /// IMDb / AniList：先用豆瓣反查中文条目，查到就**整条换成中文元信息**。
    ///
    /// 为什么不是「补字段」而是「换记录」：
    ///   - 用户要的是「以中文片名和中文信息展示」；
    ///   - 豆瓣条目自带中文片名、中文题材、中文地区、中文简介与可用的封面；
    ///   - 片源站点检索也以中文名为主 —— 换成中文标题后，点海报找源的成功率更高；
    ///   - 换掉之后首页去重（`CatalogIdentity`）能按豆瓣 subject ID 认出「这就是 Top 250 里那部」。
    ///
    /// 反查并发进行（豆瓣闸门保证不会把请求一次全打出去）。
    /// 查不到时保留原记录，由端侧翻译兜底（卡片仍带「译」标记）。
    ///
    /// ★时间预算：首页 IMDb 行原本要等这 50 条全部反查完才上屏，豆瓣限流时能把首屏
    ///   拖到半分钟。这里给反查设 12 秒总预算，超时还没回来的条目先按原文上屏，
    ///   下次刷新会命中缓存（或重新补查）。
    ///
    /// ★**每行只查一小批**（默认 8 条）：豆瓣匿名配额按 IP 计，IMDb 一行 50 条 × 2 个请求
    ///   实测会连续 403，恢复要几分钟。第一批只解决最靠前的几条（用户最先看到的），
    ///   其余先按原文 + 「译」上屏；命中结果进 `bridgeCache` 保留 7 天，
    ///   后续刷新/再看这一行时这批已经缓存，可以继续往前推进。
    private func chineseRecords(_ works: [CatalogWork]) async -> [CatalogWork] {
        // 豆瓣刚限流过：这一轮整行不再尝试，直接按原文 + 「译」上屏。
        guard Date() >= bridgeCooldownUntil else {
            return works.map { work in
                var copy = work
                copy.titleIsTranslated = !TextCJK.contains(work.title)
                return copy
            }
        }
        let budget = 8
        var bridged: [Int: CatalogRecord?] = [:]
        let deadline = Date().addingTimeInterval(12)
        await withTaskGroup(of: (Int, CatalogRecord?).self) { group in
            for (index, work) in works.prefix(budget).enumerated() {
                guard let record = work.sources.first else { continue }
                group.addTask {
                    (index, await self.chineseRecord(for: record))
                }
            }
            for await (index, record) in group {
                bridged[index] = record
                if Date() > deadline {
                    group.cancelAll()
                    break
                }
            }
        }
        var output: [CatalogWork] = []
        for (index, work) in works.enumerated() {
            guard let record = work.sources.first else { output.append(work); continue }
            // ① 本次窗口内的结果（nil = 确认查不到）；② 之前刷新留下的缓存；
            // ③ 都没有：保留原文，由端侧翻译兜底。
            let bridgedRecord: CatalogRecord?
            if let value = bridged[index] {
                bridgedRecord = value
            } else {
                bridgedRecord = cachedBridge(for: record)
            }
            output.append(applyBridged(bridgedRecord, to: work, original: record))
        }
        return output
    }

    /// 单条反查（先看缓存）。`nil` = 确认查不到。
    ///
    /// 顺序（2026-12-13 线上实测后调整）：
    ///   ① IMDb 条目且配了 TMDB 凭据：`/find/{tt}` 直接给中文标题 + 中文元信息 → 用一个中文名；
    ///   ② 豆瓣 `subject_suggest`：前缀检索，命中时干净（`Frieren` → 《葬送的芙莉莲》）；
    ///   ③ 豆瓣 `search/subjects`：跨语言相关性检索；对纯英文标题经常只给同名外文条目，
    ///      所以要求「唯一候选 + 年份 + 候选标题含中文」三重闸门。
    private func chineseRecord(for record: CatalogRecord) async -> CatalogRecord? {
        let key = "\(record.source.rawValue):\(record.sourceID)"
        if let cached = cachedBridge(for: record) { return cached }

        var queries: [String] = record.aliases.filter { !$0.hasPrefix("MyAnimeList#") }
        queries.append(record.title)
        queries.append(record.originalTitle)

        // ① IMDb → TMDB `/find`：拿中文名当新的查询词（TMDB 也能直接给整条中文记录）。
        var tmdbRecord: CatalogRecord?
        if let imdbID = record.imdbID ?? (record.source == .imdb ? record.sourceID : nil),
           !imdbID.isEmpty,
           let hit = try? await tmdb.findByExternalID(imdbID) {
            tmdbRecord = hit
            if CatalogIdentity.hasCJK(hit.title) {
                queries.insert(hit.title, at: 0)
            }
        }

        var hit: CatalogRecord?
        var unreliable = false
        for query in queries.prefix(3) where !query.trimmingCharacters(in: .whitespaces).isEmpty {
            do {
                if let found = try await douban.bridge(query: query, kind: record.kind,
                                                       year: record.year, season: seasonOf(record)) {
                    hit = found
                    break
                }
            } catch {
                // 限流 / 网络错误：这次的结果不可信，不能写进「确认查不到」的负缓存。
                unreliable = true
                if case CatalogError.throttled = error {
                    bridgeCooldownUntil = max(bridgeCooldownUntil,
                                              Date().addingTimeInterval(bridgeCooldown))
                    break
                }
                if case CatalogError.unavailable(let message) = error,
                   message.contains("403") || message.contains("418") {
                    bridgeCooldownUntil = max(bridgeCooldownUntil,
                                              Date().addingTimeInterval(bridgeCooldown))
                    break
                }
            }
        }
        // 豆瓣实在没有：退回 TMDB 的中文记录（元信息可能不如豆瓣全，但标题是中文的）。
        if hit == nil, let tmdbRecord, CatalogIdentity.hasCJK(tmdbRecord.title) {
            hit = tmdbRecord
        }
        // ★确认查不到才缓存负结果；限流导致的失败不缓存，下次刷新会再试。
        if hit != nil || !unreliable {
            bridgeCache[key] = BridgedEntry(record: hit, storedAt: Date().timeIntervalSince1970)
        }
        return hit
    }

    private func seasonOf(_ record: CatalogRecord) -> Int {
        let title = CatalogIdentity.title(record.title)
        return title.season > 0 ? title.season
            : CatalogIdentity.seasonNumber(in: record.title) ?? 0
    }

    /// 缓存里最近 7 天的桥接结果（含「确认查不到」）。
    private func cachedBridge(for record: CatalogRecord) -> CatalogRecord? {
        let key = "\(record.source.rawValue):\(record.sourceID)"
        guard let entry = bridgeCache[key],
              Date().timeIntervalSince1970 - entry.storedAt < bridgeTTL else { return nil }
        return entry.record
    }

    /// 用豆瓣记录替换原条目：标题/元信息全部换成中文，原名与英文别名保留，
    /// 原来源（IMDb / AniList）仍留在 `sources` 里（详情页多源评分不受影响）。
    private func applyBridged(_ bridged: CatalogRecord?, to work: CatalogWork,
                              original: CatalogRecord) -> CatalogWork {
        guard let bridged else {
            var copy = work
            copy.titleIsTranslated = !TextCJK.contains(work.title)
            return copy
        }
        var records = work.sources
        if records.isEmpty { records = [original] }
        records.append(bridged)
        var updated = CatalogMerger.build(records)
        updated.rank = work.rank
        updated.titleIsTranslated = false
        // 海报：豆瓣封面优先，原来源海报留作备选。
        if !bridged.poster.isEmpty { updated.poster = bridged.poster }
        if !original.poster.isEmpty, updated.poster != original.poster,
           !updated.posterAlternates.contains(original.poster) {
            updated.posterAlternates.append(original.poster)
        }
        return updated
    }


    /// 清掉中文桥接缓存：只有「换一批推荐」这类用户主动刷新时才调，
    /// 让下次取 IMDb / AniList 行重新去豆瓣反查（可能补上之前没查到的条目）。
    func clearBridgeCache() {
        bridgeCache.removeAll()
        bridgeCooldownUntil = Date.distantPast
    }

    // MARK: - 缓存载体

    struct CachedPage: Codable, Sendable {
        var works: [CatalogWork]
        var hasMore: Bool
        var total: Int?
        var nextOffset: Int?
        var nextCursor: String?

        init(page: CatalogPage) {
            works = page.works
            hasMore = page.hasMore
            total = page.total
            nextOffset = page.nextOffset
            nextCursor = page.nextCursor
        }

        var page: CatalogPage {
            CatalogPage(works: works, hasMore: hasMore, total: total, nextOffset: nextOffset, nextCursor: nextCursor)
        }
    }
}
