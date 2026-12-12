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

    /// ISO 3166-1 国家/地区代码 → 中文地区名。
    ///
    /// ★卡片第二行必须中文：TMDB `origin_country` 与 AniList `countryOfOrigin` 给的都是
    /// `US` / `JP` / `CN` 这类代码，IMDb 的 `countriesOfOrigin` 也是。直接拼进
    /// `metaLine` 会显示「1994 · United States · 剧情」，所以统一在解析层换成中文。
    /// 认不出的代码返回原文（设置页/详情页仍可追溯到源数据）。
    static func regionName(isoCode raw: String) -> String {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 已经是中文（豆瓣 `countries` 直接给「美国」「中国大陆」）就原样返回。
        if containsCJK(code) { return code }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "US", "USA": return "美国"
        case "CN", "CHN": return "中国大陆"
        case "HK", "HKG": return "中国香港"
        case "TW", "TWN": return "中国台湾"
        case "MO", "MAC": return "中国澳门"
        case "JP", "JPN": return "日本"
        case "KR", "KOR": return "韩国"
        case "KP": return "朝鲜"
        case "GB", "UK", "GBR": return "英国"
        case "IE", "IRL": return "爱尔兰"
        case "FR", "FRA": return "法国"
        case "DE", "DEU": return "德国"
        case "DD": return "东德"
        case "AT", "AUT": return "奥地利"
        case "CH", "CHE": return "瑞士"
        case "IT", "ITA": return "意大利"
        case "ES", "ESP": return "西班牙"
        case "PT", "PRT": return "葡萄牙"
        case "NL", "NLD": return "荷兰"
        case "BE", "BEL": return "比利时"
        case "SE", "SWE": return "瑞典"
        case "NO", "NOR": return "挪威"
        case "DK", "DNK": return "丹麦"
        case "FI", "FIN": return "芬兰"
        case "IS", "ISL": return "冰岛"
        case "PL", "POL": return "波兰"
        case "CZ", "CZE": return "捷克"
        case "SK": return "斯洛伐克"
        case "HU", "HUN": return "匈牙利"
        case "RO": return "罗马尼亚"
        case "BG": return "保加利亚"
        case "GR", "GRC": return "希腊"
        case "RU", "RUS", "SU", "SUN": return "俄罗斯"
        case "UA": return "乌克兰"
        case "TR", "TUR": return "土耳其"
        case "IR", "IRN": return "伊朗"
        case "IL", "ISR": return "以色列"
        case "IN", "IND": return "印度"
        case "TH", "THA": return "泰国"
        case "VN", "VNM": return "越南"
        case "MY", "MYS": return "马来西亚"
        case "SG", "SGP": return "新加坡"
        case "PH", "PHL": return "菲律宾"
        case "ID", "IDN": return "印度尼西亚"
        case "MM": return "缅甸"
        case "KH": return "柬埔寨"
        case "CA", "CAN": return "加拿大"
        case "MX", "MEX": return "墨西哥"
        case "BR", "BRA": return "巴西"
        case "AR", "ARG": return "阿根廷"
        case "CL": return "智利"
        case "CO": return "哥伦比亚"
        case "PE": return "秘鲁"
        case "AU", "AUS": return "澳大利亚"
        case "NZ", "NZL": return "新西兰"
        case "ZA", "ZAF": return "南非"
        case "EG": return "埃及"
        case "NG": return "尼日利亚"
        case "MA": return "摩洛哥"
        case "YU", "YUG": return "南斯拉夫"
        case "CS", "CSK": return "捷克斯洛伐克"
        case "USSR": return "苏联"
        default: return raw
        }
    }

    /// 是否含中文（地区名归一用；不依赖 TextCJK，避免分类表被平台条件编译牵连）。
    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 反向：中文地区名 → ISO 代码（探针与前端筛选用）。
    static func regionCode(named name: String) -> String? {
        if let option = region(named: name), let first = option.tmdbCodes.first { return first }
        switch name {
        case "中国大陆": return "CN"
        case "中国香港": return "HK"
        case "中国台湾": return "TW"
        case "日本": return "JP"
        case "韩国": return "KR"
        case "美国": return "US"
        case "英国": return "GB"
        case "法国": return "FR"
        case "德国": return "DE"
        case "意大利": return "IT"
        case "西班牙": return "ES"
        case "印度": return "IN"
        case "泰国": return "TH"
        case "加拿大": return "CA"
        case "澳大利亚": return "AU"
        case "苏联": return "SU"
        default: return nil
        }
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
