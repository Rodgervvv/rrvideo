import Foundation

/// 海报墙的目录层模型。
///
/// 分工（与 DESIGN.md §6.6 一致）：
///   - `CatalogRecord` = 单个 provider 的原始条目（豆瓣 / TMDB / IMDb / AniList）。
///   - `CatalogWork`   = 合并后的作品，页面只消费它；评分、海报、简介等字段逐项择优。
///   - `CatalogPlaylist` = 一个片单（榜单 / 主题 / 地区 / 当季），描述「怎么取、取什么」。
enum CatalogSource: String, Codable, Hashable, Sendable {
    case douban, tmdb, imdb, anilist
}

enum CatalogKind: String, Codable, Hashable, Sendable {
    case movie, tv, anime, variety, documentary

    var displayName: String {
        switch self {
        case .movie: return "电影"
        case .tv: return "剧集"
        case .anime: return "动画"
        case .variety: return "综艺"
        case .documentary: return "纪录片"
        }
    }
}

/// 单个 provider 的原始条目。
struct CatalogRecord: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var source: CatalogSource
    var sourceID: String
    var title: String
    var originalTitle: String
    var aliases: [String]
    var year: Int?
    var poster: String
    var rating: Double?
    var ratingCount: Int?
    var kind: CatalogKind
    var genres: [String]
    var regions: [String]
    var intro: String
    var episodes: Int?
    var imdbID: String?

    init(source: CatalogSource, sourceID: String, title: String,
         originalTitle: String = "", aliases: [String] = [], year: Int? = nil,
         poster: String = "", rating: Double? = nil, ratingCount: Int? = nil,
         kind: CatalogKind = .movie, genres: [String] = [], regions: [String] = [],
         intro: String = "", episodes: Int? = nil, imdbID: String? = nil) {
        self.id = "\(source.rawValue):\(sourceID)"
        self.source = source
        self.sourceID = sourceID
        self.title = title
        self.originalTitle = originalTitle
        self.aliases = aliases
        self.year = year
        self.poster = poster
        self.rating = rating
        self.ratingCount = ratingCount
        self.kind = kind
        self.genres = genres
        self.regions = regions
        self.intro = intro
        self.episodes = episodes
        self.imdbID = imdbID
    }
}

/// 合并后的作品。页面只消费它；详情页用 `sources` 展示多源评分。
struct CatalogWork: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var originalTitle: String
    var aliases: [String]
    var year: Int?
    var poster: String
    var posterAlternates: [String]
    var rating: Double?
    var ratingSource: String
    var ratingCount: Int?
    var kind: CatalogKind
    var genres: [String]
    var regions: [String]
    var intro: String
    var titleIsTranslated: Bool
    var introIsTranslated: Bool
    var episodes: Int?
    var sources: [CatalogRecord]
    /// 片单里带出的名次（榜单类）。
    var rank: Int?

    /// 「已看过」标记（2026-12-13）。**不参与编解码**（见 `CodingKeys`）：
    /// 它来自 `WatchHistoryStore`，展示前由页面按身份回填 —— 若存进目录缓存，
    /// 同一个 `CatalogWork` 会在缓存有效期内带着过期状态（比如用户刚取消标记）。
    var watched: Bool = false

    /// 显式列出编码字段并**故意漏掉 `watched`**：Swift 对未列入 CodingKeys、
    /// 且有默认值的属性会跳过编解码并保留默认值，所以旧缓存照常解码、新缓存也不带标记。
    private enum CodingKeys: String, CodingKey {
        case id, title, originalTitle, aliases, year, poster, posterAlternates
        case rating, ratingSource, ratingCount, kind, genres, regions, intro
        case titleIsTranslated, introIsTranslated, episodes, sources, rank
    }

    var metaLine: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let region = regions.first, !region.isEmpty { parts.append(region) }
        if let genre = genres.first, !genre.isEmpty { parts.append(genre) }
        return parts.joined(separator: " · ")
    }

    var requiresTranslation: Bool {
        // 标题没有任何中文——交给翻译服务（iOS 18+）。
        !TextCJK.contains(title)
    }

    /// 中文桥接可能改写合并后的 `id`，片单分页仍以榜单来源的条目为准。
    func playlistID(source: CatalogSource) -> String {
        sources.first { $0.source == source }?.id ?? id
    }
}

enum CatalogPlaylistGroup: String, Codable, Hashable, Sendable, CaseIterable {
    case chart, theme, region, season

    var displayName: String {
        switch self {
        case .chart: return "榜单"
        case .theme: return "主题"
        case .region: return "地区"
        case .season: return "当季"
        }
    }
}

/// 一个片单如何取数。
struct CatalogPlaylist: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var subtitle: String
    var group: CatalogPlaylistGroup
    var source: CatalogSource
    var query: CatalogQuery
    var itemCount: Int?
    /// 片单卡拼贴用的海报（≤4 张）；为空时用条目自带海报。
    var mosaic: [String] = []

    /// 仅用于 UI 侧临时编排行（如「为你推荐」）：不参与取数，不需要真实查询。
    static func makeCustom(id: String, title: String, subtitle: String,
                           source: CatalogSource, items: Int?) -> CatalogPlaylist {
        CatalogPlaylist(id: id, title: title, subtitle: subtitle, group: .theme,
                        source: source, query: CatalogQuery(source: source),
                        itemCount: items)
    }

    init(id: String, title: String, subtitle: String, group: CatalogPlaylistGroup,
         source: CatalogSource, query: CatalogQuery, itemCount: Int? = nil,
         mosaic: [String] = []) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.group = group
        self.source = source
        self.query = query
        self.itemCount = itemCount
        self.mosaic = mosaic
    }
}

/// provider 查询描述。不同 provider 只消费自己认识的字段。
struct CatalogQuery: Hashable, Codable, Sendable {
    var source: CatalogSource
    /// 豆瓣 subject_collection id（`movie_top250` 等）。
    var collectionID: String?
    /// 豆瓣 tag 列表（`美剧`、`冷门佳片`、`90年代`…）。
    var tags: [String] = []
    var kind: CatalogKind?
    var genres: [String] = []
    var regions: [String] = []
    var yearFrom: Int?
    var yearTo: Int?
    /// `S` 口碑 / `U` 热门 / `rank` 榜单顺序 / `latest` 最新 / `trending` 本周趋势。
    var sort: String = "S"
    /// IMDb `chartTitles` 的 chartType。
    var chartType: String?
    /// AniList 季节与年份。
    var season: String?
    var seasonYear: Int?

    init(source: CatalogSource) { self.source = source }
}

/// 一页结果。
struct CatalogPage: Sendable {
    var works: [CatalogWork]
    var hasMore: Bool
    var total: Int?
    /// 以条目位置分页的数据源记录原始响应的消费位置，包含展示时跳过的条目。
    var nextOffset: Int? = nil
    /// IMDb 榜单返回的下一页游标。
    var nextCursor: String? = nil

    static let empty = CatalogPage(works: [], hasMore: false, total: nil)

    func nextPlaylistOffset(source: CatalogSource, after offset: Int, limit: Int) -> Int? {
        guard hasMore else { return nil }
        // 老版豆瓣缓存只保存了作品数。从那里续接可能重复读到少量条目，但不会跳过作品。
        let stride = source == .douban ? max(1, works.count) : limit
        return nextOffset ?? (offset + stride)
    }
}

/// 取数失败原因：区分「确认没有」与「这次不可信」，界面据此决定是否写负缓存。
enum CatalogError: Error, Sendable {
    case unavailable(String)
    case throttled
    case notConfigured
    case badResponse
}
