import Foundation

/// TVmaze 备用封面源（无需 key）。
///
/// 为什么留它：豆瓣对一部分港台/日韩/欧美条目未收录，百科也可能没词条；
/// TVmaze 的中文片名命中率不错（庆余年 → Joy of Life、隐秘的角落 → The Bad Kids…），
/// 而且 `image.original` 实测 1250×1800，比豆瓣 `l_ratio` 的 1080×1620 还大。
///
/// ★中文查询返回的 `score` 只有 ~0.5，没有区分度，**不参与判定**。
///   只用可验证的结构化信号（年份 / 语种 / 制片国家 / 节目类型）加权，
///   并要求「唯一候选」—— 宁可低清，也绝不把别人的海报铺满全屏。
struct TvmazeShow {
    var id: Int = 0
    var name: String = ""
    var language: String = ""
    var premiered: String = ""
    var type: String = ""
    var country: String = ""
    var image: String = ""
    var score: Int = 0
}

enum TvmazeApi {
    private static let searchURL = "https://api.tvmaze.com/search/shows?q="
    private static let acceptScore = 5
    private static let negPrefix = "covern_tvmaze_v1|"
    private static let negTTL: TimeInterval = 7 * 24 * 3600

    private static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        return URLSession(configuration: config)
    }

    /// 该条目是否已被确定性否定（无此剧 / 不可达），命中即零请求
    private static func negCached(_ movie: Movie) -> Bool {
        let key = "\(negPrefix)\(movie.siteKey)|\(movie.vodId)"
        guard let entry = MetaCache.value(key, as: [String: Double].self),
              let stamp = entry["_t"] else { return false }
        return Date().timeIntervalSince1970 - stamp < negTTL
    }

    private static func storeNeg(_ movie: Movie) {
        MetaCache.store("\(negPrefix)\(movie.siteKey)|\(movie.vodId)",
                        ["_t": Date().timeIntervalSince1970])
        MetaCache.trim(prefix: negPrefix, keep: 200)
    }

    static func match(_ movie: Movie) async -> TvmazeShow? {
        if negCached(movie) { return nil }
        // 电影在 TVmaze 里没有条目（它只有剧集），直接放弃
        if isMovie(movie) {
            storeNeg(movie)
            return nil
        }
        var names: [String] = []
        func push(_ raw: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 2, !names.contains(text) else { return }
            names.append(text)
        }
        push(movie.name)
        push(TitleCleaner.searchName(movie.name))
        push(TitleCleaner.seriesKey(movie.name))

        for name in names.prefix(2) {
            guard let list = await search(name) else { return nil }
            if let best = pick(movie, list) { return best }
        }
        storeNeg(movie)
        return nil
    }

    private static func search(_ query: String) async -> [TvmazeShow]? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: searchURL + encoded) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
            return array.prefix(10).compactMap { item in
                guard let show = item["show"] as? [String: Any] else { return nil }
                return toShow(show)
            }
        } catch {
            return nil
        }
    }

    private static func toShow(_ dict: [String: Any]) -> TvmazeShow {
        var show = TvmazeShow()
        show.id = dict["id"] as? Int ?? 0
        show.name = dict["name"] as? String ?? ""
        show.language = dict["language"] as? String ?? ""
        show.premiered = dict["premiered"] as? String ?? ""
        show.type = dict["type"] as? String ?? ""
        // 只取 original：medium 只有 210 宽，比源站 270 还糊
        if let image = dict["image"] as? [String: Any] {
            show.image = image["original"] as? String ?? ""
        }
        if let network = dict["network"] as? [String: Any],
           let country = network["country"] as? [String: Any] {
            show.country = country["code"] as? String ?? ""
        }
        return show
    }

    private static func isMovie(_ movie: Movie) -> Bool {
        movie.typeName.contains("电影") || movie.typeName.hasSuffix("片")
    }

    /// 交叉校验打分（弃用 TVmaze 自带 score）
    ///   +3 首播年份精确相同  +2 中文语种或制片国家 CN/TW/HK  +1 节目类型同族
    ///   −3 年份差 >1          −2 源是剧、TVmaze 却标 Reality
    static func scoreOf(_ movie: Movie, _ show: TvmazeShow) -> Int {
        if isMovie(movie) { return -99 }
        var score = 0
        let premieredYear = show.premiered.count >= 4 ? String(show.premiered.prefix(4)) : ""
        if movie.year.count >= 4, premieredYear.count == 4, let a = Int(movie.year), let b = Int(premieredYear) {
            if a == b { score += 3 }
            else if abs(a - b) > 1 { score -= 3 }
        }
        if show.language == "Chinese" || ["CN", "TW", "HK"].contains(show.country) { score += 2 }
        let isTV = movie.typeName.contains("剧") || movie.typeName.contains("连续") || movie.typeName.contains("电视")
        let isAnime = movie.typeName.contains("动漫") || movie.typeName.contains("动画")
        let isVariety = movie.typeName.contains("综艺") || movie.typeName.contains("真人秀")
        if isTV && (show.type == "Scripted" || show.type == "Documentary") { score += 1 }
        if isAnime && show.type == "Animation" { score += 1 }
        if isVariety && show.type == "Reality" { score += 1 }
        if isTV && show.type == "Reality" { score -= 2 }
        return score
    }

    /// 选唯一过阈值者；多个并列 → 全拒绝（宁可低清，不可张冠李戴）
    private static func pick(_ movie: Movie, _ list: [TvmazeShow]) -> TvmazeShow? {
        var best: TvmazeShow?
        var pass = 0
        for item in list {
            var show = item
            show.score = scoreOf(movie, show)
            guard show.score >= acceptScore, !show.image.isEmpty else { continue }
            pass += 1
            if best == nil || show.score > best!.score { best = show }
        }
        if pass != 1 { return nil }
        return best
    }
}

/// 片名清洗（TVmaze / 评分链路共用）。
enum TitleCleaner {
    enum KindHint {
        case movie, tv, other
    }

    /// 粗分类：只用来给联想/评分加「类型护栏」。
    /// ★不与 `MediaKind` 共用关键词：Core 层必须能在 macOS 上脱离 SwiftUI 编译（回归脚本要用）。
    static func kindHint(_ typeName: String) -> KindHint {
        guard !typeName.isEmpty else { return .other }
        let tvWords = ["剧", "动漫", "综艺", "真人秀", "脱口秀", "番剧", "少儿", "儿童"]
        // ★「动画片 / 剧情片 / 动作片」是电影，不是剧集。必须先按「片」判电影，
        //   否则动画片会被当成 TV，IMDb 联想会错配到同名的剧集（疯狂动物城 → Zootopia+）。
        if typeName.hasSuffix("片") || typeName.contains("电影") || typeName.contains("影片") {
            return .movie
        }
        if tvWords.contains(where: { typeName.contains($0) }) { return .tv }
        return .other
    }

    /// 搜索用名：去季标记、去括号补充、去语言/画质噪声
    static func searchName(_ raw: String) -> String {
        var text = raw
        for pattern in [#"[\(\[][^\)\]]*[\)\]]"#,
                        #"第[一二三四五六七八九十百0-9]+季"#,
                        #"(国语|粤语|中字|双语|原声|HD|蓝光|完整版|全集)"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 剧集主名：去掉「第二季」「特别篇」等，只留主干
    static func seriesKey(_ raw: String) -> String {
        var text = searchName(raw)
        text = text.replacingOccurrences(of: #"\s*[\(（]?第[一二三四五六七八九十0-9]+[季部][\)）]?"#,
                                         with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
