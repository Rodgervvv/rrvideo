import Foundation

/// 豆瓣目录 provider（非官方公开接口，已被 App 的 `MetaService` 使用多年）。
///
/// 端点分工（见 DESIGN.md §6.2）：
///   - `subject_collection/{id}/items`：策划片单与榜单。★TV 聚合片单没有封面字段，
///     所以优先用标签列表；collection 只用于电影榜与 `show_hot`。
///   - `j/search_subjects`：标签列表（有封面、可翻页、可排序）。
///   - `j/new_search_subjects`：组合检索（内容形态 + 题材 + 年份）。
///   - `rexxar/api/v2/{movie|tv}/{id}`：条目详情。
struct DoubanProvider: CatalogProvider {
    let source: CatalogSource = .douban
    private let gate = RequestGate(minimumGap: 0.6)

    private static let referer = "https://movie.douban.com/"
    private static let headers = [
        "Referer": referer,
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    ]

    // MARK: - 入口

    func fetch(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        if let collectionID = query.collectionID {
            return try await collection(collectionID, offset: offset, limit: limit)
        }
        // ★组合检索只用于「内容形态 + 题材 + 地区 + 年份」的发现；
        //   主题标签（冷门佳片/治愈）走标签列表 —— 组合检索把它们当内容形态拼进
        //   `tags=电影, 冷门佳片`，豆瓣会返回空。
        if !query.genres.isEmpty || !query.regions.isEmpty || query.yearFrom != nil {
            return try await discover(query, offset: offset, limit: limit)
        }
        return try await tagList(query, offset: offset, limit: limit)
    }

    // MARK: - 策划片单

    private func collection(_ id: String, offset: Int, limit: Int) async throws -> CatalogPage {
        let count = min(50, limit)
        let url = "https://m.douban.com/rexxar/api/v2/subject_collection/\(id)/items"
            + "?start=\(offset)&count=\(count)"
        let json = try await CatalogHTTP.json(url, headers: ["Referer": "https://m.douban.com/"],
                                              gate: gate)
        guard let root = json as? [String: Any], let items = root.array("subject_collection_items") else {
            throw CatalogError.badResponse
        }
        let total = root.int("total")
        let works = items.compactMap { item -> CatalogRecord? in
            guard let dict = item as? [String: Any] else { return nil }
            let title = dict.str("title")
            guard !title.isEmpty else { return nil }
            let id = dict.str("id")
            let uri = dict.str("uri")
            let sourceID: String
            if !id.isEmpty {
                sourceID = id
            } else if !uri.isEmpty {
                sourceID = uri.components(separatedBy: "/").last ?? ""
            } else { return nil }
            let rating = dict.dict("rating")?.double("value")
            let cover = dict.str("cover_url")
            let card = dict.str("card_subtitle")
            let parsed = Self.parseCardSubtitle(card)
            let record = CatalogRecord(
                source: .douban, sourceID: sourceID, title: title,
                originalTitle: dict.str("original_title"),
                year: parsed.year,
                poster: cover,
                rating: rating,
                ratingCount: dict.dict("rating")?.int("count"),
                kind: Self.kind(fromURI: uri, card: card),
                genres: parsed.genres,
                regions: parsed.regions,
                intro: dict.str("description"))
            return record
        }
        let nextOffset = offset + works.count
        let hasMore = works.count >= 1 && nextOffset < (total ?? (offset + works.count + 1))
        // 榜单/片单带名次：`rank` 字段优先，缺省按 offset + 下标推算。
        var ranked: [CatalogWork] = []
        for (index, record) in works.enumerated() {
            var work = CatalogMerger.single(record)
            if index < items.count, let raw = items[index] as? [String: Any] {
                work.rank = raw.int("rank") ?? raw.int("rank_value") ?? (offset + index + 1)
            } else {
                work.rank = offset + index + 1
            }
            ranked.append(work)
        }
        return CatalogPage(works: ranked, hasMore: hasMore, total: total)
    }

    // MARK: - 标签列表

    private func tagList(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        // ★kind 为空时默认电影：主题标签（冷门佳片/治愈）都是电影标签，
        //   按 tv 取会返回空列表，片单卡就只剩空拼贴。
        //   综艺 / 纪录片例外：豆瓣把它们挂在 `type=tv` / `type=movie` 各自的标签下，
        //   两个入口都实测可用，这里按语义选 —— 综艺走 tv，纪录片走 movie。
        let type: String
        switch query.kind {
        case .tv, .anime, .variety: type = "tv"
        default: type = "movie"
        }
        let tags: [String]
        if let region = query.regions.first, let option = CatalogTaxonomy.region(named: region) {
            let tag = type == "tv" ? (option.doubanTVTag ?? option.doubanTag ?? region)
                                   : (option.doubanTag ?? region)
            tags = tag.isEmpty ? [] : [tag]
        } else {
            tags = query.tags
        }
        let tag = tags.first ?? (type == "tv" ? "热门" : "热门")
        let sort = sortValue(query.sort)
        return try await searchSubjects(type: type, tag: tag, sort: sort,
                                        offset: offset, limit: limit, query: query)
    }

    private func searchSubjects(type: String, tag: String, sort: String,
                                offset: Int, limit: Int, query: CatalogQuery) async throws -> CatalogPage {
        let pageSize = min(20, limit)
        let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tag
        let url = "https://movie.douban.com/j/search_subjects?type=\(type)&tag=\(encoded)"
            + "&sort=\(sort)&page_limit=\(pageSize)&page_start=\(offset)"
        let json = try await CatalogHTTP.json(url, headers: Self.headers, gate: gate)
        guard let root = json as? [String: Any], let subjects = root.array("subjects") else {
            throw CatalogError.badResponse
        }
        // ★空响应不一定是“无内容”：豆瓣对未知 tag 返回 `{"subjects":[]}`。
        //   做一次回退（rank），仍为空交给 CatalogService 决定是否降级。
        if subjects.isEmpty && sort == "recommend" && !tag.isEmpty {
            return try await searchSubjects(type: type, tag: tag, sort: "rank",
                                            offset: offset, limit: limit, query: query)
        }
        // 内容形态沿用查询声明（综艺/纪录片不能被压成 movie/tv，否则
        // 「只看可播放」与目录→可播解析会按错误类型打分）。
        let kind = query.kind ?? (type == "movie" ? .movie : .tv)
        let works = subjects.compactMap { item -> CatalogRecord? in
            guard let dict = item as? [String: Any] else { return nil }
            let title = dict.str("title")
            let id = dict.str("id")
            guard !title.isEmpty, !id.isEmpty else { return nil }
            let remarks = dict.str("episodes_info")
            return CatalogRecord(
                source: .douban, sourceID: id, title: title,
                year: nil,
                poster: dict.str("cover"),
                rating: dict.double("rate"),
                kind: kind,
                intro: remarks)
        }
        let hasMore = works.count >= pageSize
        return CatalogPage(works: works.map(CatalogMerger.single), hasMore: hasMore, total: nil)
    }

    // MARK: - 组合检索

    private func discover(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        var tags: [String] = []
        if let kind = query.kind, let option = CatalogTaxonomy.option(for: kind) {
            tags.append(option.doubanTag)
        } else {
            tags.append("电影")
        }
        for genre in query.genres {
            if let option = CatalogTaxonomy.genre(named: genre), let tag = option.doubanTag {
                tags.append(tag)
            }
        }
        if let region = query.regions.first, let option = CatalogTaxonomy.region(named: region),
           let tag = option.doubanTag {
            tags.append(tag)
        }
        let sort = query.sort == "U" ? "U" : "S"
        let encoded = tags.joined(separator: ", ")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tags.joined(separator: ", ")
        var url = "https://movie.douban.com/j/new_search_subjects?sort=\(sort)&range=0,10"
            + "&start=\(offset)&tags=\(encoded)"
        if let year = query.yearFrom, year == query.yearTo {
            url += "&year=\(year)"
        }
        var json = try await CatalogHTTP.json(url, headers: Self.headers, gate: gate)
        // 豆瓣的组合检索对「题材 + 精确年份」偶尔返回空（同一参数重试又会出）。
        // 空响应时退回不带年份的一次，避免整行空白。
        if let root = json as? [String: Any], let data = root.array("data"), data.isEmpty,
           query.yearFrom != nil {
            let fallbackURL = "https://movie.douban.com/j/new_search_subjects?sort=\(sort)&range=0,10"
                + "&start=\(offset)&tags=\(encoded)"
            json = (try? await CatalogHTTP.json(fallbackURL, headers: Self.headers, gate: gate)) ?? json
        }
        guard let root = json as? [String: Any], let items = root.array("data") else {
            throw CatalogError.badResponse
        }
        let works = items.compactMap { item -> CatalogRecord? in
            guard let dict = item as? [String: Any] else { return nil }
            let title = dict.str("title")
            let id = dict.str("id")
            guard !title.isEmpty, !id.isEmpty else { return nil }
            return CatalogRecord(
                source: .douban, sourceID: id, title: title,
                year: nil,
                poster: dict.str("cover"),
                rating: dict.double("rate"),
                kind: query.kind ?? .movie,
                genres: query.genres,
                regions: query.regions,
                intro: dict.strings("directors").first ?? "")
        }
        let hasMore = works.count >= 20
        return CatalogPage(works: works.map(CatalogMerger.single), hasMore: hasMore, total: nil)
    }

    // MARK: - 详情

    func detail(_ record: CatalogRecord) async throws -> CatalogRecord {
        let kind = record.kind == .tv || record.kind == .anime ? "tv" : "movie"
        let url = "https://m.douban.com/rexxar/api/v2/\(kind)/\(record.sourceID)"
        let json = try await CatalogHTTP.json(url, headers: ["Referer": "https://m.douban.com/"],
                                              gate: gate)
        guard let dict = json as? [String: Any] else { throw CatalogError.badResponse }
        var updated = record
        if updated.title.isEmpty { updated.title = dict.str("title") }
        updated.originalTitle = dict.str("original_title")
        updated.year = updated.year ?? Int(dict.str("year"))
        updated.poster = dict.str("cover_url").isEmpty ? updated.poster : dict.str("cover_url")
        updated.intro = dict.str("intro").isEmpty ? updated.intro : dict.str("intro")
        updated.episodes = dict.int("episodes_count")
        updated.genres = dict.strings("genres").map(CatalogTaxonomy.normalizeGenre)
        updated.regions = dict.strings("countries")
        updated.rating = dict.dict("rating")?.double("value") ?? updated.rating
        updated.ratingCount = dict.dict("rating")?.int("count") ?? updated.ratingCount
        return updated
    }

    // MARK: - 解析

    private func sortValue(_ sort: String) -> String {
        switch sort {
        case "U": return "recommend"
        case "S", "rank": return "rank"
        case "latest": return "time"
        default: return "recommend"
        }
    }

    /// `2026 / 韩国 / 剧情 爱情 / 李沧东 / 全度妍 薛景求`
    static func parseCardSubtitle(_ text: String) -> (year: Int?, genres: [String], regions: [String]) {
        let parts = text.components(separatedBy: " / ")
        var year: Int?
        var genres: [String] = []
        var regions: [String] = []
        if parts.count >= 1 { year = Int(parts[0]) }
        if parts.count >= 2 { regions = parts[1].components(separatedBy: " ") }
        if parts.count >= 3 { genres = parts[2].components(separatedBy: " ") }
        return (year, genres, regions)
    }

    private static func kind(fromURI uri: String, card: String) -> CatalogKind {
        if uri.contains("/tv/") { return .tv }
        let text = card
        if text.contains("真人秀") || text.contains("脱口秀") { return .variety }
        if text.contains("动画") { return .anime }
        return .movie
    }
}
