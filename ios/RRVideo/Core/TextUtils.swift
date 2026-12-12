import Foundation

/// 单值容错解码：解不出来就 nil，不抛错。
/// `@unchecked Sendable` 因为它只是解码期的临时包装，不外传。
struct Failable<T: Decodable>: Decodable, @unchecked Sendable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}


enum JSONCleaner {
    static func clean(_ source: String) -> String {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        // ★根截取必须按「首个非空白字符」决定，不能先找 `{` 再退而求其次找 `[`：
        //   根是数组 `[{…},{…}]` 时，先按 `{…}` 截取会把方括号丢掉，得到非法 JSON。
        if let firstScalar = text.unicodeScalars.first(where: { !$0.properties.isWhitespace }) {
            if firstScalar == "{", let start = text.firstIndex(of: "{"),
               let end = text.lastIndex(of: "}"), start < end {
                text = String(text[start...end])
            } else if firstScalar == "[", let start = text.firstIndex(of: "["),
                      let end = text.lastIndex(of: "]"), start < end {
                text = String(text[start...end])
            }
        }

        // 必须按 Unicode 标量遍历，不能按 Character。
        // Character 是扩展字形簇，会把 `"` 和紧随其后的变体选择符（U+FE0F）并成一个字符，
        // 于是 `char == "\""` 判不出来，引号状态一乱，URL 里的 `//` 就被当注释整段吃掉。
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        var inString = false
        var escaped = false
        var lineComment = false
        var blockComment = false

        while index < scalars.count {
            let char = scalars[index]
            let nextIndex = index + 1
            let next: Unicode.Scalar? = nextIndex < scalars.count ? scalars[nextIndex] : nil

            if lineComment {
                if char == "\n" || char == "\r" {
                    lineComment = false
                    output.append(char)
                }
                index = nextIndex
                continue
            }
            if blockComment {
                if char == "*", next == "/" {
                    blockComment = false
                    index = nextIndex + 1
                } else {
                    index = nextIndex
                }
                continue
            }
            if inString {
                // ★字符串内的裸控制字符必须转义（2026-11-29 修）：
                //   真实源里会出现 `"优<裸换行>酷"`（小盒子4K 仓有 3 处），JSONSerialization
                //   会直接拒收整份配置。Python 的宽松模式能过，Swift 不能。
                //   `\n` / `\r` / `\t` 保留语义，其余 U+0000–U+001F 丢弃（它们在 JSON 里本就非法）。
                if !escaped, char.value < 0x20 {
                    switch char {
                    case "\n": output.append(contentsOf: "\\n".unicodeScalars)
                    case "\r": output.append(contentsOf: "\\r".unicodeScalars)
                    case "\t": output.append(contentsOf: "\\t".unicodeScalars)
                    default: break
                    }
                    index = nextIndex
                    continue
                }
                output.append(char)
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
                index = nextIndex
                continue
            }
            if char == "\"" {
                inString = true
                output.append(char)
                index = nextIndex
                continue
            }
            if char == "/", next == "/" {
                lineComment = true
                index = nextIndex + 1
                continue
            }
            if char == "/", next == "*" {
                blockComment = true
                index = nextIndex + 1
                continue
            }
            output.append(char)
            index = nextIndex
        }

        // Remove trailing commas before ] or } without touching string content.
        var compact = String.UnicodeScalarView()
        var inStr = false
        var esc = false
        var pendingComma = false
        for char in output {
            if inStr {
                compact.append(char)
                if esc { esc = false }
                else if char == "\\" { esc = true }
                else if char == "\"" { inStr = false }
                continue
            }
            if char == "\"" {
                if pendingComma {
                    compact.append(",")
                    pendingComma = false
                }
                inStr = true
                compact.append(char)
                continue
            }
            if char == "," {
                pendingComma = true
                continue
            }
            if char == "]" || char == "}" {
                pendingComma = false
                compact.append(char)
                continue
            }
            if char.properties.isWhitespace, pendingComma {
                continue
            }
            if pendingComma {
                compact.append(",")
                pendingComma = false
            }
            compact.append(char)
        }
        return String(compact)
    }

    static func object(from text: String) throws -> [String: Any] {
        let cleaned = clean(text)
        guard let data = cleaned.data(using: .utf8) else {
            throw RRVideoError.parse("响应不是 UTF-8 文本")
        }
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: data)
        } catch {
            // ★把「其实是网页」的情况从笼统的解析错误里拎出来：实测同一个多仓里
            //   有 5 个仓返回的是下载页 / 导航页，用户看到「数据解析失败」无从下手。
            if isHTMLPage(cleaned) {
                throw RRVideoError.htmlPage("")
            }
            throw RRVideoError.parse("响应不是合法 JSON")
        }
        guard let object = value as? [String: Any] else {
            throw RRVideoError.parse("JSON 根节点不是对象")
        }
        return object
    }

    /// 判断一段文本是不是 HTML 页面（下载页 / 导航页 / 被拦截页）。
    /// 只认真正的文档开头，避免把正文里出现 `<` 的 JSON 误判。
    static func isHTMLPage(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<!doctype") || head.hasPrefix("<html")
            || head.hasPrefix("<head") || head.hasPrefix("<body")
    }

    /// 根节点是数组时用这个（多仓的顶层数组形态）。
    static func array(from text: String) throws -> [[String: Any]] {
        let cleaned = clean(text)
        guard let data = cleaned.data(using: .utf8) else {
            throw RRVideoError.parse("响应不是 UTF-8 文本")
        }
        let value = try JSONSerialization.jsonObject(with: data)
        guard let array = value as? [[String: Any]] else {
            throw RRVideoError.parse("JSON 根节点不是对象数组")
        }
        return array
    }
}

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String, _ fallback: String = "") -> String {
        guard let value = self[key] else { return fallback }
        if value is NSNull { return fallback }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return "\(value)"
    }

    func int(_ key: String, _ fallback: Int = 0) -> Int {
        guard let value = self[key], !(value is NSNull) else { return fallback }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) ?? fallback }
        return fallback
    }

    func double(_ key: String, _ fallback: Double = 0) -> Double {
        guard let value = self[key], !(value is NSNull) else { return fallback }
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespaces)) ?? fallback }
        return fallback
    }

    func boolInt(_ key: String, _ fallback: Bool = true) -> Bool {
        guard let value = self[key], !(value is NSNull) else { return fallback }
        if let number = value as? NSNumber { return number.intValue == 1 }
        if let text = value as? String { return Int(text) == 1 }
        return fallback
    }

    func array(_ key: String) -> [[String: Any]] {
        guard let values = self[key] as? [[String: Any]] else { return [] }
        return values
    }

    func stringArray(_ key: String) -> [String] {
        guard let value = self[key], !(value is NSNull) else { return [] }
        if let values = value as? [Any] {
            return values.compactMap {
                if $0 is NSNull { return nil }
                if let text = $0 as? String { return text }
                if let number = $0 as? NSNumber { return number.stringValue }
                return "\($0)"
            }
        }
        if let text = value as? String, !text.isEmpty { return [text] }
        return []
    }
}

enum HTMLText {
    static func plain(_ source: String) -> String {
        guard !source.isEmpty else { return "" }
        var output = ""
        var index = source.startIndex
        while index < source.endIndex {
            let char = source[index]
            if char == "<" {
                guard let close = source[index...].firstIndex(of: ">") else { break }
                let tag = source[source.index(after: index)..<close].lowercased()
                if tag.hasPrefix("br") || tag.hasPrefix("p") || tag.hasPrefix("div")
                    || tag.hasPrefix("/p") || tag.hasPrefix("/div") {
                    output.append("\n")
                }
                index = source.index(after: close)
                continue
            }
            if char == "&" {
                let remainder = source[index...]
                if let semi = remainder.firstIndex(of: ";"),
                   source.distance(from: index, to: semi) <= 10 {
                    let entity = String(source[source.index(after: index)..<semi])
                    let decoded: String?
                    switch entity.lowercased() {
                    case "nbsp", "#160", "#xa0": decoded = " "
                    case "amp": decoded = "&"
                    case "lt": decoded = "<"
                    case "gt": decoded = ">"
                    case "quot": decoded = "\""
                    case "apos", "#39", "#x27": decoded = "'"
                    case "hellip": decoded = "…"
                    case "mdash": decoded = "—"
                    case "ndash": decoded = "–"
                    case "ldquo": decoded = "“"
                    case "rdquo": decoded = "”"
                    default:
                        if entity.hasPrefix("#"), let code = UInt32(entity.dropFirst(), radix: 16) ?? UInt32(entity.dropFirst()) {
                            decoded = UnicodeScalar(code).map(String.init)
                        } else {
                            decoded = nil
                        }
                    }
                    if let decoded {
                        output.append(decoded)
                        index = source.index(after: semi)
                        continue
                    }
                }
            }
            output.append(char)
            index = source.index(after: index)
        }
        return output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "  ", with: " ") }
            .joined(separator: "\n")
    }
}

enum MovieMeta {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func timeMs(_ source: String) -> Double {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 10 else { return 0 }
        let dateText = String(text.prefix(10))
        let parts = dateText.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year >= 1970, (1...12).contains(month), (1...31).contains(day) else { return 0 }
        var hour = 0, minute = 0, second = 0
        if text.count >= 19 {
            let timeStart = text.index(text.startIndex, offsetBy: 11)
            let timeEnd = text.index(text.startIndex, offsetBy: 19)
            let timeParts = text[timeStart..<timeEnd].split(separator: ":")
            if timeParts.count == 3 {
                hour = Int(timeParts[0]) ?? 0
                minute = Int(timeParts[1]) ?? 0
                second = Int(timeParts[2]) ?? 0
            }
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let date = utcCalendar.date(from: components) else { return 0 }
        return date.timeIntervalSince1970 * 1000
    }

    static func relativeUpdate(_ ms: Double) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: ms / 1000)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "00:00" }
    let total = Int(seconds.rounded(.down))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, secs)
    }
    return String(format: "%02d:%02d", minutes, secs)
}

func stableConfigKey(_ host: String) -> String {
    var value = host.trimmingCharacters(in: .whitespacesAndNewlines)
    if let range = value.range(of: #"^https?://"#, options: .regularExpression) {
        value.removeSubrange(range)
    }
    while value.hasSuffix("/") { value.removeLast() }
    let safe = value.replacingOccurrences(of: #"[^A-Za-z0-9.]+"#, with: "_", options: .regularExpression)
    return "emby_\(safe)"
}

func embyDeviceID(host: String, account: String, override: String = "") -> String {
    let fixed = override.trimmingCharacters(in: .whitespacesAndNewlines)
    if !fixed.isEmpty { return fixed }
    let seed = "\(stableConfigKey(host))|\(account.trimmingCharacters(in: .whitespacesAndNewlines))"
    var h1: UInt32 = 5381
    var h2: UInt32 = 52711
    for unit in seed.utf16 {
        let c = UInt32(unit)
        h1 = (h1 &* 33) ^ c
        h2 = (h2 &* 31) &+ c
    }
    let values: [UInt32] = [h1, h2, h1 ^ h2, h1 &+ h2 &* 7]
    let hex = values.map { String(format: "%08x", $0) }.joined()
    func part(_ from: Int, _ to: Int) -> String {
        let start = hex.index(hex.startIndex, offsetBy: from)
        let end = hex.index(hex.startIndex, offsetBy: to)
        return String(hex[start..<end])
    }
    return "\(part(0, 8))-\(part(8, 12))-\(part(12, 16))-\(part(16, 20))-\(part(20, 32))"
}

// MARK: - 网速文案（2026-11-29）

/// 把「字节/秒」格式化成播放器网速文案（B/s → KB/s → MB/s）。
/// AVPlayer 走 `AccessLog.observedBitrate`（bit/s，先 ÷8）；VLC 走
/// `VLCMedia.statistics.inputBitrate`（字节/秒，直接用）。
enum SpeedText {
    static func format(bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "" }
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
        }
        if bytesPerSecond >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSecond / 1024)
        }
        return String(format: "%.0f B/s", bytesPerSecond)
    }
}
