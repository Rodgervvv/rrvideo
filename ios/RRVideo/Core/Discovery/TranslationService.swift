import Foundation

#if canImport(Translation)
import Translation

/// 端侧机器翻译：标题 / 简介 / 标签。人名不翻。
///
/// 框架版本：`Translation` iOS 18+；iOS 26+ 可后台批量。
/// ★会话必须由 UI 宿主（`.translationTask`）创建，Core 层不能在后台自建会话；
///   所以这里只做「判断 + 缓存 + 模型」，真正的翻译由 `CatalogTranslationHost` 触发。
actor TranslationService {
    static let shared = TranslationService()

    private struct Entry: Codable {
        var text: String
        var storedAt: Double
    }

    private let prefix = "catalogtr_v1|"

    /// 需要翻译的文本（无中文）。
    func needsTranslation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !TextCJK.contains(trimmed)
    }

    func cached(_ text: String, kind: String) -> String? {
        guard let entry = MetaCache.value("\(prefix)\(kind)|\(key(text))", as: Entry.self) else {
            return nil
        }
        let ttl: TimeInterval = kind == "title" ? 90 * 24 * 3600 : 30 * 24 * 3600
        guard Date().timeIntervalSince1970 - entry.storedAt < ttl else { return nil }
        return entry.text
    }

    func store(_ text: String, translation: String, kind: String) {
        guard !translation.isEmpty else { return }
        MetaCache.store("\(prefix)\(kind)|\(key(text))",
                        Entry(text: translation, storedAt: Date().timeIntervalSince1970))
    }

    func clear() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("meta." + prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// 已缓存译文的条数（设置页展示与清理入口用）。
    func cachedCount() -> Int {
        UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("meta." + prefix) }.count
    }

    private func key(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

/// CJK 判断：中文（含扩展 A、兼容区与常用标点）。
enum TextCJK {
    static func contains(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF,
                 0x3000...0x303F, 0xFF00...0xFFEF:
                return true
            default:
                return false
            }
        }
    }
}
#else
/// 无 Translation 框架（iOS 17 目标或未链接）时的空实现。
actor TranslationService {
    static let shared = TranslationService()

    func needsTranslation(_ text: String) -> Bool { false }
    func cached(_ text: String, kind: String) -> String? { nil }
    func store(_ text: String, translation: String, kind: String) {}
    func clear() {}
    func cachedCount() -> Int { 0 }

    private struct Entry: Codable { var text: String; var storedAt: Double }
}

enum TextCJK {
    static func contains(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF,
                 0x3000...0x303F, 0xFF00...0xFFEF:
                return true
            default:
                return false
            }
        }
    }
}
#endif
