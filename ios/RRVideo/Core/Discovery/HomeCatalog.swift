import Foundation

/// 新版首页「精选」的栏目编排（2026-12-12 第二版）。
///
/// ★首页只剩「精选」一页：没有类型 / 年代 / 片单切换 tab，改成一条可一直下滚的长页，
///   每一行是一个**独立角度**（近期热门 / 近期佳作 / 趋势 / 当季 / 经典展示）。
///   用户 2026-12-12 原话：「精选这一页有很多个类型……至少要有 10 种不同角度的类型」。
///
/// 编排纪律：
///   1. 前几行最稳（豆瓣策划片单 + 豆瓣热播，不依赖第三方 key），保证首屏不空；
///   2. 题材行用豆瓣 `rank`（高分排序），热播行用 `recommend`（本周热度排序）；
///   3. 依赖开关的行（TMDB / IMDb / AniList）排在后面：没配凭据或关掉开关时整行不出现；
///   4. 这里只描述「取什么」，不负责取数；取数统一走 `CatalogService`。
enum HomeCatalog {

    /// 编辑精选（首屏主推卡）的取片优先级：第一个有内容的行就是主推。
    static let heroPriority = ["douban.weekly", "douban.showing", "douban.tvHot",
                               "douban.movies2026", "douban.top250"]

    /// 这些是「纵观影史」的经典榜单：继续在首页展示，但不进入「为你推荐」候选池，
    /// 否则 Top250 / Top Rated 的榜首会把推荐池重新带回老片。
    static let poolExcludedIDs: Set<String> = [
        "douban.top250", "tmdb.topRatedMovie", "tmdb.topRatedTV", "imdb.top250"
    ]

    // MARK: - 精选栏目（页面顺序 = 数组顺序）

    static var rows: [CatalogPlaylist] {
        [
            // ① 本周口碑（近期）
            doubanCollection("douban.weekly", title: "一周口碑榜", subtitle: "豆瓣 · 本周十佳",
                             collectionID: "movie_weekly_best", count: 10),
            // ② 正在热映 / 近期佳作
            doubanCollection("douban.showing", title: "正在热映", subtitle: "豆瓣 · 院线新片",
                             collectionID: "movie_showing", count: 43),
            // ③ 近期佳作：用「形态 + 年份」组合标签，避免推荐池只有影史榜单。
            doubanTags("douban.movies2026", title: "2026 高分电影",
                       subtitle: "豆瓣 · 年度口碑", tags: ["电影", "2026"]),
            doubanTags("douban.movies2025", title: "2025 高分电影",
                       subtitle: "豆瓣 · 近两年口碑", tags: ["电影", "2025"]),
            // ④ 近期热播
            doubanCollection("douban.tvHot", title: "剧集推荐", subtitle: "豆瓣 · 本周热播",
                             collectionID: "tv_hot", count: 236),
            doubanCollection("douban.variety", title: "综艺推荐", subtitle: "豆瓣 · 综艺热播",
                             collectionID: "show_hot", count: 59),
            // ⑤ 近期热门 / 趋势
            CatalogPlaylist(id: "imdb.popular", title: "IMDb 热门", subtitle: "全球热度榜 · IMDb",
                            group: .chart, source: .imdb,
                            query: {
                                var query = CatalogQuery(source: .imdb)
                                query.chartType = "MOST_POPULAR_MOVIES"
                                return query
                            }(), itemCount: 250),
            tmdbList("tmdb.trendingMovie", title: "TMDB 本周趋势 · 电影",
                     subtitle: "本周热度 · TMDB", kind: .movie, sort: "trending"),
            // ⑥ 当季动画
            CatalogPlaylist(id: "anilist.season", title: "当季新番", subtitle: "本季动画 · AniList",
                            group: .season, source: .anilist,
                            query: {
                                var query = CatalogQuery(source: .anilist)
                                query.season = AniListProvider.season(month: Calendar.current.component(.month, from: Date()))
                                query.seasonYear = Calendar.current.component(.year, from: Date())
                                query.kind = .anime
                                query.sort = "U"
                                return query
                            }(), itemCount: 50),
            // ⑦ 经典展示（不参与「为你推荐」）
            doubanCollection("douban.top250", title: "豆瓣 Top 250", subtitle: "高分电影 · 按名次",
                             collectionID: "movie_top250", count: 250),
            tmdbList("tmdb.topRatedMovie", title: "TMDB 高分电影", subtitle: "全球评分 · TMDB",
                     kind: .movie, sort: "S"),
            CatalogPlaylist(id: "imdb.top250", title: "IMDb Top 250", subtitle: "高分榜 · IMDb",
                            group: .chart, source: .imdb,
                            query: {
                                var query = CatalogQuery(source: .imdb)
                                query.chartType = "TOP_RATED_MOVIES"
                                return query
                            }(), itemCount: 250)
        ]
    }

    // MARK: - 构造

    private static func doubanCollection(_ id: String, title: String, subtitle: String,
                                         collectionID: String, count: Int?) -> CatalogPlaylist {
        var query = CatalogQuery(source: .douban)
        query.collectionID = collectionID
        return CatalogPlaylist(id: id, title: title, subtitle: subtitle, group: .chart,
                               source: .douban, query: query, itemCount: count)
    }

    /// 豆瓣多标签行：`电影,2026` 这类组合在 rexxar 推荐流里可用。
    private static func doubanTags(_ id: String, title: String, subtitle: String,
                                   tags: [String], kind: CatalogKind = .movie,
                                   sort: String = "S") -> CatalogPlaylist {
        var query = CatalogQuery(source: .douban)
        query.tags = tags
        query.kind = kind
        query.sort = sort
        return CatalogPlaylist(id: id, title: title, subtitle: subtitle, group: .theme,
                               source: .douban, query: query)
    }

    private static func tmdbList(_ id: String, title: String, subtitle: String,
                                 kind: CatalogKind, sort: String) -> CatalogPlaylist {
        var query = CatalogQuery(source: .tmdb)
        query.kind = kind
        query.sort = sort
        return CatalogPlaylist(id: id, title: title, subtitle: subtitle, group: .chart,
                               source: .tmdb, query: query, itemCount: 20)
    }
}
