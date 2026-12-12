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
    func playlist(_ playlist: CatalogPlaylist, offset: Int, limit: Int,
                  forceRefresh: Bool = false) async -> CatalogPage {
        let key = "playlist|\(playlist.id)|\(offset)|\(limit)"
        if !forceRefresh, let cached = CatalogCache.shared.read(key, as: CachedPage.self, ttl: listTTL) {
            return cached.page
        }
        do {
            let page = try await provider(playlist.source).fetch(playlist.query, offset: offset, limit: limit)
            var works = page.works
            // IMDb 英文榜单 + AniList 日文标题：用 TMDB 反查中文标题/海报（不阻塞失败）。
            if playlist.source == .imdb || playlist.source == .anilist {
                works = await localize(works)
            }
            let result = CatalogPage(works: works, hasMore: page.hasMore, total: page.total)
            CatalogCache.shared.write(key, CachedPage(page: result))
            return result
        } catch {
            if let stale = CatalogCache.shared.read(key, as: CachedPage.self, ttl: 7 * 24 * 3600) {
                return stale.page
            }
            return .empty
        }
    }

    /// 首页「精选」需要的多路片单并发取；每一路独立失败。
    func playlists(_ lists: [CatalogPlaylist], limit: Int = 20,
                   forceRefresh: Bool = false) async -> [String: CatalogPage] {
        var output: [String: CatalogPage] = [:]
        await withTaskGroup(of: (String, CatalogPage).self) { group in
            for playlist in lists {
                group.addTask {
                    (playlist.id, await self.playlist(playlist, offset: 0, limit: limit,
                                                      forceRefresh: forceRefresh))
                }
            }
            for await (id, page) in group {
                output[id] = page
            }
        }
        return output
    }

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
    func page(for playlist: CatalogPlaylist, offset: Int, limit: Int) async -> CatalogPage {
        await self.playlist(playlist, offset: offset, limit: limit)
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

    /// IMDb / AniList 的英文/日文条目：用 TMDB `find` / 搜索补中文。
    private func localize(_ works: [CatalogWork]) async -> [CatalogWork] {
        guard TMDBProvider.Credentials.isConfigured else {
            return works.map { work in
                var copy = work
                copy.titleIsTranslated = !TextCJK.contains(work.title)
                return copy
            }
        }
        var output: [CatalogWork] = []
        for work in works {
            var record = work.sources.first
            // 反查只用 IMDb ID；AniList 的 MAL 编号进搜索词（见 CatalogResolver），不做 find。
            if let imdbID = record?.imdbID, !imdbID.isEmpty,
               let hit = try? await tmdb.findByExternalID(imdbID) {
                record = mergeRecords(hit, record)
            }
            var updated = work
            if let record, TextCJK.contains(record.title) {
                updated.title = record.title
                updated.titleIsTranslated = false
                if updated.poster.isEmpty, !record.poster.isEmpty { updated.poster = record.poster }
            }
            output.append(updated)
        }
        return output
    }

    private func mergeRecords(_ tmdb: CatalogRecord, _ existing: CatalogRecord?) -> CatalogRecord {
        guard let existing else { return tmdb }
        var merged = tmdb
        merged.aliases = existing.aliases + tmdb.aliases
        if merged.rating == nil { merged.rating = existing.rating }
        if merged.intro.isEmpty { merged.intro = existing.intro }
        return merged
    }

    // MARK: - 缓存载体

    struct CachedPage: Codable, Sendable {
        var works: [CatalogWork]
        var hasMore: Bool
        var total: Int?

        init(page: CatalogPage) {
            works = page.works
            hasMore = page.hasMore
            total = page.total
        }

        var page: CatalogPage {
            CatalogPage(works: works, hasMore: hasMore, total: total)
        }
    }
}
