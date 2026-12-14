import Foundation

/// 跨源身份与去重（2026-12-13）。
///
/// 首页同时挂豆瓣 / TMDB / IMDb / AniList：同一部片会在不同栏目里以
/// 「中文名 / 英文名 / 日文名」各出现一次 —— 用户看到的就是「重复节目」。
/// 这里给出统一的身份判断，供首页各栏、推荐池、片单详情分页共用。
///
/// 纪律：**宁可多留一张卡，也不错并两部不同的片子。**
///   - 外部 ID（IMDb `tt` / 豆瓣 subject / TMDB id / AniList id）相同 → 同一部；
///   - 归一标题相同 + 年份相差 ≤1 + 形态兼容 → 同一部；
///   - 季号必须一致（第 2 季绝不并进第 1 季）；只有「无季标记 ↔ 第 1 季」可合并；
///   - 标题包含只用于中文名，且要求短名 ≥4 字、长度差 ≤3、两边年份都有且相差 ≤1。
///
/// 归一标题会**保留季号**（豆瓣把每一季当独立条目，`TitleMeta.normalized` 会剥掉季号，
/// 直接用会把「熊家餐馆 第五季」并进「第一季」，所以这里独立实现）。
enum CatalogIdentity {

    // MARK: - 标题

    /// 归一后的标题：`base` 是不含季标记的主体，`season` 是季号（0 = 未标注）。
    struct Title: Hashable, Sendable {
        var base: String
        var season: Int

        init(base: String, season: Int = 0) {
            self.base = base
            self.season = season
        }

        /// 无季标记与第 1 季视为同一档：跨源时 TMDB 常常只给总剧名，豆瓣按季拆分。
        var seasonBucket: Int { season <= 1 ? 1 : season }

        var isValid: Bool { !base.isEmpty && base.count >= 2 }
    }

    /// 归一化：全角转半角 → 处理括号补充信息 → 统一季标记 → 去尾年份 → 去标点。
    static func title(_ raw: String) -> Title {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Title(base: "") }
        text = halfWidth(text)

        // ① 括号：年份 / 语言 / 画质 / 版本这类噪声直接丢弃；季标记取出来当季号；
        //    「（上）」「（剧场版）」这类**区分作品**的内容保留，避免把上下部并成一部。
        var bracketSeason = 0
        var bracketText = ""
        text = stripBrackets(text) { content in
            if let season = seasonNumber(in: content) {
                if bracketSeason == 0 { bracketSeason = season }
                return .drop
            }
            if isNoiseBracket(content) { return .drop }
            bracketText += content
            return .keep
        }

        // ② 季标记：第N季/部/辑/期、Season N、S N → 提取并去掉。
        var season = bracketSeason
        if let value = seasonNumber(in: text) { season = value }
        text = removeSeasonMarkers(text)
        text += " " + bracketText
        // 括号外的季标记被去掉后，尾部可能又露出一个（「某剧 第二季 特别篇」）。
        if let value = seasonNumber(in: text), season == 0 { season = value }
        text = removeSeasonMarkers(text)

        // ③ 结尾年份（拦住「2012」「1917」这类片名本身就是年份的极端情况）。
        text = stripTrailingYear(text)

        // ④ 去标点与空白，只留中日韩文字与字母数字。
        text = text.lowercased()
        let kept = text.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
        }
        return Title(base: String(String.UnicodeScalarView(kept)), season: season)
    }

    /// 一部作品的全部标题（正名 / 原名 / 别名）。用于跨语言、跨源比对。
    static func titles(_ work: CatalogWork) -> [Title] {
        titles(forStrings: titleStrings(work))
    }

    /// 给定一组标题字符串 → 归一化后的标题（去重、过滤过短）。
    /// 页面重建去重表时可以按字符串缓存结果（`Title` 只含字符串，翻译后重新归一即可）。
    static func titles(forStrings strings: [String]) -> [Title] {
        var output: [Title] = []
        var seen: Set<Title> = []
        for raw in strings {
            let normalized = title(raw)
            guard normalized.isValid, seen.insert(normalized).inserted else { continue }
            output.append(normalized)
        }
        return output
    }

    static func titleStrings(_ work: CatalogWork) -> [String] {
        var output: [String] = []
        func push(_ raw: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.hasPrefix("MyAnimeList#"),
                  !output.contains(text) else { return }
            output.append(text)
        }
        push(work.title)
        push(work.originalTitle)
        for alias in work.aliases { push(alias) }
        return output
    }

    static func hasCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    /// 是否已经有中文标题（含原名 / 别名 / 翻译结果）。
    /// 推荐池用它挡住「只有英文名、又没桥接到中文条目」的作品，
    /// 避免 `The Last of Us` 与 `最后生还者` 并排出现。
    static func hasChineseTitle(_ work: CatalogWork) -> Bool {
        titleStrings(work).contains(where: hasCJK)
    }

    // MARK: - 身份判断

    /// 两条作品记录是不是同一部。
    static func same(_ a: CatalogWork, _ b: CatalogWork) -> Bool {
        if !externalIDs(a).isDisjoint(with: externalIDs(b)) { return true }
        guard compatibleKinds(a.kind, b.kind) else { return false }
        guard yearsCompatible(a.year, b.year) else { return false }
        let aTitles = titles(a)
        let bTitles = titles(b)
        for l in aTitles {
            for r in bTitles {
                if l.base == r.base, l.seasonBucket == r.seasonBucket { return true }
                if containmentMatch(l, r, a.year, b.year) { return true }
            }
        }
        return false
    }

    /// 外部 ID：来自各源记录本身（`imdbID` 与 provider 的 sourceID）。
    static func externalIDs(_ work: CatalogWork) -> Set<String> {
        var output: Set<String> = []
        for record in work.sources {
            if let imdb = record.imdbID, !imdb.isEmpty {
                output.insert("imdb:\(imdb)")
            }
            switch record.source {
            case .imdb:
                if record.sourceID.hasPrefix("tt") { output.insert("imdb:\(record.sourceID)") }
            case .douban:
                if !record.sourceID.isEmpty { output.insert("douban:\(record.sourceID)") }
            case .tmdb:
                if !record.sourceID.isEmpty {
                    output.insert("tmdb:\(kindFamily(record.kind)):\(record.sourceID)")
                }
            case .anilist:
                if !record.sourceID.isEmpty { output.insert("anilist:\(record.sourceID)") }
            }
        }
        return output
    }

    /// 内容形态兼容：电影/纪录片/动画互相兼容，剧集/综艺/动画互相兼容；
    /// 电影与剧集同名同年不合并（「电影版 / 剧版」是两部作品）。
    static func compatibleKinds(_ a: CatalogKind, _ b: CatalogKind) -> Bool {
        if a == b { return true }
        let tvLike: (CatalogKind) -> Bool = { $0 == .tv || $0 == .variety || $0 == .anime }
        let movieLike: (CatalogKind) -> Bool = { $0 == .movie || $0 == .documentary || $0 == .anime }
        return (tvLike(a) && tvLike(b)) || (movieLike(a) && movieLike(b))
    }

    static func kindFamily(_ kind: CatalogKind) -> String {
        switch kind {
        case .movie, .documentary: return "movie"
        case .tv, .variety, .anime: return "tv"
        }
    }

    private static func yearsCompatible(_ a: Int?, _ b: Int?) -> Bool {
        guard let a, let b else { return true }   // 缺年份时按标题判断（与合并器同一条纪律）
        return abs(a - b) <= 1
    }

    /// 标题包含：只对中文名生效，且年份必须都有、相差 ≤1，短名 ≥4 字、长度差 ≤3。
    /// 典型作用：「蝙蝠侠：黑暗骑士」与机器翻译的「黑暗骑士」识别为同一部。
    private static func containmentMatch(_ a: Title, _ b: Title,
                                         _ aYear: Int?, _ bYear: Int?) -> Bool {
        guard a.seasonBucket == b.seasonBucket,
              let ya = aYear, let yb = bYear, abs(ya - yb) <= 1 else { return false }
        let short = a.base.count <= b.base.count ? a.base : b.base
        let long = a.base.count <= b.base.count ? b.base : a.base
        guard short.count >= 4, long.count - short.count <= 3, long.contains(short),
              hasCJK(short) else { return false }
        return true
    }

    /// 逐条去重：保留先出现的（首页按栏目优先级调用，先到先得）。
    static func unique(_ works: [CatalogWork]) -> [CatalogWork] {
        var index = DedupeIndex()
        return works.filter { index.insert($0) }
    }

    // MARK: - 去重索引

    /// 增量去重索引：`insert` 返回 false 表示这条作品已经在前面出现过。
    ///
    /// 为什么不是简单的 id `Set`：跨源比对既有一对多的标题别名，
    /// 又有「中文短名包含于长名」的模糊情况，必须按归一标题逐条比对。
    struct DedupeIndex {
        private struct Entry {
            var base: String
            var seasonBucket: Int
            var years: Set<Int> = []
            /// 该标题出现过「没有年份」的记录：同标题 + 一方缺年份按合并器的规则视为同一部。
            var yearUnknown = false

            /// 能参与「包含」比对：中文名且 ≥4 字。
            var comparable: Bool { base.count >= 4 && CatalogIdentity.hasCJK(base) && !base.isEmpty }
        }

        private var externals: Set<String> = []
        private var entries: [String: Entry] = [:]

        init() {}

        init(_ works: [CatalogWork]) {
            for work in works { insert(work) }
        }

        /// 便捷入口：内部自己归一化标题（单次去重、探针够用）。
        @discardableResult
        mutating func insert(_ work: CatalogWork) -> Bool {
            insert(work, titles: CatalogIdentity.titles(work))
        }

        func contains(_ work: CatalogWork) -> Bool {
            contains(work, titles: CatalogIdentity.titles(work))
        }

        // MARK: 复用归一化结果

        /// 首页一次要重建几十次去重表，正文标题的正则归一化很贵；
        /// 调用方可以先把 `CatalogIdentity.titles(work)` 算好缓存起来，这里只做比对。
        @discardableResult
        mutating func insert(_ work: CatalogWork, titles: [CatalogIdentity.Title]) -> Bool {
            guard !contains(work, titles: titles) else { return false }
            remember(work, titles: titles)
            return true
        }

        func contains(_ work: CatalogWork, titles: [CatalogIdentity.Title]) -> Bool {
            if !externals.isDisjoint(with: CatalogIdentity.externalIDs(work)) { return true }
            for title in titles {
                let key = entryKey(title)
                if let entry = entries[key], overlaps(entry, year: work.year) { return true }
            }
            // 兜底：中文短名被另一条更长的标题包含（如「黑暗骑士」⊂「蝙蝠侠黑暗骑士」）。
            guard let year = work.year else { return false }
            for entry in entries.values where entry.comparable {
                guard entry.years.contains(where: { abs($0 - year) <= 1 }) else { continue }
                for title in titles where title.isValid && CatalogIdentity.hasCJK(title.base) {
                    let short = title.base.count <= entry.base.count ? title.base : entry.base
                    let long = title.base.count <= entry.base.count ? entry.base : title.base
                    guard short.count >= 4, long.count - short.count <= 3, long.contains(short),
                          title.seasonBucket == entry.seasonBucket else { continue }
                    return true
                }
            }
            return false
        }

        private mutating func remember(_ work: CatalogWork, titles: [CatalogIdentity.Title]) {
            externals.formUnion(CatalogIdentity.externalIDs(work))
            for title in titles {
                let key = entryKey(title)
                var entry = entries[key] ?? Entry(base: title.base, seasonBucket: title.seasonBucket)
                if let year = work.year {
                    entry.years.insert(year)
                } else {
                    entry.yearUnknown = true
                }
                entries[key] = entry
            }
        }

        private func overlaps(_ entry: Entry, year: Int?) -> Bool {
            guard let year else { return true }
            if entry.yearUnknown { return true }
            return entry.years.contains(where: { abs($0 - year) <= 1 })
        }

        private func entryKey(_ title: Title) -> String {
            "\(title.seasonBucket)|\(title.base)"
        }
    }

    // MARK: - 归一化细节

    private enum BracketDecision { case drop, keep }

    // iOS 只共享已编译的表达式，不共用片源去噪和目录身份规则。
    private static func expression(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        #if os(iOS)
        return TitleKey.compiledRegex(pattern, options: options)
        #else
        return try? NSRegularExpression(pattern: pattern, options: options)
        #endif
    }

    private static func stripBrackets(_ text: String,
                                      decide: (String) -> BracketDecision) -> String {
        guard let regex = expression(bracketPattern) else { return text }
        var output = ""
        var cursor = text.startIndex
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(match.range, in: text) else { continue }
            output += text[cursor..<range.lowerBound]
            let inner = ns.substring(with: NSRange(location: match.range.location + 1,
                                                   length: max(0, match.range.length - 2)))
            if decide(inner) == .keep { output += " \(inner) " }
            cursor = range.upperBound
        }
        output += text[cursor...]
        return output
    }

    private static let bracketPattern = #"[（(【\[〔][^）)】\]〕]*[）)】\]〕]"#

    private static let noiseKeywords: [String] = [
        "国语", "粤语", "普通话", "双语", "中字", "字幕", "配音", "原声",
        "高清", "蓝光", "枪版", "抢先", "未删减", "加长", "完整版", "导演剪辑",
        "重制", "修复", "tv版", "web-dl", "bluray", "hdtv", "2160p", "1080p", "720p", "4k", "hd"
    ]

    private static func isNoiseBracket(_ content: String) -> Bool {
        let text = halfWidth(content).lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true }
        if text.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil { return true }
        if text.range(of: #"^[0-9:：_\-/]+$"#, options: .regularExpression) != nil { return true }
        return noiseKeywords.contains { text.contains($0) }
    }

    /// 季号提取，认不得返回 nil。支持阿拉伯/中文数字，`季 / 部 / 辑 / 期`，`Season N`，`S N`。
    static func seasonNumber(in raw: String) -> Int? {
        var text = halfWidth(raw)
        // Season N → 第N季
        text = replace(text, pattern: #"season\s*([0-9]+)"#,
                       options: .caseInsensitive, template: "第$1季")
        // 独立的 S N → 第N季（前后不能贴着字母数字）
        text = replace(text, pattern: #"(^|[^0-9a-zA-Z])s\s*([0-9]{1,2})($|[^0-9a-zA-Z])"#,
                       options: .caseInsensitive, template: "$1第$2季$3")
        guard let regex = expression(#"第([0-9]+|[一二三四五六七八九十两]+)[季部辑期]"#),
              let match = regex.firstMatch(in: text,
                                           range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges > 1 else { return nil }
        let group = (text as NSString).substring(with: match.range(at: 1))
        return chineseNumber(group)
    }

    private static func removeSeasonMarkers(_ text: String) -> String {
        var output = replace(text, pattern: #"season\s*[0-9]+"#, options: .caseInsensitive)
        output = replace(output, pattern: #"(^|[^0-9a-zA-Z])s\s*[0-9]{1,2}($|[^0-9a-zA-Z])"#,
                         options: .caseInsensitive, template: "$1 $2")
        output = replace(output, pattern: #"第([0-9]+|[一二三四五六七八九十两]+)[季部辑期]"#)
        return output
    }

    private static func chineseNumber(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(text) { return value > 0 ? value : nil }
        let digits: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        if text == "十" { return 10 }
        let chars = Array(text)
        if chars.count == 1 { return digits[chars[0]] }
        if chars.count == 2, chars[0] == "十" { return 10 + (digits[chars[1]] ?? 0) }
        if chars.count == 2, chars[1] == "十" { return (digits[chars[0]] ?? 0) * 10 }
        if chars.count == 3, chars[1] == "十" {
            return (digits[chars[0]] ?? 0) * 10 + (digits[chars[2]] ?? 0)
        }
        return nil
    }

    /// 结尾年份：前面至少有一个非数字字符、且剩余长度 ≥2 才剥（保住「2012」「1917」）。
    private static func stripTrailingYear(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = text.range(of: #"(19|20)\d{2}"#, options: [.regularExpression, .backwards]),
              range.upperBound == text.endIndex else { return text }
        let head = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard head.count >= 2, head.contains(where: { !$0.isNumber }) else { return text }
        text = head
        return text
    }

    private static func halfWidth(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            if scalar.value == 0x3000 {
                out.append(" ")
            } else if (0xFF01...0xFF5E).contains(scalar.value),
                      let folded = UnicodeScalar(scalar.value - 0xFEE0) {
                out.append(Character(folded))
            } else {
                out.append(Character(scalar))
            }
        }
        return out
    }

    private static func replace(_ text: String, pattern: String,
                                options: NSRegularExpression.Options = [],
                                template: String = "") -> String {
        guard let regex = expression(pattern, options: options) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
