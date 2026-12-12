import Foundation

/// AniList 动画 provider（无 key；只进动画 / 当季区）。
///
/// 50 条/页；标题为日文/罗马音，中文标题由 `CatalogMerger` 用豆瓣/TMDB 桥接，
/// 仍然缺省时交给翻译服务。
struct AniListProvider: CatalogProvider {
    let source: CatalogSource = .anilist
    private let gate = RequestGate(minimumGap: 1.0)

    private static let endpoint = "https://graphql.anilist.co/"

    /// 季节参数：AniList 只接受 WINTER / SPRING / SUMMER / FALL。
    static func season(month: Int) -> String {
        switch month {
        case 1...3: return "WINTER"
        case 4...6: return "SPRING"
        case 7...9: return "SUMMER"
        default: return "FALL"
        }
    }

    func fetch(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        let pageSize = min(50, max(1, limit))
        let page = offset / pageSize + 1
        var filters: [String] = ["type: ANIME"]
        if let genre = query.genres.first, let option = CatalogTaxonomy.genre(named: genre),
           let anilist = option.anilist {
            filters.append("genre: \"\(anilist)\"")
        }
        if let season = query.season, let year = query.seasonYear {
            filters.append("season: \(season)")
            filters.append("seasonYear: \(year)")
        } else if let year = query.yearTo ?? query.yearFrom, query.yearFrom == nil {
            filters.append("seasonYear: \(year)")
        }
        let sort: String
        switch query.sort {
        case "U": sort = "POPULARITY_DESC"
        case "rank": sort = "TRENDING_DESC"
        default: sort = "SCORE_DESC"
        }
        filters.append("sort: \(sort)")

        let body = """
        {"query":"query { Page(page: \(page), perPage: \(pageSize)) { pageInfo { hasNextPage lastPage } media(\(filters.joined(separator: ", "))) { id title { native romaji english } synonyms countryOfOrigin coverImage { extraLarge } averageScore popularity startDate { year } genres format episodes idMal } } }"}
        """
        let json = try await CatalogHTTP.postJSON(Self.endpoint, body: body, gate: gate)
        guard let root = json as? [String: Any],
              let data = root.dict("data"),
              let pageNode = data.dict("Page"),
              let media = pageNode.array("media") else {
            throw CatalogError.badResponse
        }
        let records = media.compactMap { item -> CatalogRecord? in
            guard let dict = item as? [String: Any] else { return nil }
            let titleNode = dict.dict("title") ?? [:]
            let title = Self.bestTitle(titleNode)
            guard !title.isEmpty, let id = dict.int("id") else { return nil }
            let score = dict.int("averageScore")
            let year = dict.dict("startDate")?.int("year")
            let cover = dict.dict("coverImage")?.str("extraLarge") ?? ""
            let synonyms = dict.strings("synonyms")
            // idMal 是 MyAnimeList 编号：TMDB 没有这个外部源，不能用于 find。
            // 它只作为别名保留，供后续手动搜索/相似推荐参考。
            let idMal = dict.int("idMal").map { "MyAnimeList#\($0)" } ?? ""
            let original = titleNode.str("native").isEmpty ? titleNode.str("romaji") : titleNode.str("native")
            // 出品国：`countryOfOrigin` 是 ISO 代码（JP / CN / KR…），归一成中文地区名。
            // 卡片第二行要展示中文元信息，不能留 "JP"。
            let region = CatalogTaxonomy.regionName(isoCode: dict.str("countryOfOrigin"))
            return CatalogRecord(
                source: .anilist, sourceID: String(id),
                title: title, originalTitle: original,
                aliases: synonyms + (idMal.isEmpty ? [] : [idMal]),
                year: year, poster: cover,
                rating: score.map { Double($0) / 10.0 },
                ratingCount: dict.int("popularity"),
                kind: .anime,
                genres: dict.strings("genres").map(CatalogTaxonomy.normalizeGenre),
                regions: region.isEmpty ? [] : [region],
                episodes: dict.int("episodes"))
        }
        let pageInfo = pageNode.dict("pageInfo")
        let hasMore = (pageInfo?["hasNextPage"] as? Bool) ?? false
        return CatalogPage(works: records.map(CatalogMerger.single), hasMore: hasMore, total: nil)
    }

    /// AniList 中文标题优先英文名（便于 TMDB/豆瓣反查），没有再取罗马音/日文。
    private static func bestTitle(_ node: [String: Any]) -> String {
        for key in ["english", "romaji", "native"] {
            let value = node.str(key).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return ""
    }
}
