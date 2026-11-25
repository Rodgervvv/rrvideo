import Foundation

/// 轻量级 key-value 缓存（UserDefaults 落盘）。
///
/// 只用来存「可重建的元数据缓存」：封面命中、多平台评分、标题身份学习。
/// **不要**拿它存用户配置 —— 配置走 `AppStore` 快照，换存储会让老用户数据全丢。
enum MetaCache {
    private static let defaults = UserDefaults.standard

    static func string(_ key: String) -> String {
        defaults.string(forKey: "meta." + key) ?? ""
    }

    static func store(_ key: String, _ value: String) {
        defaults.set(value, forKey: "meta." + key)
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
        defaults.removeObject(forKey: "meta." + key)
    }

    /// 按前缀裁剪：只保留最近写入的 `keep` 条（写入时间存在 value 里的 `_t` 字段）。
    static func trim(prefix: String, keep: Int) {
        let all = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("meta." + prefix) }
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
        }
    }
}
