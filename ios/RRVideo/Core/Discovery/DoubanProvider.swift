import Foundation

/// 豆瓣目录 provider（非官方公开接口，已被 App 的 `MetaService` 使用多年）。
///
/// 端点分工（见 DESIGN.md §6.2）：
///   - `subject_collection/{id}/items`：策划片单与榜单。★TV 聚合片单没有封面字段，
///     所以优先用标签列表；collection 只用于电影榜与 `show_hot`。
///   - `rexxar/api/v2/{movie|tv}/recommend`：标签列表与组合检索（**有完整元信息**：
///     年份 / 地区 / 题材都来自 `card_subtitle`）。旧的 `j/search_subjects` 与
///     `j/new_search_subjects` 已弃用 —— 它们只返回 id/title/rate/cover。
///   - `rexxar/api/v2/{movie|tv}/{id}`：条目详情。
struct DoubanProvider: CatalogProvider {
    let source: CatalogSource = .douban
    private let gate = RequestGate(minimumGap: 0.6)

    private static let referer = "https://movie.douban.com/"
    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private static let headers = [
        "Referer": referer,
        "User-Agent": userAgent
    ]
    /// rexxar（m.douban.com）要求移动站 Referer，否则 418。
    private static let mobileHeaders = [
        "Referer": "https://m.douban.com/",
        "User-Agent": userAgent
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
            // 🟡 热播类片单（`movie_hot` / `tv_hot` / `show_hot`）没有 `cover_url`：
            //   电影给 `cover: {url}`，剧集/综艺只给 `pic: {large}`，再不行用 `photos[0]`。
            //   实测 tv_hot / show_hot 的 `cover` 为空，只靠它会让整行空白。
            let cover = Self.coverURL(dict)
            let card = dict.str("card_subtitle")
            let parsed = Self.parseCardSubtitle(card)
            let record = CatalogRecord(
                source: .douban, sourceID: sourceID, title: title,
                originalTitle: dict.str("original_title"),
                year: parsed.year ?? Int(dict.str("year")),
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

    // MARK: - 标签列表（rexxar 推荐流）

    /// 豆瓣标签行的取数端点：`rexxar/api/v2/{movie|tv}/recommend`。
    ///
    /// ★2026-12-12 换端点：旧的 `movie.douban.com/j/search_subjects` 每条只有
    ///   `{id,title,rate,cover}` —— **没有年份 / 地区 / 题材**，所以海报卡第二行只能空着。
    ///   rexxar 推荐流返回完整 `card_subtitle`（`1997 / 意大利 / 剧情 喜剧 / 导演 / 演员`）。
    ///   排序：`T` 综合 / `U` 近期热度 / `S` 高分优先（三个都实测可用）。
    private func tagList(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        let kind = query.kind ?? .movie
        let isTV = kind == .tv || kind == .anime || kind == .variety
        let tag = tagValue(query, isTV: isTV)
        let pageSize = min(50, max(1, limit))
        return try await recommend(kind: kind, isTV: isTV, tag: tag,
                                   sort: recommendSort(query.sort),
                                   offset: offset, limit: pageSize)
    }

    /// 推荐流分页。空页时换一种排序再取一次（带标签的 `U` 组合偶尔整页为空）。
    private func recommend(kind: CatalogKind, isTV: Bool, tag: String,
                           sort: String, offset: Int, limit: Int) async throws -> CatalogPage {
        let path = "https://m.douban.com/rexxar/api/v2/\(isTV ? "tv" : "movie")/recommend"
        var url = path + "?sort=\(sort)&start=\(offset)&count=\(limit)"
        if !tag.isEmpty {
            let encoded = tag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tag
            url += "&tags=\(encoded)"
        }
        let json = try await CatalogHTTP.json(url, headers: Self.mobileHeaders, gate: gate)
        guard let root = json as? [String: Any] else { throw CatalogError.badResponse }
        let items = root.array("items") ?? []
        // 推荐流里混着「片单 / 榜单」卡片（`type: chart|playlist`），只保留真正的条目。
        let works = items.compactMap { item -> CatalogWork? in
            guard let dict = item as? [String: Any],
                  ["movie", "tv"].contains(dict.str("type")),
                  let record = makeRecommendRecord(dict, kind: kind) else { return nil }
            return CatalogMerger.single(record)
        }
        if works.isEmpty, sort != "T" {
            return try await recommend(kind: kind, isTV: isTV, tag: tag,
                                       sort: "T", offset: offset, limit: limit)
        }
        let total = root.int("total")
        let next = offset + works.count
        return CatalogPage(works: works, hasMore: next < (total ?? next + 1), total: total)
    }

    /// 标签取值：地区 → 内容形态标签 → `query.tags`（支持 `电影,2026` 这种组合）。
    private func tagValue(_ query: CatalogQuery, isTV: Bool) -> String {
        if let region = query.regions.first, let option = CatalogTaxonomy.region(named: region) {
            let tag = isTV ? (option.doubanTVTag ?? option.doubanTag ?? region)
                           : (option.doubanTag ?? region)
            if !tag.isEmpty { return tag }
        }
        let tags = query.tags.filter { !$0.isEmpty }
        if !tags.isEmpty { return tags.joined(separator: ",") }
        return ""
    }

    /// `T` 综合 / `U` 近期热度 / `S` 高分优先。
    private func recommendSort(_ sort: String) -> String {
        switch sort {
        case "U", "recommend": return "U"
        case "rank", "S": return "S"
        default: return "T"
        }
    }

    /// 推荐流条目 → `CatalogRecord`：`card_subtitle` 提供年份 / 地区 / 题材。
    private func makeRecommendRecord(_ item: [String: Any], kind: CatalogKind) -> CatalogRecord? {
        let title = item.str("title")
        let id = item.str("id")
        guard !title.isEmpty, !id.isEmpty else { return nil }
        let card = Self.parseCardSubtitle(item.str("card_subtitle"))
        let ratingNode = item.dict("rating")
        let value = ratingNode?.double("value") ?? item.double("rate")
        let cover = Self.coverURL(item)
        return CatalogRecord(
            source: .douban, sourceID: id, title: title,
            originalTitle: item.str("original_title"),
            year: card.year,
            poster: cover,
            rating: (value ?? 0) > 0 ? value : nil,
            ratingCount: ratingNode?.int("count"),
            kind: kind,
            genres: card.genres.map(CatalogTaxonomy.normalizeGenre),
            regions: card.regions,
            intro: item.str("description"),
            episodes: nil)
    }

    // MARK: - 组合检索

    private func discover(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        // 组合检索也走 rexxar 推荐流：`tags=电影, 喜剧` 实测可用（total 501），
        // 而且每条都带 card_subtitle —— 旧的 `new_search_subjects` 没有任何元信息。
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
        let isTV = query.kind == .tv || query.kind == .anime || query.kind == .variety
        let kind = query.kind ?? .movie
        let pageSize = min(50, max(1, limit))
        // ★年份不在推荐流的参数里：取回来后按 `year` 过滤（不足一页时再补一页）。
        let wantsYear = query.yearFrom != nil
        let filtered = try await recommend(kind: kind, isTV: isTV, tag: tags.joined(separator: ","),
                                           sort: query.sort == "U" ? "U" : "S",
                                           offset: offset, limit: wantsYear ? pageSize * 2 : pageSize)
        guard wantsYear else { return filtered }
        let from = query.yearFrom ?? 0
        let to = query.yearTo ?? from
        let kept = filtered.works.filter { work in
            guard let year = work.year else { return true }   // 缺年份的条目不因此被丢掉
            return year >= from && year <= to
        }
        return CatalogPage(works: Array(kept.prefix(pageSize)),
                           hasMore: filtered.hasMore, total: filtered.total)
    }

    // MARK: - 中文桥接（英文/日文条目 → 豆瓣中文条目）

    /// 跨语言反查：`subject_suggest`（标题前缀检索，返回中文名与原名）→
    /// rexxar `search/subjects`（相关性检索，对日文/英文名更宽容）。
    ///
    /// 只返回**通过严格闸门**的那一条：形态兼容 + 年份 ±1 + 标题能对上
    /// （中文与原始标题相等，或「外文查询命中的唯一中文候选」且随标题带季号规则）。
    /// 任何一步可疑都返回 nil —— 宁可不桥接，也不要把《进击的巨人》接到同名的另一部片。
    ///
    /// ★**所有查询都失败**（限流 403 / 网络错误）时 throw，而不是返回 nil：
    ///   调用方据此区分「确认查不到」与「这次不可信」，后者不能写负缓存 ——
    ///   否则一次限流会让整行英文条目整整 7 天都停在英文。
    ///
    /// ★每条约**最多 2 个请求**（suggest 一次 + search 一次）：IMDb 一行 50 条 × 多路
    ///   查询会把豆瓣匿名配额瞬间打爆（线上实测连续 403），而配额是按 IP 计、
    ///   恢复要几分钟。少查几次但每次更准，比"查得多但全被限流"划算。
    func bridge(query rawQuery: String, kind: CatalogKind, year: Int?,
                season: Int = 0) async throws -> CatalogRecord? {
        let queries = DoubanBridge.queries(rawQuery)
        guard let primary = queries.first else { return nil }
        var answered = 0
        var attempted = 0
        var lastError: Error?

        // ① subject_suggest：标题前缀检索，命中时干净（`Frieren` → 《葬送的芙莉莲》）；
        //    返回 `sub_title`（原名），是精度最高的一路。
        attempted += 1
        do {
            let list = try await suggest(primary)
            answered += 1
            if !list.isEmpty,
               let hit = DoubanBridge.pick(list, kind: kind, year: year, season: season,
                                           queries: queries, allowUniquePrefixHit: true) {
                return hit
            }
        } catch {
            lastError = error
        }

        // ② rexxar search/subjects：跨语言相关性检索。候选里只有中文名，和英文查询词
        //    天然对不上，所以放行「第一条通过全部闸门」的候选
        //    （闸门仍是形态兼容 + 年份 ±1 + 季号一致 + 候选标题含中文）。
        attempted += 1
        do {
            let list = try await searchSubjects(primary)
            answered += 1
            if !list.isEmpty,
               let hit = DoubanBridge.pick(list, kind: kind, year: year, season: season,
                                           queries: queries, allowFirstRelevantHit: true) {
                return hit
            }
        } catch {
            lastError = error
        }

        if answered == 0, let lastError { throw lastError }
        if answered < attempted {
            // 部分路径失败：不能断定"豆瓣没有"，交给调用方决定不写负缓存。
            throw CatalogError.unavailable("bridge partially failed")
        }
        return nil
    }

    /// `subject_suggest`：`movie.douban.com/j/subject_suggest`，返回中文名 + 原名 + 年份。
    /// （这是标题前缀检索，不是全文检索，所以外文原名必须命中前缀或前几个词。）
    func suggest(_ query: String) async throws -> [CatalogRecord] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let url = "https://movie.douban.com/j/subject_suggest?q=\(encoded)"
        let json = try await CatalogHTTP.json(url, headers: Self.headers, gate: gate)
        guard let items = json as? [Any] else { return [] }
        return items.compactMap { item -> CatalogRecord? in
            guard let dict = item as? [String: Any] else { return nil }
            let title = dict.str("title")
            let id = dict.str("id")
            guard !title.isEmpty, !id.isEmpty else { return nil }
            let year = Int(dict.str("year"))
            let type = dict.str("type")
            let kind: CatalogKind = type == "tv" ? .tv : .movie
            return CatalogRecord(
                source: .douban, sourceID: id, title: title,
                originalTitle: dict.str("sub_title"),
                year: year,
                poster: Self.stableCover(dict.str("img")),
                kind: kind)
        }
    }

    /// rexxar `search/subjects`：跨语言相关性检索（`target` 里带中文名、年份、封面、评分）。
    func searchSubjects(_ query: String) async throws -> [CatalogRecord] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let url = "https://m.douban.com/rexxar/api/v2/search/subjects?q=\(encoded)&start=0&count=8"
        let json = try await CatalogHTTP.json(url, headers: Self.mobileHeaders, gate: gate)
        guard let root = json as? [String: Any],
              let subjects = root.dict("subjects"),
              let items = subjects.array("items") else { return [] }
        var output: [CatalogRecord] = []
        for item in items {
            guard let dict = item as? [String: Any],
                  let target = dict.dict("target") else { continue }
            let uri = target.str("uri")
            guard uri.contains("/movie/") || uri.contains("/tv/") else { continue }
            let title = target.str("title")
            let id = target.str("id")
            guard !title.isEmpty, !id.isEmpty else { return [] }
            let parsed = Self.parseCardSubtitle(target.str("card_subtitle"))
            let ratingNode = target.dict("rating")
            let value = ratingNode?.double("value")
            output.append(CatalogRecord(
                source: .douban, sourceID: id, title: title,
                originalTitle: "",
                year: Int(target.str("year")) ?? parsed.year,
                poster: Self.stableCover(target.str("cover_url")),
                rating: (value ?? 0) > 0 ? value : nil,
                ratingCount: ratingNode?.int("count"),
                kind: uri.contains("/tv/") ? .tv : .movie,
                genres: parsed.genres.map(CatalogTaxonomy.normalizeGenre),
                regions: parsed.regions))
        }
        return output
    }

    /// 签名图床 URL 会过期（`qnmob3-sign` 带 `sa_ct` 时间戳），缓存前换成稳定图床。
    /// 规则见 `DoubanBridge.stableCover`（探针同样覆盖那一份）。
    static func stableCover(_ raw: String) -> String {
        DoubanBridge.stableCover(raw)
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

    /// rexxar「热门」标签本身无效（`tags=热门` 返回 total=0）：热播行改用主题片单。
    /// 片单没有 `cover` 字段，所以解析时允许空海报（上层会用 `posterAlternates` / 详情补图）。
    static func hotCollectionID(kind: CatalogKind) -> String? {
        switch kind {
        case .movie, .documentary: return "movie_hot"
        case .tv, .anime: return "tv_hot"
        case .variety: return "show_hot"
        }
    }

    // MARK: - 解析

    /// 片单/推荐条目的封面：`cover_url` → `cover.url` → `pic.large` → `photos[0]`。
    /// 热播类片单没有 `cover_url`，剧集/综艺连 `cover` 都没有，只有 `pic` / `photos`。
    static func coverURL(_ dict: [String: Any]) -> String {
        let direct = dict.str("cover_url")
        if !direct.isEmpty { return direct }
        let cover = dict.dict("cover")?.str("url") ?? ""
        if !cover.isEmpty { return cover }
        let large = dict.dict("pic")?.str("large") ?? ""
        if !large.isEmpty { return large }
        return dict.strings("photos").first ?? ""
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
