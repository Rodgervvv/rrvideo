import Foundation

/// IMDb 榜单 provider：只走匿名可用的 `chartTitles` GraphQL，不爬网页、不用高级搜索。
///
/// 2026-12-06 实测可用 chartType：
///   TOP_RATED_MOVIES / MOST_POPULAR_MOVIES / TOP_RATED_TV_SHOWS / MOST_POPULAR_TV_SHOWS
/// 返回英文标题与评分；中文标题由 `CatalogMerger` 用 TMDB `find` 补，缺省交给翻译。
struct IMDbProvider: CatalogProvider {
    let source: CatalogSource = .imdb
    private let gate = RequestGate(minimumGap: 0.8)

    private static let endpoint = "https://api.graphql.imdb.com/"
    private static let headers = [
        "Content-Type": "application/json",
        "Origin": "https://www.imdb.com",
        "x-imdb-client-name": "imdb-web-next",
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    ]

    /// 已验证的榜单类型。
    static let chartTypes = [
        "TOP_RATED_MOVIES", "MOST_POPULAR_MOVIES",
        "TOP_RATED_TV_SHOWS", "MOST_POPULAR_TV_SHOWS"
    ]

    func fetch(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        try await fetch(query, offset: offset, limit: limit, cursor: nil)
    }

    func fetch(_ query: CatalogQuery, offset: Int, limit: Int, cursor: String?) async throws -> CatalogPage {
        let chart = query.chartType ?? "TOP_RATED_MOVIES"
        let pageSize = min(50, max(1, limit))
        let targetPage = max(0, offset / pageSize)
        var after = cursor
        var page = cursor == nil ? 0 : targetPage

        // 片单详情沿用上一页的游标。旧缓存和推荐刷新只有偏移时，从榜首依次找到目标页。
        while true {
            let body = try Self.requestBody(chart: chart, limit: pageSize, after: after)
            let json = try await CatalogHTTP.postJSON(Self.endpoint, body: body,
                                                      headers: Self.headers, gate: gate)
            guard let root = json as? [String: Any],
                  let data = root.dict("data"),
                  let charts = data.dict("chartTitles"),
                  let edges = charts.array("edges") else {
                throw CatalogError.badResponse
            }
            let pages = charts.dict("pageInfo")
            let endCursor = pages?.str("endCursor") ?? ""
            let hasMore = pages?["hasNextPage"] as? Bool == true && !endCursor.isEmpty && endCursor != after
            let nextCursor = hasMore ? endCursor : nil
            if page == targetPage {
                let kind: CatalogKind = chart.contains("TV") ? .tv : .movie
                let works = edges.enumerated().compactMap { index, edge -> CatalogWork? in
                    guard let record = Self.record(edge, kind: kind) else { return nil }
                    var work = CatalogMerger.single(record)
                    work.rank = page * pageSize + index + 1
                    return work
                }
                return CatalogPage(works: works, hasMore: hasMore, total: nil, nextCursor: nextCursor)
            }
            guard let nextCursor else { return .empty }
            after = nextCursor
            page += 1
        }
    }

    static func requestBody(chart: String, limit: Int, after: String?) throws -> String {
        let query = """
        query RRVideoChart($first: Int!, $after: String) {
          chartTitles(first: $first, after: $after, chart: {chartType: \(chart)}) {
            pageInfo { hasNextPage endCursor }
            edges { node {
              id titleText { text } releaseYear { year } ratingsSummary { aggregateRating voteCount }
              primaryImage { url } genres { genres { id text } } countriesOfOrigin { countries { id text } }
            } }
          }
        }
        """
        var variables: [String: Any] = ["first": limit]
        if let after { variables["after"] = after }
        let body = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        return String(decoding: body, as: UTF8.self)
    }

    private static func record(_ edge: Any, kind: CatalogKind) -> CatalogRecord? {
        guard let node = (edge as? [String: Any])?.dict("node") else { return nil }
        let title = node.dict("titleText")?.str("text") ?? ""
        guard !title.isEmpty else { return nil }
        let id = node.str("id")
        let year = node.dict("releaseYear")?.int("year")
        let rating = node.dict("ratingsSummary")?.double("aggregateRating")
        let votes = node.dict("ratingsSummary")?.int("voteCount")
        let poster = node.dict("primaryImage")?.str("url") ?? ""
        // 题材 / 出品国都取英文名，交给 `CatalogTaxonomy` 归一成中文：
        // 卡片第二行要展示的是中文元信息，不能留 "Drama / Crime / US"。
        let genres = (node.dict("genres")?.dict("genres")?.array("genres") ?? [])
            .compactMap { item -> String? in
                guard let dict = item as? [String: Any] else { return nil }
                let text = dict.str("text").isEmpty ? dict.str("id") : dict.str("text")
                guard !text.isEmpty else { return nil }
                return CatalogTaxonomy.normalizeGenre(text)
            }
        let countries = (node.dict("countriesOfOrigin")?.dict("countries")?
            .array("countries") ?? [])
            .compactMap { item -> String? in
                guard let dict = item as? [String: Any] else { return nil }
                let text = dict.str("id").isEmpty ? dict.str("text") : dict.str("id")
                return CatalogTaxonomy.regionName(isoCode: text)
            }
        return CatalogRecord(source: .imdb, sourceID: id, title: title,
                             year: year, poster: poster,
                             rating: rating, ratingCount: votes,
                             kind: kind, genres: genres, regions: countries,
                             intro: "")
    }
}
