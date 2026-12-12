import Foundation

/// 新版首页「精选」的栏目编排（2026-12-12 第二版）。
///
/// ★首页只剩「精选」一页：没有类型 / 年代 / 片单切换 tab，改成一条可一直下滚的长页，
///   每一行是一个**独立角度**（榜单 / 内容形态 / 题材 / 主题 / 地区 / 当季）。
///   用户 2026-12-12 原话：「精选这一页有很多个类型……至少要有 10 种不同角度的类型」。
///
/// 编排纪律：
///   1. 前几行最稳（豆瓣策划片单 + 豆瓣热播，不依赖第三方 key），保证首屏不空；
///   2. 题材行用豆瓣 `rank`（高分排序），热播行用 `recommend`（本周热度排序）；
///   3. 依赖开关的行（TMDB / IMDb / AniList）排在后面：没配凭据或关掉开关时整行不出现；
///   4. 这里只描述「取什么」，不负责取数；取数统一走 `CatalogService`。
enum HomeCatalog {

    /// 编辑精选（首屏主推卡）的取片优先级：第一个有内容的行就是主推。
    static let heroPriority = ["douban.weekly", "douban.tvHot", "douban.movieHot", "douban.top250"]

    // MARK: - 精选栏目（页面顺序 = 数组顺序）

    static var rows: [CatalogPlaylist] {
        [
            // ① 榜单 · 本周口碑
            doubanCollection("douban.weekly", title: "一周口碑榜", subtitle: "豆瓣 · 本周十佳",
                             collectionID: "movie_weekly_best", count: 10),
            // ② 内容形态：剧集 / 电影 / 综艺 / 纪录片
            //   ★热播行用 rexxar 主题片单（`tv_hot` / `movie_hot` / `show_hot`）：
            //     「热门」这个标签在 rexxar 推荐流里是无效组合（total=0），片单才拿得到数据。
            doubanCollection("douban.tvHot", title: "剧集推荐", subtitle: "豆瓣 · 本周热播",
                             collectionID: "tv_hot", count: 236),
            doubanCollection("douban.movieHot", title: "电影推荐", subtitle: "豆瓣 · 本周热门",
                             collectionID: "movie_hot", count: 30),
            doubanCollection("douban.variety", title: "综艺推荐", subtitle: "豆瓣 · 综艺热播",
                             collectionID: "show_hot", count: 59),
            // ★豆瓣把纪录片归在 `type=movie` 下：provider 会把 `.documentary` 映射到 movie 入口，
            //   但条目 kind 仍记作纪录片，方便「只看可播放」按正确类型打分。
            doubanTag("douban.documentary", title: "纪录片", subtitle: "豆瓣 · 高分纪录片",
                      tag: "纪录片", kind: .documentary),
            // ③ 榜单 · 经典
            doubanCollection("douban.top250", title: "豆瓣 Top 250", subtitle: "高分电影 · 按名次",
                             collectionID: "movie_top250", count: 250),
            // ④ 题材
            doubanTag("douban.comedy", title: "喜剧", subtitle: "豆瓣 · 高分喜剧", tag: "喜剧"),
            doubanTag("douban.drama", title: "剧情片", subtitle: "豆瓣 · 高分剧情", tag: "剧情"),
            doubanTag("douban.mystery", title: "悬疑烧脑", subtitle: "豆瓣 · 一追到底", tag: "悬疑"),
            doubanTag("douban.scifi", title: "科幻", subtitle: "豆瓣 · 想象力的边界", tag: "科幻"),
            doubanTag("douban.action", title: "动作", subtitle: "豆瓣 · 肾上腺素", tag: "动作"),
            // ⑤ 主题
            doubanTag("douban.cold", title: "冷门佳片", subtitle: "豆瓣 · 被低估的好片", tag: "冷门佳片"),
            doubanTag("douban.healing", title: "治愈", subtitle: "豆瓣 · 温柔轻盈", tag: "治愈"),
            // ⑥ 年代
            doubanTag("douban.90s", title: "九十年代", subtitle: "豆瓣 · 90 年代经典", tag: "90年代"),
            // ⑦ 地区
            doubanTag("douban.koreanTV", title: "韩剧", subtitle: "豆瓣 · 高分韩剧",
                      tag: "韩剧", kind: .tv),
            doubanTag("douban.domesticTV", title: "国产剧", subtitle: "豆瓣 · 高分国产剧",
                      tag: "国产剧", kind: .tv),
            // ⑧ 动画
            doubanTag("douban.animeMovie", title: "动画电影", subtitle: "豆瓣 · 高分动画",
                      tag: "动画", kind: .movie),
            // ⑨ TMDB（需要凭据；没配就整行不出现）
            tmdbList("tmdb.topRatedMovie", title: "TMDB 高分电影", subtitle: "全球评分 · TMDB",
                     kind: .movie, sort: "S"),
            tmdbList("tmdb.topRatedTV", title: "TMDB 高分剧集", subtitle: "全球评分 · TMDB",
                     kind: .tv, sort: "S"),
            // ⑩ IMDb / AniList（设置开关控制）
            CatalogPlaylist(id: "imdb.top250", title: "IMDb Top 250", subtitle: "高分榜 · IMDb",
                            group: .chart, source: .imdb,
                            query: {
                                var query = CatalogQuery(source: .imdb)
                                query.chartType = "TOP_RATED_MOVIES"
                                return query
                            }(), itemCount: 250),
            CatalogPlaylist(id: "imdb.popular", title: "IMDb 热门", subtitle: "全球热度榜 · IMDb",
                            group: .chart, source: .imdb,
                            query: {
                                var query = CatalogQuery(source: .imdb)
                                query.chartType = "MOST_POPULAR_MOVIES"
                                return query
                            }(), itemCount: 250),
            CatalogPlaylist(id: "anilist.season", title: "当季新番", subtitle: "本季动画 · AniList",
                            group: .season, source: .anilist,
                            query: {
                                var query = CatalogQuery(source: .anilist)
                                query.season = AniListProvider.season(month: Calendar.current.component(.month, from: Date()))
                                query.seasonYear = Calendar.current.component(.year, from: Date())
                                query.kind = .anime
                                query.sort = "U"
                                return query
                            }(), itemCount: 50)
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

    /// 豆瓣标签行。`sort`：`rank` 高分排序 / `U` 本周热播。
    private static func doubanTag(_ id: String, title: String, subtitle: String,
                                  tag: String, kind: CatalogKind = .movie,
                                  sort: String = "rank") -> CatalogPlaylist {
        var query = CatalogQuery(source: .douban)
        query.tags = [tag]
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
