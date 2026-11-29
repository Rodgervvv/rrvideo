import Foundation

/// 源名里带的测速信息。上游 tvyuan 的三种形态：
///   - `[196ms] 电视`                          （多仓名，只有延迟）
///   - `[493KB/s|3512ms|中] 360`                （简洁版站点名，吞吐 + 延迟 + 稳定度）
///   - `[73ms|vv] 影视 • 索尼[直连]`            （全量版站点名，延迟 + 来源标签）
struct SpeedTag: Hashable, Sendable {
    var latencyMs: Int?
    var speedKBps: Double?
    /// 「稳 / 中 / 慢」这类稳定度标记。
    var stability: String?
    /// `[73ms|vv]` 里逗号后的来源标签。
    var origin: String?

    var isEmpty: Bool {
        latencyMs == nil && speedKBps == nil && stability == nil && origin == nil
    }
}

/// 源名在 UI 上的**唯一**展示口径。
///
/// ★为什么统一：当前 App 在 8 处显示源名（首页胶囊、搜索按源头与聚合标签、换源面板、
///   源管理、仓库行、选源面板、首页聚合角标、诊断「当前片源」），各处自己截断/去噪，
///   于是同一份配置在不同页面显示不同名字，用户根本认不出这是同一个源。
struct SourceLabel: Hashable, Sendable {
    /// 原始名（含测速前缀），保留给需要完整信息的地方（如诊断）。
    var rawName: String
    /// 去掉测速前缀与装饰符之后的干净名。
    var displayName: String
    /// 紧凑控件里用的短名（≤10 个字形，按扩展字形簇计数）。
    var shortLabel: String
    var speed: SpeedTag
    /// 同名时用来消歧的 host。
    var host: String?
    /// 来自哪个仓（多仓时）。
    var repoName: String?

    /// 「有速度信息」的副标题，例如 `493KB/s · 3.5s`。
    var speedSummary: String? {
        var parts: [String] = []
        if let kbps = speed.speedKBps, kbps > 0 {
            parts.append(kbps >= 1000
                ? String(format: "%.1fMB/s", kbps / 1000)
                : String(format: "%.0fKB/s", kbps))
        }
        if let latency = speed.latencyMs, latency > 0 {
            parts.append(latency >= 1000
                ? String(format: "%.1fs", Double(latency) / 1000)
                : "\(latency)ms")
        }
        if let stability = speed.stability, !stability.isEmpty { parts.append(stability) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

enum SourcePresentation {
    /// 短名上限（字形数）。手机上一行放得下的长度。
    static let shortLimit = 10

    static func label(for site: Site) -> SourceLabel {
        var name = site.name
        let speed = parseSpeedTag(&name)
        let cleaned = clean(name)
        let display = cleaned.isEmpty ? site.key : cleaned
        return SourceLabel(rawName: site.name,
                           displayName: display,
                           shortLabel: shorten(display),
                           speed: speed,
                           host: host(of: site.api),
                           repoName: site.extras?.repoName)
    }

    /// 从名字里摘出测速标签，并**就地**把名字里的前缀去掉。
    ///
    /// 支持的三种形态都要求方括号出现在**名字开头**（真实源里前缀只可能在前头，
    /// 中文名里的 `[` 不会构成这种形态）。
    static func parseSpeedTag(_ name: inout String) -> SpeedTag {
        var tag = SpeedTag()
        guard let open = name.firstIndex(of: "["),
              name[name.startIndex..<open].trimmingCharacters(in: .whitespaces).isEmpty,
              let close = name[open...].firstIndex(of: "]") else {
            return tag
        }
        let body = String(name[name.index(after: open)..<close])
        let parts = body.components(separatedBy: "|")
        var matched = false
        for part in parts {
            let value = part.trimmingCharacters(in: .whitespaces)
            if value.lowercased().hasSuffix("kb/s") {
                if let number = Double(value.dropLast(4).trimmingCharacters(in: .whitespaces)) {
                    tag.speedKBps = number
                    matched = true
                }
            } else if value.lowercased().hasSuffix("ms") {
                if let number = Int(value.dropLast(2).trimmingCharacters(in: .whitespaces)) {
                    tag.latencyMs = number
                    matched = true
                }
            } else if ["稳", "中", "慢"].contains(value) {
                tag.stability = value
                matched = true
            } else if !value.isEmpty, parts.count > 1 {
                tag.origin = value
                matched = true
            }
        }
        guard matched else { return tag }
        name = String(name[name.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        return tag
    }

    /// 去掉装饰符与前缀噪声（与 `Site.displayName` 同一套规则，但这里要保证与测速前缀兼容）。
    static func clean(_ value: String) -> String {
        var text = value
            .replacingOccurrences(of: "❤️", with: "")
            .replacingOccurrences(of: "❤", with: "")
            .replacingOccurrences(of: "\u{FE0F}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
        // 常见的前缀噪声：`影视 | `、`🔥┃`、`📺︎┃` 这类。只删「一两个符号 + 分隔符」，
        // 不删有意义的字（例如「🥇官源┃360」要保留「官源」）。
        while let first = text.first, isDecorative(first) {
            text.removeFirst()
        }
        while let first = text.first, "┃|｜-—_ ".contains(first) {
            text.removeFirst()
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    private static func isDecorative(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        // 表情符号与装饰性符号区段。不含中文、ASCII 与全角标点。
        switch scalar.value {
        case 0x1F000...0x1FAFF: return true   // emoji
        case 0x2600...0x27BF: return true     // misc symbols / dingbats
        case 0x2B00...0x2BFF: return true
        case 0xFE00...0xFE0F: return true     // variation selectors
        default: return false
        }
    }

    /// 短名：按**扩展字形簇**计数，不能按 UTF-16（表情符号会被劈成两半）。
    static func shorten(_ name: String, limit: Int = shortLimit) -> String {
        var result = ""
        var count = 0
        for character in name {
            if count >= limit {
                return result + "…"
            }
            result.append(character)
            count += 1
        }
        return result
    }

    static func host(of api: String) -> String? {
        URLComponents(string: api)?.host
    }

    /// 同名消歧：`name` 撞了就给短 host 后缀（`豆瓣 · lziapi.com`）。
    /// 只在**确实撞名**时调用，不要每处都加，否则一行放不下。
    static func disambiguate(_ label: SourceLabel) -> String {
        guard let host = label.host, !host.isEmpty else { return label.displayName }
        let trimmedHost = host.replacingOccurrences(of: "www.", with: "")
        return "\(label.displayName) · \(trimmedHost)"
    }

    /// 一组源里是否存在同名（用于决定要不要消歧）。
    static func hasCollisions(_ labels: [SourceLabel]) -> Bool {
        var seen = Set<String>()
        for label in labels {
            if !seen.insert(label.displayName).inserted { return true }
        }
        return false
    }
}

extension Site {
    /// UI 展示用的唯一入口。**不要在视图里再写 prefix(10) 或手拼去噪。**
    var label: SourceLabel { SourcePresentation.label(for: self) }

    /// 干净名字（去掉测速前缀与装饰符）。用于列表、搜索按源标题、换源面板。
    var presentableName: String { label.displayName }
}
