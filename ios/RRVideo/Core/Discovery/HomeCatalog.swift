import Foundation

/// 新版首页的固定编排：精选 / 类型 / 年代 / 片单四套片单配方。
///
/// 只描述「取什么」，不负责取数；取数统一走 `CatalogService`。
enum HomeCatalog {

    // MARK: - 片单配方（v1 固定）

    static var charts: [CatalogPlaylist] {
        [
            CatalogPlaylist(id: "douban.top250", title: "豆瓣电影 Top 250",
                            subtitle: "250 部 · 豆瓣 · 每周更新", group: .chart,
                            source: .douban,
                            query: {
                                var query = CatalogQuery(source: .douban)
                                query.collectionID = "movie_top250"
                                return query
                            }(), itemCount: 250),
            CatalogPlaylist(id: "douban.weekly", title: "一周口碑榜",
                            subtitle: "10 部 · 豆瓣 · 本周", group: .chart,
                            source: .douban,
                            query: {
                                var query = CatalogQuery(source: .douban)
                                query.collectionID = "movie_weekly_best"
                                return query
                            }(), itemCount: 10),
            CatalogPlaylist(id: "tmdb.topRatedMovie", title: "TMDB 高分电影",
                            subtitle: "按评分 · TMDB", group: .chart,
                            source: .tmdb,
                            query: {
                                var query = CatalogQuery(source: .tmdb)
                                query.kind = .movie
                                query.sort = "S"
                                return query
                            }(), itemCount: 20),
            CatalogPlaylist(id: "tmdb.popularTV", title: "TMDB 热播剧集",
                            subtitle: "本周热门 · TMDB", group: .chart,
                            source: .tmdb,
                            query: {
                                var query = CatalogQuery(source: .tmdb)
                                query.kind = .tv
                                query.sort = "U"
                                return query
                            }(), itemCount: 20),
            CatalogPlaylist(id: "tmdb.topRatedTV", title: "TMDB 高分剧集",
                            subtitle: "按评分 · TMDB", group: .chart,
                            source: .tmdb,
                            query: {
                                var query = CatalogQuery(source: .tmdb)
                                query.kind = .tv
                                query.sort = "S"
                                return query
                            }(), itemCount: 20),
            CatalogPlaylist(id: "imdb.top250", title: "IMDb Top 250",
                            subtitle: "250 部 · IMDb · 高分榜", group: .chart,
                            source: .imdb,
                            query: {
                                var query = CatalogQuery(source: .imdb)
                                query.chartType = "TOP_RATED_MOVIES"
                                return query
                            }(), itemCount: 250),
            CatalogPlaylist(id: "douban.cold", title: "冷门佳片",
                            subtitle: "被低估的好片 · 豆瓣", group: .theme,
                            source: .douban,
                            query: {
                                var query = CatalogQuery(source: .douban)
                                query.tags = ["冷门佳片"]
                                query.sort = "rank"
                                return query
                            }(), itemCount: 20),
            CatalogPlaylist(id: "douban.healing", title: "治愈",
                            subtitle: "温柔、轻盈、看完心情好 · 豆瓣", group: .theme,
                            source: .douban,
                            query: {
                                var query = CatalogQuery(source: .douban)
                                query.tags = ["治愈"]
                                query.sort = "rank"
                                return query
                            }(), itemCount: 20),
            CatalogPlaylist(id: "anilist.season", title: "当季新番",
                            subtitle: "本季动画 · AniList", group: .season,
                            source: .anilist,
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

    /// 首页精选里横向滚动的片单行（3–5 个）。
    static var homeRows: [CatalogPlaylist] {
        charts.filter { ["douban.weekly", "tmdb.topRatedMovie", "douban.cold", "tmdb.popularTV", "anilist.season"].contains($0.id) }
    }

    // MARK: - 年代

    static func eraPlaylists(eraName: String) -> [CatalogPlaylist] {
        guard let era = CatalogTaxonomy.eras.first(where: { $0.name == eraName }) else { return [] }
        let from = era.from
        let to = era.to
        var lists: [CatalogPlaylist] = []

        var movieQuery = CatalogQuery(source: .tmdb)
        movieQuery.kind = .movie
        movieQuery.yearFrom = from
        movieQuery.yearTo = to
        movieQuery.sort = "S"
        lists.append(CatalogPlaylist(id: "era.\(eraName).movie", title: "\(era.name) 高分电影",
                                     subtitle: "TMDB · 豆瓣补充", group: .theme,
                                     source: .tmdb, query: movieQuery))

        var tvQuery = CatalogQuery(source: .tmdb)
        tvQuery.kind = .tv
        tvQuery.yearFrom = from
        tvQuery.yearTo = to
        tvQuery.sort = "S"
        lists.append(CatalogPlaylist(id: "era.\(eraName).tv", title: "\(era.name) 高分剧集",
                                     subtitle: "TMDB", group: .theme,
                                     source: .tmdb, query: tvQuery))

        if let tag = era.doubanMovieTag {
            var doubanQuery = CatalogQuery(source: .douban)
            doubanQuery.tags = [tag]
            doubanQuery.sort = "rank"
            doubanQuery.kind = .movie
            lists.append(CatalogPlaylist(id: "era.\(eraName).douban", title: "\(era.name) 豆瓣经典",
                                         subtitle: "豆瓣 · 编辑片单", group: .theme,
                                         source: .douban, query: doubanQuery))
        }
        return lists
    }

    // MARK: - 类型

    static func genrePlaylists(kind: CatalogKind, genre: String?, sort: String) -> [CatalogPlaylist] {
        var playlists: [CatalogPlaylist] = []
        var tmdb = CatalogQuery(source: .tmdb)
        tmdb.kind = kind
        if let genre { tmdb.genres = [genre] }
        tmdb.sort = sort
        let title = genre.map { "\($0) · \(kind.displayName)" } ?? kind.displayName
        playlists.append(CatalogPlaylist(id: "genre.tmdb.\(kind.rawValue).\(genre ?? "all").\(sort)",
                                         title: title, subtitle: "TMDB", group: .theme,
                                         source: .tmdb, query: tmdb))

        if let genre {
            var douban = CatalogQuery(source: .douban)
            douban.kind = kind
            douban.genres = [genre]
            douban.sort = sort
            playlists.append(CatalogPlaylist(id: "genre.douban.\(kind.rawValue).\(genre).\(sort)",
                                             title: "\(genre) · 豆瓣口碑",
                                             subtitle: "豆瓣 · 编辑视角", group: .theme,
                                             source: .douban, query: douban))
        } else if let kindOption = CatalogTaxonomy.option(for: kind) {
            var douban = CatalogQuery(source: .douban)
            douban.tags = [kindOption.doubanTag]
            douban.kind = kind
            douban.sort = sort
            playlists.append(CatalogPlaylist(id: "genre.douban.\(kind.rawValue).all.\(sort)",
                                             title: "\(kind.displayName) · 豆瓣热门",
                                             subtitle: "豆瓣", group: .theme,
                                             source: .douban, query: douban))
        }
        return playlists
    }
}
