import Foundation

/// 首页横幅（Hero）的选片策略 —— 移植自鸿蒙 `HomeView.buildHeroPicks`。
///
/// 不是"取推荐流前 N 个"，而是按信号排序后混合类型输出：
///   ① 更新新鲜度（源站 `vod_time`，越近越像"在更/刚上新"）
///   ② 释出新鲜度（`vod_year`）
///   ③ 豆瓣热度（**只读本地缓存**，零网络）
///   ④ 豆瓣评分
///   ⑤ 连载中（"更新至第 N 集"）轻加分
///
/// 候选先做三道过滤：必须有海报、片名非空、备注不是预告/花絮/片段这类非正片；
/// 再按**系列**去重（同一部剧的第 2 季、S02、第二季视为同一系列，只留分最高的一季），
/// 排序后按类型限量（避免 12 张全是电视剧），不足再放宽补齐，最后按类型轮转，
/// 让相邻两张尽量不同类。
///
/// 全部是纯 Foundation 逻辑，`scripts/homehero-probe` 直接编译本文件做离线回归。
struct HeroRating: Equatable, Sendable {
    var rating: Double
    var ratingCount: Int

    init(rating: Double, ratingCount: Int) {
        self.rating = rating
        self.ratingCount = max(0, ratingCount)
    }
}

enum HomeHeroPicker {
    /// 片名归一化在首屏要跑上百条；纯函数结果直接记忆化。
    private static let seriesCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 2048
        return cache
    }()

    private final class RegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: NSRegularExpression] = [:]

        func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
            let key = "\(options.rawValue)|\(pattern)"
            lock.lock()
            if let hit = values[key] {
                lock.unlock()
                return hit
            }
            lock.unlock()
            guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            lock.lock()
            if values.count > 32 { values.removeAll(keepingCapacity: true) }
            values[key] = compiled
            lock.unlock()
            return compiled
        }
    }

    private static let regexCache = RegexCache()

    private static func replace(_ text: String, pattern: String,
                                options: NSRegularExpression.Options = []) -> String {
        guard let re = regexCache.regex(pattern, options: options) else { return text }
        return re.stringByReplacingMatches(in: text,
                                           range: NSRange(text.startIndex..<text.endIndex, in: text),
                                           withTemplate: "")
    }

    /// 不进推荐位的"非正片"备注（与鸿蒙 `HERO_JUNK_RE` 一致）
    static let junkKeywords = ["预告", "花絮", "片花", "片段", "抢先", "特辑", "解读", "剪辑", "混剪"]

    /// 不进推荐位的节目类型。短剧/体育赛事即使源站排在最前也不上首页大图。
    static let blockedKindKeywords = [
        "短剧", "微短剧", "篮球", "足球", "体育", "赛事", "NBA", "CBA",
        "预告", "花絮", "解说", "影评", "课堂", "两性", "写真"
    ]

    /// 推荐位只收「正经节目」：电影 / 电视剧 / 综艺 / 动漫 / 纪录片。
    /// 源站没给 typeName 时不硬拦，避免把正常节目误杀。
    static let allowedKindKeywords = ["电影", "影片", "剧", "综艺", "动漫", "动画", "纪录"]

    static func isEligible(_ movie: Movie) -> Bool {
        let kind = movie.typeName.trimmingCharacters(in: .whitespaces)
        let text = kind + " " + movie.name
        if blockedKindKeywords.contains(where: { text.contains($0) }) { return false }
        if kind.isEmpty { return true }
        return allowedKindKeywords.contains { kind.contains($0) }
    }

    /// 结尾噪词：按长度降序，保证「国语版」先于「国语」被剥离。
    private static let tailNoise: [String] = [
        "导演剪辑版", "未删减版", "加长版", "重制版", "修复版", "完整版", "抢先版",
        "国语版", "粤语版", "普通话版", "双语版", "中字版", "原声版",
        "粤语中字", "国语中字", "中文字幕", "日语版", "英语版", "韩语版",
        "2160p", "1080p", "720p", "bluray", "hdtv", "web-dl",
        "高清版", "高清", "蓝光", "抢先", "枪版",
        "国语配音", "粤语配音", "国语", "粤语", "普通话", "双语", "粤配", "国配", "中配", "中字",
        "港版", "台湾版", "台配", "内地版",
        "4k", "hd", "tc", "ts", "cam", "hdtc",
        "全集", "已完结", "更新中", "完结"
    ]

    private static let seasonPatterns: [String] = [
        #"第[一二三四五六七八九十百0-9]+[季部辑]"#,
        #"(?i)season\s*[0-9]{1,2}"#,
        #"(?i)(^|[^a-z0-9])s[0-9]{1,2}($|[^a-z0-9])"#
    ]

    // MARK: - 片名归一

    /// 系列基名：同一部剧的各季归到同一个 key。
    ///
    /// 保守闸门与鸿蒙一致：结果长度 < 2 视为不可聚合；不做模糊匹配与繁简转换；
    /// 特别篇 / 番外 / 剧场版 / OVA 不剥离（与正片保持不同 key）。
    static func seriesKey(_ raw: String) -> String {
        let cacheKey = raw as NSString
        if let hit = seriesCache.object(forKey: cacheKey) { return hit as String }
        let value = computeSeriesKey(raw)
        seriesCache.setObject(value as NSString, forKey: cacheKey)
        return value
    }

    private static func computeSeriesKey(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = text
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "【", with: "[")
            .replacingOccurrences(of: "】", with: "]")
            .lowercased()

        // 括号片段（别名/语言/年份）先丢掉；季标记随后单独剥。
        text = replace(text, pattern: #"[\(\[][^\)\]]*[\)\]]"#)
        for pattern in seasonPatterns {
            text = replace(text, pattern: pattern)
        }
        // 只留字母 / 数字 / 汉字，标点与空白一律去掉。
        let kept = text.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
        }
        var key = String(String.UnicodeScalarView(kept))

        // 反复剥「结尾噪词 + 结尾年份」直到稳定：
        // 「XXX粤语2026」→ 剥年份 →「XXX粤语」→ 剥噪词 →「XXX」。
        var changed = true
        while changed && !key.isEmpty {
            changed = false
            for noise in tailNoise where key.count > noise.count && key.hasSuffix(noise) {
                key.removeLast(noise.count)
                changed = true
                break
            }
            if let re = regexCache.regex(#"(19|20)[0-9]{2}$"#),
               let match = re.firstMatch(in: key, range: NSRange(key.startIndex..<key.endIndex, in: key)),
               let range = Range(match.range, in: key) {
                key.removeSubrange(range)
                changed = true
            }
        }
        return key.count >= 2 ? key : ""
    }

    // MARK: - 打分

    static func score(_ movie: Movie, now: Date = Date(), rating: HeroRating? = nil) -> Double {
        var score = 0.0

        if movie.updateMs > 0 {
            let days = (now.timeIntervalSince1970 * 1000 - movie.updateMs) / 86_400_000
            switch days {
            case ...1: score += 4
            case ...3: score += 3.4
            case ...7: score += 2.8
            case ...15: score += 2.2
            case ...30: score += 1.6
            case ...90: score += 1
            default: score += 0.4
            }
        } else {
            score += 1.2 // 源站没给时间：中性分
        }

        let currentYear = Calendar(identifier: .gregorian).component(.year, from: now)
        if let year = Int(movie.year.trimmingCharacters(in: .whitespaces)), year > 1970 {
            if year >= currentYear {
                score += 2
            } else if year >= currentYear - 1 {
                score += 1.2
            } else if year >= currentYear - 3 {
                score += 0.6
            } else {
                score += 0.2
            }
        } else {
            score += 0.6
        }

        if let rating {
            let count = rating.ratingCount
            if count >= 100_000 {
                score += 3
            } else if count >= 50_000 {
                score += 2.6
            } else if count >= 20_000 {
                score += 2.2
            } else if count >= 5_000 {
                score += 1.7
            } else if count >= 1_000 {
                score += 1.2
            } else if count >= 100 {
                score += 0.7
            }
            let value = rating.rating
            if value >= 8.5 {
                score += 2
            } else if value >= 8 {
                score += 1.6
            } else if value >= 7.5 {
                score += 1.2
            } else if value >= 7 {
                score += 0.8
            } else if value >= 6 {
                score += 0.4
            }
        }

        if movie.remarks.contains("更新至") || movie.remarks.contains("连载") {
            score += 0.6
        }
        return score
    }

    // MARK: - 选片

    /// 选 `limit` 条横幅片单。`ratings` 是豆瓣**本地缓存**快照（key = `movie.identity`），
    /// 没有命中时按其余信号排序，不发起任何网络请求。
    /// 影片是否命中用户选的偏好类型。
    /// 比对 `typeName` 与偏好词：偏好是「电影」「电视剧」这类大类时用包含匹配，
    /// 因为源站的 typeName 五花八门（「动作片」「欧美剧」「日韩动漫」）。
    static func matchesGenre(_ movie: Movie, _ genres: Set<String>) -> Bool {
        guard !genres.isEmpty else { return false }
        let haystack = movie.typeName + " " + movie.name
        for genre in genres where haystack.contains(genre) { return true }
        return false
    }

    static func pick(from movies: [Movie],
                     limit: Int = 12,
                     ratings: [String: HeroRating] = [:],
                     preferredGenres: Set<String> = [],
                     now: Date = Date()) -> [Movie] {
        guard limit > 0 else { return [] }
        var scored: [(movie: Movie, score: Double, index: Int, seriesKey: String)] = []

        for (index, movie) in movies.enumerated() {
            guard !movie.pic.isEmpty, !movie.name.isEmpty else { continue }
            guard !junkKeywords.contains(where: { movie.remarks.contains($0) }) else { continue }
            guard isEligible(movie) else { continue }
            let key = seriesKey(movie.name)
            guard !key.isEmpty else { continue }
            // ★个性化加权（2026-11-29 用户定稿「首页推荐按个性化配置」）：
            //   命中偏好类型的片加 +2.5 分 —— 足以把偏好类型顶到前排，
            //   但不足以让「三天前才更新的一部冷门片」压过「今天更新的热门片」，
            //   所以推荐不会完全被偏好绑死。
            var value = score(movie, now: now, rating: ratings[movie.identity])
            if !preferredGenres.isEmpty, matchesGenre(movie, preferredGenres) { value += 2.5 }
            scored.append((movie, value, index, key))
        }
        scored.sort {
            $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score
        }
        // ★先打分再按系列去重：同一部剧只留分最高的一季（而不是源站列表里先出现的那一季）。
        var seenSeries = Set<String>()
        let candidates = scored.filter { seenSeries.insert($0.seriesKey).inserted }

        // 同类型限量：保证 12 张里至少混出 3 种类型；候选不够时第二轮回补。
        let cap = max(2, Int(ceil(Double(limit) / 3.0)))
        var picked: [Movie] = []
        var typeCount: [String: Int] = [:]
        for candidate in candidates where picked.count < limit {
            let type = candidate.movie.typeName
            let count = typeCount[type, default: 0]
            guard count < cap else { continue }
            typeCount[type] = count + 1
            picked.append(candidate.movie)
        }
        if picked.count < limit {
            var pickedIDs = Set(picked.map(\.id))
            for candidate in candidates where picked.count < limit {
                guard pickedIDs.insert(candidate.movie.id).inserted else { continue }
                picked.append(candidate.movie)
            }
        }
        return roundRobinByType(picked)
    }

    /// 类型轮转：相邻尽量不同类（剧集/电影/综艺/动漫混排），组内保持原有分数顺序。
    static func roundRobinByType(_ list: [Movie]) -> [Movie] {
        guard list.count > 1 else { return list }
        var groups: [[Movie]] = []
        var indexOfType: [String: Int] = [:]
        for movie in list {
            let type = movie.typeName.isEmpty ? "其他" : movie.typeName
            if let index = indexOfType[type] {
                groups[index].append(movie)
            } else {
                indexOfType[type] = groups.count
                groups.append([movie])
            }
        }
        var out: [Movie] = []
        out.reserveCapacity(list.count)
        var round = 0
        while out.count < list.count && round < list.count {
            for group in groups where round < group.count {
                out.append(group[round])
            }
            round += 1
        }
        return out
    }
}
