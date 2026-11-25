import Foundation

actor TextCache {
    private struct Entry {
        var text: String
        var storedAt: Date
        var accessedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let capacity: Int

    init(capacity: Int = 220) {
        self.capacity = capacity
    }

    func get(_ key: String, ttl: TimeInterval) -> String? {
        guard var entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.storedAt) < ttl else {
            entries.removeValue(forKey: key)
            return nil
        }
        entry.accessedAt = Date()
        entries[key] = entry
        return entry.text
    }

    func put(_ key: String, text: String) {
        guard !text.isEmpty, text.utf8.count <= 300_000 else { return }
        entries[key] = Entry(text: text, storedAt: Date(), accessedAt: Date())
        trim()
    }

    private func trim() {
        guard entries.count > capacity else { return }
        let ordered = entries.sorted { $0.value.accessedAt < $1.value.accessedAt }
        for (key, _) in ordered.prefix(entries.count - capacity) {
            entries.removeValue(forKey: key)
        }
    }
}

actor DataCache {
    private struct Entry {
        var data: Data
        var storedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let capacity: Int

    init(capacity: Int = 150) {
        self.capacity = capacity
    }

    func get(_ key: String, ttl: TimeInterval) -> Data? {
        guard let entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.storedAt) < ttl else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.data
    }

    func put(_ key: String, data: Data) {
        entries[key] = Entry(data: data, storedAt: Date())
        if entries.count > capacity {
            let ordered = entries.sorted { $0.value.storedAt < $1.value.storedAt }
            for (key, _) in ordered.prefix(entries.count - capacity) {
                entries.removeValue(forKey: key)
            }
        }
    }
}

enum CacheTTL {
    static let list: TimeInterval = 10 * 60
    static let detail: TimeInterval = 5 * 60
    static let embyList: TimeInterval = 10 * 60
    static let embyDetail: TimeInterval = 30 * 60
    static let embySearch: TimeInterval = 5 * 60
    static let embyViews: TimeInterval = 24 * 3600
}
