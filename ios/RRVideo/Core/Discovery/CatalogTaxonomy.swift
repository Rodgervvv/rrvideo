import Foundation

/// 统一分类表：中文题材 / 地区 / 年代 ↔ 各 provider 的参数映射。
///
/// 纪律：
///   - 页面语言统一（剧情/科幻/悬疑…），各 provider 只在自己的映射表里翻译成 genre id / tag。
///   - 映射不上就**不展示该分类**，不要拿猜测去覆盖源的数据。
///   - 豆瓣 tag 与 TMDB genre id 都是实测值（见 DESIGN.md §6）。
enum CatalogTaxonomy {

    // MARK: - 内容形态

    struct KindOption: Identifiable, Hashable, Sendable {

        var id: String { key }
        var key: String
        var name: String
        var kindKey: String
        /// 豆瓣内容形态标签（`new_search_subjects` 的 tags 首项）。
        var doubanTag: String
        /// TMDB discover 路径：movie / tv。
        var tmdbPath: String?
        var anilist: Bool = false
    }

    static let kinds: [KindOption] = [
        KindOption(key: "movie", name: "电影", kindKey: "movie",
                   doubanTag: "电影", tmdbPath: "movie"),
        KindOption(key: "tv", name: "剧集", kindKey: "tv",
                   doubanTag: "电视剧", tmdbPath: "tv"),
        KindOption(key: "anime", name: "动画", kindKey: "anime",
                   doubanTag: "动画", tmdbPath: "tv", anilist: true),
        KindOption(key: "variety", name: "综艺", kindKey: "variety",
                   doubanTag: "综艺", tmdbPath: "tv"),
        KindOption(key: "documentary", name: "纪录片", kindKey: "documentary",
                   doubanTag: "纪录片", tmdbPath: nil)
    ]

    // MARK: - 题材

    struct GenreOption: Identifiable, Hashable, Sendable {
        var id: String { name }
        var name: String
        /// TMDB movie / tv 共用的 genre id（实测：动作 28、冒险 12、动画 16、喜剧 35、
        /// 犯罪 80、纪录 99、剧情 18、家庭 10751、奇幻 14、历史 36、恐怖 27、音乐 10402、
        /// 悬疑 9648、爱情 10749、科幻 878、惊悚 53、战争 10752、西部 37）。
        var tmdbID: Int?
        /// 豆瓣组合检索用的题材标签（与内容形态拼接：`电影,科幻`）。
        var doubanTag: String?
        /// AniList 类型名。
        var anilist: String?
    }

    static let genres: [GenreOption] = [
        GenreOption(name: "剧情", tmdbID: 18, doubanTag: "剧情", anilist: "Drama"),
        GenreOption(name: "喜剧", tmdbID: 35, doubanTag: "喜剧", anilist: "Comedy"),
        GenreOption(name: "动作", tmdbID: 28, doubanTag: "动作", anilist: "Action"),
        GenreOption(name: "爱情", tmdbID: 10749, doubanTag: "爱情", anilist: "Romance"),
        GenreOption(name: "科幻", tmdbID: 878, doubanTag: "科幻", anilist: "Sci-Fi"),
        GenreOption(name: "悬疑", tmdbID: 9648, doubanTag: "悬疑", anilist: "Mystery"),
        GenreOption(name: "犯罪", tmdbID: 80, doubanTag: "犯罪", anilist: "Crime"),
        GenreOption(name: "恐怖", tmdbID: 27, doubanTag: "恐怖", anilist: "Horror"),
        GenreOption(name: "奇幻", tmdbID: 14, doubanTag: "奇幻", anilist: "Fantasy"),
        GenreOption(name: "冒险", tmdbID: 12, doubanTag: "冒险", anilist: "Adventure"),
        GenreOption(name: "历史", tmdbID: 36, doubanTag: "历史"),
        GenreOption(name: "战争", tmdbID: 10752, doubanTag: "战争"),
        GenreOption(name: "家庭", tmdbID: 10751, doubanTag: "家庭"),
        GenreOption(name: "音乐", tmdbID: 10402, doubanTag: "音乐"),
        GenreOption(name: "惊悚", tmdbID: 53, doubanTag: "惊悚", anilist: "Thriller"),
        GenreOption(name: "纪录", tmdbID: 99, doubanTag: "纪录片"),
        GenreOption(name: "武侠", tmdbID: nil, doubanTag: "武侠"),
        GenreOption(name: "古装", tmdbID: nil, doubanTag: "古装")
    ]

    // MARK: - 地区

    struct RegionOption: Identifiable, Hashable, Sendable {
        var id: String { name }
        var name: String
        /// TMDB `with_origin_country`（ISO 3166-1）。
        var tmdbCodes: [String]
        /// 豆瓣 `new_search_subjects` 的地区标签。
        var doubanTag: String?
        /// 豆瓣剧集列表用的地区 tag（`type=tv&tag=美剧`）。
        var doubanTVTag: String?
    }

    static let regions: [RegionOption] = [
        RegionOption(name: "华语", tmdbCodes: ["CN", "HK", "TW"], doubanTag: "华语", doubanTVTag: "国产剧"),
        RegionOption(name: "港台", tmdbCodes: ["HK", "TW"], doubanTag: "香港", doubanTVTag: nil),
        RegionOption(name: "日韩", tmdbCodes: ["JP", "KR"], doubanTag: "日本", doubanTVTag: "韩剧"),
        RegionOption(name: "欧美", tmdbCodes: ["US", "GB", "FR", "DE"], doubanTag: "欧美", doubanTVTag: "美剧"),
        RegionOption(name: "英国", tmdbCodes: ["GB"], doubanTag: "英国", doubanTVTag: "英剧"),
        RegionOption(name: "法国", tmdbCodes: ["FR"], doubanTag: "法国", doubanTVTag: nil),
        RegionOption(name: "印度", tmdbCodes: ["IN"], doubanTag: "印度", doubanTVTag: nil),
        RegionOption(name: "泰国", tmdbCodes: ["TH"], doubanTag: "泰国", doubanTVTag: nil)
    ]

    // MARK: - 年代

    struct EraOption: Identifiable, Hashable, Sendable {
        var id: String { name }
        var name: String
        var from: Int
        var to: Int
        /// 豆瓣年代标签（电影列表可用；剧集为空）。
        var doubanMovieTag: String?
    }

    static let eras: [EraOption] = [
        EraOption(name: "2020s", from: 2020, to: 2029, doubanMovieTag: nil),
        EraOption(name: "2010s", from: 2010, to: 2019, doubanMovieTag: "2010年代"),
        EraOption(name: "2000s", from: 2000, to: 2009, doubanMovieTag: "2000年代"),
        EraOption(name: "1990s", from: 1990, to: 1999, doubanMovieTag: "90年代"),
        EraOption(name: "1980s", from: 1980, to: 1989, doubanMovieTag: "80年代"),
        EraOption(name: "更早", from: 1900, to: 1979, doubanMovieTag: "更早")
    ]

    static func genre(named name: String) -> GenreOption? {
        genres.first { $0.name == name }
    }

    static func region(named name: String) -> RegionOption? {
        regions.first { $0.name == name }
    }

    static func kind(named key: String) -> KindOption? {
        kinds.first { $0.key == key }
    }

    /// 把 provider 返回的类型名（中文 / 英文）归一为统一题材名；认不出返回原串。
    static func normalizeGenre(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return text }
        for option in genres {
            if option.name == text || option.doubanTag == text { return option.name }
            if let anilist = option.anilist, anilist.caseInsensitiveCompare(text) == .orderedSame { return option.name }
        }
        // 常见英文别名
        switch text.lowercased() {
        case "science fiction", "sci-fi", "scifi": return "科幻"
        case "romance": return "爱情"
        case "mystery": return "悬疑"
        case "thriller": return "惊悚"
        case "horror": return "恐怖"
        case "fantasy": return "奇幻"
        case "adventure": return "冒险"
        case "action": return "动作"
        case "comedy": return "喜剧"
        case "drama": return "剧情"
        case "crime": return "犯罪"
        case "animation": return "动画"
        case "documentary": return "纪录"
        case "family": return "家庭"
        case "history": return "历史"
        case "war": return "战争"
        case "music": return "音乐"
        case "western": return "西部"
        default: return text
        }
    }

    /// TMDB `zh-CN` genre 名 → 统一题材名（两边基本同名，容错几个）。
    static func normalizeTMDBGenre(_ raw: String) -> String {
        switch raw {
        case "纪录": return "纪录"
        case "科幻": return "科幻"
        case "动作": return "动作"
        case "动画": return "动画"
        default: return normalizeGenre(raw)
        }
    }
}
