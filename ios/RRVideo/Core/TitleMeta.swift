import Foundation

enum TitleMeta {
    private final class RegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: NSRegularExpression] = [:]

        func regex(_ pattern: String) -> NSRegularExpression? {
            lock.lock()
            if let hit = values[pattern] {
                lock.unlock()
                return hit
            }
            lock.unlock()
            guard let compiled = try? NSRegularExpression(pattern: pattern) else { return nil }
            lock.lock()
            if values.count > 32 { values.removeAll(keepingCapacity: true) }
            values[pattern] = compiled
            lock.unlock()
            return compiled
        }
    }

    private static let regexCache = RegexCache()

    private static func replace(_ text: String, pattern: String) -> String {
        guard let re = regexCache.regex(pattern) else { return text }
        return re.stringByReplacingMatches(in: text,
                                           range: NSRange(text.startIndex..<text.endIndex, in: text),
                                           withTemplate: "")
    }

    /// 归一化片名：去空白/标点/括号补充信息/季集标记，用于跨源聚合与搜索分组。
    static func normalized(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
        text = text.replacingOccurrences(of: "【", with: "[").replacingOccurrences(of: "】", with: "]")

        // 去掉括号内的年份、清晰度、语言等补充信息
        let patterns = [
            #"[\(\[][^\)\]]*[\)\]]"#,
            #"第[一二三四五六七八九十百0-9]+季"#,
            #"第[一二三四五六七八九十百0-9]+部"#,
            #"全[0-9]+集"#,
            #"共[0-9]+集"#,
            #"(?:19|20)\d{2}"#
        ]
        for pattern in patterns {
            text = replace(text, pattern: pattern)
        }
        let lowered = text.lowercased()
        let kept = lowered.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// 年份提取，用于跨源选优。
    static func year(_ movie: Movie) -> Int {
        if let value = Int(movie.year.trimmingCharacters(in: .whitespaces)) { return value }
        if let re = regexCache.regex(#"(?:19|20)\d{2}"#),
           let match = re.firstMatch(in: movie.name,
                                     range: NSRange(movie.name.startIndex..<movie.name.endIndex,
                                                    in: movie.name)),
           let range = Range(match.range, in: movie.name) {
            return Int(movie.name[range]) ?? 0
        }
        if movie.pubMs > 0 {
            return Int(movie.pubMs / 1000 / 31_536_000) + 1970
        }
        return 0
    }

    static func durationText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func shortDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "" }
        let minutes = Int(seconds / 60)
        if minutes >= 60 { return "\(minutes / 60) 小时 \(minutes % 60) 分" }
        return "\(max(1, minutes)) 分钟"
    }

    static func relativeDate(_ ms: Double) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: ms / 1000)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// 从简介里提取年份/地区等兜底信息。
    static func cleanedSummary(_ raw: String) -> String {
        let plain = HTMLText.plain(raw)
        return plain.replacingOccurrences(of: "\n\n\n", with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
