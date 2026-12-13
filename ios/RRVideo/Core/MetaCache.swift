import Foundation

/// 轻量级 key-value 缓存（UserDefaults 落盘）。
///
/// 只用来存「可重建的元数据缓存」：封面命中、多平台评分、标题身份学习。
/// **不要**拿它存用户配置 —— 配置走 `AppStore` 快照，换存储会让老用户数据全丢。
enum MetaCache {
    private static let defaults = UserDefaults.standard
    /// UserDefaults.dictionaryRepresentation() 会复制全部键，不能每次 trim 都做。
    /// 这里维护一份 meta.* 键索引，首次使用构建一次，之后增删都同步维护。
    private static let indexLock = NSLock()
    private static var knownKeys: Set<String>?
    private static let metaPrefix = "meta."

    private static func fullKey(_ key: String) -> String { metaPrefix + key }

    private static func allKnownKeys() -> Set<String> {
        indexLock.lock()
        defer { indexLock.unlock() }
        if let knownKeys { return knownKeys }
        let keys = Set(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(metaPrefix) })
        knownKeys = keys
        return keys
    }

    private static func remember(_ fullKey: String) {
        indexLock.lock()
        if knownKeys != nil { knownKeys?.insert(fullKey) }
        indexLock.unlock()
    }

    private static func forget(_ fullKey: String) {
        indexLock.lock()
        knownKeys?.remove(fullKey)
        indexLock.unlock()
    }

    private static func keys(withPrefix prefix: String) -> Set<String> {
        let keys = allKnownKeys()
        return keys.filter { $0.hasPrefix(prefix) }
    }

    static func string(_ key: String) -> String {
        defaults.string(forKey: fullKey(key)) ?? ""
    }

    static func store(_ key: String, _ value: String) {
        let full = fullKey(key)
        defaults.set(value, forKey: full)
        remember(full)
    }

    static func value<T: Decodable>(_ key: String, as type: T.Type) -> T? {
        let raw = string(key)
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func store<T: Encodable>(_ key: String, _ value: T) {
        guard let data = try? JSONEncoder().encode(value),
              let raw = String(data: data, encoding: .utf8) else { return }
        store(key, raw)
    }

    static func remove(_ key: String) {
        let full = fullKey(key)
        defaults.removeObject(forKey: full)
        forget(full)
    }

    /// 按前缀裁剪：只保留最近写入的 `keep` 条（写入时间存在 value 里的 `_t` 字段）。
    static func trim(prefix: String, keep: Int) {
        let all = keys(withPrefix: metaPrefix + prefix)
        guard all.count > keep else { return }
        var entries: [(String, TimeInterval)] = []
        for key in all {
            var stamp: TimeInterval = 0
            if let raw = defaults.string(forKey: key), let data = raw.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let t = object["_t"] as? Double {
                stamp = t
            }
            entries.append((key, stamp))
        }
        entries.sort { $0.1 < $1.1 }
        for entry in entries.prefix(entries.count - keep) {
            defaults.removeObject(forKey: entry.0)
            forget(entry.0)
        }
    }
}
