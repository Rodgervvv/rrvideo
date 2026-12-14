import Foundation

/// 片名标准化 + 「系列聚合」工具（移植自鸿蒙 `common/TitleKey.ets`）。
///
/// 只 import Foundation：首页多季合并的回归脚本要能在 macOS 上直接编，
/// 不能拖进 SwiftUI / AppTheme（一旦进来探针就编不过）。
///
/// 保守原则：**宁可少合并（多一张卡），也不错合并（放错季）**。
/// 所以基名结果长度 < 2 一律视为不可聚合，调用方跳过。
enum TitleKey {

    // MARK: - 编译/结果缓存

    /// `seriesKey` / `seasonOf` / `displayBase` 在搜索流式上屏、详情找季、
    /// 「已看过」判断里会被高频调用，而每次调用都要跑多条正则。
    /// 这里对**纯函数结果**做记忆化，并缓存正则编译结果；NSCache 本身线程安全。
    private static let seriesCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4096
        return cache
    }()
    private static let seasonCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 4096
        return cache
    }()
    private static let displayCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 2048
        return cache
    }()

    private final class RegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: NSRegularExpression] = [:]

        func regex(_ pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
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
            if values.count > 96 { values.removeAll(keepingCapacity: true) }
            values[key] = compiled
            lock.unlock()
            return compiled
        }
    }

    private static let regexCache = RegexCache()

    #if os(iOS)
    static func compiledRegex(_ pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        regexCache.regex(pattern, options: options)
    }
    #endif

    // MARK: - 词表

    /// 结尾噪词（按长度降序，保证「国语版」先于「国语」被剥离）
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

    /// 开头的语言/版本标记（「粤语版XXX」→「XXX」）
    private static let headNoise: [String] = [
        "国语配音", "粤语配音", "普通话版", "粤语版", "国语版", "双语版", "中字版",
        "粤语", "国语", "普通话", "双语", "粤配", "国配", "港版", "台湾版", "台配"
    ]

    /// 语种/版本标记：**任意位置**都要清掉
    /// ——「诛仙（国语）」「诛仙 粤语版 第2季」本质是同一部片。
    private static let langTagPattern =
        #"中文字幕|中文配音|中文版|国语配音|粤语配音|国语版|粤语版|普通话版|双语版|中字版|原声版|国配|粤配|台配|港配|中配|国语|粤语|普通话|双语|中字|原声"#

    private static let bracketPattern = #"[（(【\[〔][^）)】\]〕]*[）)】\]〕]"#

    // MARK: - 对外

    /// 系列基名 key：同一部剧的各季归到同一个 key。
    /// 返回空串 = 不可聚合（基名过短）。
    static func seriesKey(_ name: String) -> String {
        let cacheKey = name as NSString
        if let hit = seriesCache.object(forKey: cacheKey) { return hit as String }
        let value = computeSeriesKey(name)
        seriesCache.setObject(value as NSString, forKey: cacheKey)
        return value
    }

    private static func computeSeriesKey(_ name: String) -> String {
        var text = base(name)
        guard !text.isEmpty else { return "" }
        text = stripSeasonTag(text)
        // 反复剥离「结尾噪词 + 结尾年份」直到稳定——两者可能交替出现：
        //   「XXX粤语2026」→ 剥年份 → 「XXX粤语」→ 剥噪词 → 「XXX」
        var changed = true
        while changed {
            changed = false
            let a = stripTailNoise(text)
            if a != text { text = a; changed = true }
            let b = stripTailYear(text)
            if b != text { text = b; changed = true }
        }
        return text.count >= 2 ? text : ""
    }

    /// 季号：无季标记返回 0（聚合时按第 1 季处理）。第2部 / 第2辑 与 第2季 同号。
    static func seasonOf(_ name: String) -> Int {
        let cacheKey = name as NSString
        if let hit = seasonCache.object(forKey: cacheKey) { return hit.intValue }
        let value = computeSeasonOf(name)
        seasonCache.setObject(NSNumber(value: value), forKey: cacheKey)
        return value
    }

    private static func computeSeasonOf(_ name: String) -> Int {
        let text = base(name)
        guard !text.isEmpty,
              let re = regexCache.regex(#"第[0-9]+季"#, options: []),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range, in: text) else { return 0 }
        let digits = text[range].dropFirst().dropLast()
        let value = Int(digits) ?? 0
        return value > 0 ? value : 0
    }

    /// 带兜底的季号：片名里没有季标记时用 `fallback`。
    /// 详情页判断「当前是哪一季」用得上 —— 有些源的片名不带季标记，只能靠入口那条记着。
    static func seasonOf(_ name: String, fallback: Int) -> Int {
        let value = seasonOf(name)
        return value > 0 ? value : max(0, fallback)
    }

    /// **展示用**基名：去掉季标记与年份后缀，**保留原始大小写与标点**。
    ///
    /// 为什么单独需要：聚合卡标题若直接用第一条片名，单季条目会显示成「某某第三季」，
    /// 用户看到就以为「没做合并」。必须用基名做标题。
    /// （不能用 `seriesKey`：那是全小写去标点的内部 key，不适合展示。）
    /// 结果过短时回退原片名，绝不返回空串。
    static func displayBase(_ name: String) -> String {
        let cacheKey = name as NSString
        if let hit = displayCache.object(forKey: cacheKey) { return hit as String }
        let value = computeDisplayBase(name)
        displayCache.setObject(value as NSString, forKey: cacheKey)
        return value
    }

    private static func computeDisplayBase(_ name: String) -> String {
        let raw = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        var text = raw
        text = replace(text, pattern: bracketPattern)
        text = replace(text, pattern: #"第[一二三四五六七八九十0-9]+[季部辑]"#)
        text = replace(text, pattern: #"season\s*[0-9]+"#, options: .caseInsensitive)
        text = replace(text, pattern: #"(^|[^a-zA-Z0-9])s\s*[0-9]{1,2}($|[^0-9a-zA-Z])"#,
                       template: "$1", options: [.caseInsensitive])
        text = replace(text, pattern: #"([^0-9])(19|20)[0-9]{2}$"#, template: "$1")
        // 去尾部残留的空白与标点（不含引号：引号交给 key 阶段的 stripPunctuation 统一处理，
        // 这里写进正则只会让转义变得难读）
        text = replace(text, pattern: #"[\s\-_:：·、,，。.!！?？~～|/\\]+$"#)
        text = replace(text, pattern: #"\s{2,}"#, template: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= 2 ? text : raw
    }

    // MARK: - 归一化前段

    /// 公共前段：全角→半角 / 保住季标记 / 去括号 / 去头噪词 / 季归一 / 去语种标记 / 去标点。
    private static func base(_ name: String) -> String {
        var text = toHalfWidth(name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return "" }

        // ★先把季标记归一化并**保住**它（含括号内写法「庆余年（第二季）」「某剧(S02)」）：
        //   下一步要去括号（丢别名/年份），若不先取出来，季号会被一起丢掉 → 聚合错季。
        let normalized = normSeason(text)
        var seasonTag = ""
        if let range = normalized.range(of: #"第[0-9]+季"#, options: .regularExpression) {
            seasonTag = String(normalized[range])
        }

        text = replace(text, pattern: bracketPattern)
        text = stripHeadNoise(text)
        text = normSeason(text)
        text = replace(text, pattern: langTagPattern)
        if !seasonTag.isEmpty && !text.contains(seasonTag) {
            text += seasonTag   // 把括号里找到的季标记补回末尾
        }
        text = stripPunctuation(text)
        return text
    }

    /// 季标记归一：第N季/部/辑（阿拉伯或中文数字）→「第N季」；Season N、S N 同样归一。
    private static func normSeason(_ input: String) -> String {
        var text = input
        // 第N季 / 第N部 / 第N辑（中文数字支持到九十九）
        text = replaceMatches(text, pattern: #"第([0-9]+|[一二三四五六七八九十]+)[季部辑]"#, options: []) { groups in
            let raw = groups[0]
            let digits: String
            // ★必须判 ASCII 数字：`Character.isNumber` 对「二」也返回 true（Unicode 里
            //   汉字数字本身就是数值字符），直接用它会让「第二季」原样不动地漏过去。
            if raw.allSatisfy({ $0.isASCII && $0.isNumber }) {
                digits = raw
            } else if let converted = cn2num(raw) {
                digits = converted
            } else {
                return nil   // 非数字（如「第十一季」里的怪写法）→ 原样保留
            }
            return "第\(trimZero(digits))季"
        }
        // season N → 第N季
        text = replaceMatches(text, pattern: #"season\s*([0-9]+)"#, options: [.caseInsensitive]) { groups in
            "第\(trimZero(groups[0]))季"
        }
        // S N / S0N → 第N季（要求 s 前后不是字母数字，避免误伤词内的 s）
        text = replaceMatches(text, pattern: #"(^|[^a-z0-9])s\s*([0-9]{1,2})($|[^0-9a-z])"#, options: []) { groups in
            "\(groups[0])第\(trimZero(groups[1]))季\(groups[2])"
        }
        // 去季数前导零：第04季 → 第4季
        text = replace(text, pattern: #"第0+([0-9])"#, template: "第$1")
        return text
    }

    /// 移除「第N季」整体（输入须已过 `normSeason`，即季号已是阿拉伯数字）
    private static func stripSeasonTag(_ input: String) -> String {
        replace(input, pattern: #"第[0-9]+季"#)
    }

    /// 全角 → 半角（仅 ASCII 可见区；中文全角标点由后续步骤清除）
    private static func toHalfWidth(_ input: String) -> String {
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

    /// 去空白与标点（保留中英文与数字）
    private static func stripPunctuation(_ input: String) -> String {
        let kept = input.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// 反复剥离**开头**的语言/版本标记
    private static func stripHeadNoise(_ input: String) -> String {
        var text = input
        var changed = true
        while changed {
            changed = false
            for noise in headNoise where text.count > noise.count && text.hasPrefix(noise) {
                text.removeFirst(noise.count)
                changed = true
            }
        }
        return text
    }

    /// 反复剥离**结尾**噪词（严格大于，避免片名本身就被清空）
    private static func stripTailNoise(_ input: String) -> String {
        var text = input
        var changed = true
        while changed {
            changed = false
            for noise in tailNoise where text.count > noise.count && text.hasSuffix(noise) {
                text.removeLast(noise.count)
                changed = true
            }
        }
        return text
    }

    /// 剥离**结尾的年份**。
    /// 安全闸门：年份前至少还有一个非数字字符且剩余长度 ≥ 2，
    /// 这样「2012」「1921」这类片名本身就是年份的影片不会被剥成空串而消失。
    private static func stripTailYear(_ input: String) -> String {
        let ns = input as NSString
        guard let re = regexCache.regex(#"^(.*[^0-9])(19|20)[0-9]{2}$"#, options: []),
              let match = re.firstMatch(in: input, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return input }
        let head = ns.substring(with: match.range(at: 1))
        return head.count >= 2 ? head : input
    }

    // MARK: - 数字

    /// 中文数字 → 阿拉伯；支持一~九十九；非法返回 nil
    private static func cn2num(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let digits = "一二三四五六七八九"
        if text == "十" { return "10" }
        let chars = Array(text)
        if chars.count == 1 {
            guard let index = digits.firstIndex(of: chars[0]) else { return nil }
            return String(index.utf16Offset(in: digits) + 1)
        }
        if chars.count == 2 {
            if chars[0] == "十" {
                guard let index = digits.firstIndex(of: chars[1]) else { return nil }
                return "1" + String(index.utf16Offset(in: digits) + 1)
            }
            if chars[1] == "十" {
                guard let index = digits.firstIndex(of: chars[0]) else { return nil }
                return String(index.utf16Offset(in: digits) + 1) + "0"
            }
            return nil
        }
        if chars.count == 3 && chars[1] == "十" {
            guard let a = digits.firstIndex(of: chars[0]),
                  let b = digits.firstIndex(of: chars[2]) else { return nil }
            return String(a.utf16Offset(in: digits) + 1) + String(b.utf16Offset(in: digits) + 1)
        }
        return nil
    }

    /// 去数字前导零："04" → "4"
    private static func trimZero(_ text: String) -> String {
        var value = text
        while value.count > 1 && value.hasPrefix("0") { value.removeFirst() }
        return value
    }

    // MARK: - 正则小工具

    private static func replace(_ text: String, pattern: String, template: String = "",
                                options: NSRegularExpression.Options = []) -> String {
        guard let re = regexCache.regex(pattern, options: options) else { return text }
        let ns = text as NSString
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length),
                                           withTemplate: template)
    }

    /// 需要按捕获组重写（而不只是套模板）时用这个。
    /// `build` 返回 nil = 这一处保持原样。
    private static func replaceMatches(_ text: String, pattern: String,
                                       options: NSRegularExpression.Options,
                                       _ build: ([String]) -> String?) -> String {
        guard let re = regexCache.regex(pattern, options: options) else { return text }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = text
        for match in matches.reversed() {   // 从后往前替换，前面的 range 才不会被挪位
            var groups: [String] = []
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            guard let replacement = build(groups) else { continue }
            out = (out as NSString).replacingCharacters(in: match.range, with: replacement)
        }
        return out
    }
}
