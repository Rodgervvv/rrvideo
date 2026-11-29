import Foundation

/// 一个仓库在目录里的快照。**是可重建的机器数据，永远不进用户快照**。
struct CatalogRepo: Codable, Sendable {
    var repoID: String
    var name: String
    var url: String
    /// 抓取后的最终地址（302 之后的），相对路径要按它解析。
    var finalURL: String
    var fetchedAt: Date
    var sites: [Site]
    var parseRules: [ParseRule]
    var totals: SourceTotals
    /// 抓取失败时的原因（成功为 nil）。
    var errorText: String?

    var isStale: Bool {
        Date().timeIntervalSince(fetchedAt) > SourceCatalog.staleInterval
    }
}

/// 源目录侧车：存放「每个仓库抓下来是什么样」。
///
/// 与快照的分工（写入主权）：
///   - **快照** = 用户事实（改名 / 改接口 / 关搜索 / 删除 / 屏蔽 / 当前源 / 收藏历史续播 / 设置）
///   - **目录** = 抓取副本（可重建、可丢弃、带三态计数）
/// 两者合并时**快照覆盖目录**，这样刷新不会把用户的编辑冲掉。
final class SourceCatalog: @unchecked Sendable {
    static let shared = SourceCatalog()
    /// 目录过期时间：超过这个时间就当作「没抓过」，用于复检判定。
    static let staleInterval: TimeInterval = 24 * 3600

    struct Snapshot: Codable, Sendable {
        var version: Int = 1
        var repos: [String: CatalogRepo] = [:]
        var updatedAt: Date = Date()
    }

    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.rodger.rrvideo.catalog", qos: .utility)
    private let lock = NSLock()
    private var cache: Snapshot

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("RRVideo", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("source-catalog.v1.json")
        cache = Self.read(fileURL)
    }

    // MARK: - 读

    func repo(_ repoID: String) -> CatalogRepo? {
        lock.lock(); defer { lock.unlock() }
        return cache.repos[repoID]
    }

    func allRepos() -> [CatalogRepo] {
        lock.lock(); defer { lock.unlock() }
        return Array(cache.repos.values)
    }

    // MARK: - 写

    func store(_ repo: CatalogRepo) {
        lock.lock()
        cache.repos[repo.repoID] = repo
        cache.updatedAt = Date()
        let snapshot = cache
        lock.unlock()
        ioQueue.async { [fileURL] in Self.write(snapshot, to: fileURL) }
    }

    func remove(repoID: String) {
        lock.lock()
        cache.repos.removeValue(forKey: repoID)
        cache.updatedAt = Date()
        let snapshot = cache
        lock.unlock()
        ioQueue.async { [fileURL] in Self.write(snapshot, to: fileURL) }
    }

    /// 清空（设置页「清空源缓存」用）。
    func clear() {
        lock.lock()
        cache = Snapshot()
        lock.unlock()
        ioQueue.async { [fileURL] in Self.write(Snapshot(), to: fileURL) }
    }

    // MARK: - 磁盘

    private static func read(_ url: URL) -> Snapshot {
        guard let data = try? Data(contentsOf: url) else { return Snapshot() }
        // 逐仓 Failable：一个仓的数据坏了只丢这个仓，不影响其它仓。
        struct Loose: Decodable {
            var version: Int?
            var updatedAt: Date?
            var repos: [String: Failable<CatalogRepo>]?
        }
        guard let loose = try? JSONDecoder().decode(Loose.self, from: data) else { return Snapshot() }
        var snapshot = Snapshot()
        snapshot.version = loose.version ?? 1
        snapshot.updatedAt = loose.updatedAt ?? Date()
        snapshot.repos = (loose.repos ?? [:]).compactMapValues { $0.value }
        return snapshot
    }

    private static func write(_ snapshot: Snapshot, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // ★副本必须剥掉凭据：token / pass / account / deviceId / userId 不能落盘到目录文件里。
        var sanitized = snapshot
        for (key, var repo) in sanitized.repos {
            repo.sites = repo.sites.map(Self.redacted)
            sanitized.repos[key] = repo
        }
        guard let data = try? encoder.encode(sanitized) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func redacted(_ site: Site) -> Site {
        var copy = site
        copy.token = ""
        copy.userId = ""
        copy.deviceId = ""
        copy.account = ""
        copy.pass = ""
        return copy
    }
}
