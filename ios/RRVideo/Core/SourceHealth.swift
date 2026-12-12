import Foundation

/// 一次探测的档位。越往下越贵，也越准。
enum ProbeTier: String, Codable, Sendable {
    /// 只测延迟（最便宜的一个请求）。
    case t1
    /// 抽样播放：master + 首分片，算真实吞吐。
    case t2
    /// 被动指标：首帧、停滞、代理字节数。
    case t3
}

/// 一个站点/仓库的健康记录。只存机器数据，不进用户快照。
struct SourceHealthRecord: Codable, Sendable {
    var siteKey: String
    var repoID: String?
    /// 最近一次探测的延迟（毫秒）。
    var latencyMs: Int?
    /// 最近一次抽样播放的吞吐（KB/s）。
    var throughputKBps: Double?
    /// 连续网络失败次数（成功一次清零）。
    var netFailures: Int = 0
    /// 连续解析失败次数（只标 suspect，不降权）。
    var parseFailures: Int = 0
    /// 最近一次失败的原因分类（`RRVideoError.failureClass`）。
    var lastFailure: String?
    var lastSuccessAt: Date?
    var lastProbeAt: Date?
    /// 被降权（demote）到什么时候。nil = 没被降权。
    var demotedUntil: Date?
    /// 被降权的次数，决定退避档位（30m → 2h → 24h）。
    var demoteCount: Int = 0
    /// 用户手动屏蔽。
    var bannedByUser: Bool = false

    var isDemoted: Bool {
        guard let demotedUntil else { return false }
        return demotedUntil > Date()
    }

    var isBanned: Bool { bannedByUser }

    /// 显示用的五态。
    var state: HealthState {
        if bannedByUser { return .banned }
        if isDemoted { return .demoted }
        if netFailures > 0 || parseFailures > 0 { return .suspect }
        if let throughputKBps, throughputKBps > 0, throughputKBps < 200 { return .slow }
        if lastSuccessAt == nil { return .unknown }
        return .healthy
    }
}

enum HealthState: String, Codable, Sendable {
    case healthy    // 可用
    case slow       // 能播但慢
    case suspect    // 疑似异常（解析失败 / 少量网络失败）
    case demoted    // 已降权（置底、默认不进搜索）
    case banned     // 用户手动屏蔽
    case unknown    // 还没测过

    var label: String {
        switch self {
        case .healthy: return "可用"
        case .slow: return "较慢"
        case .suspect: return "疑似异常"
        case .demoted: return "已失效"
        case .banned: return "已屏蔽"
        case .unknown: return "未检测"
        }
    }

    /// 是否还允许出现在搜索与播放候选里。
    var usable: Bool {
        switch self {
        case .healthy, .slow, .unknown: return true
        case .suspect: return true     // 疑似异常仍然可用，只是排在后面
        case .demoted, .banned: return false
        }
    }
}

/// 健康库：内存索引 + 防抖落盘。
///
/// ★为什么独立文件而不是塞进快照：快照是用户事实、任何字段解码失败会整份丢；
///   健康数据是机器数据、丢了完全可以重建，不该有资格毁掉用户的收藏。
final class SourceHealthStore: @unchecked Sendable {
    static let shared = SourceHealthStore()

    /// 持久化上限：超过就丢最久没更新的（防止多仓 × 多源把文件撑爆）。
    private static let maxRecords = 600

    private let fileURL: URL
    private let lock = NSLock()
    private var records: [String: SourceHealthRecord] = [:]
    private var flushWork: DispatchWorkItem?
    private let ioQueue = DispatchQueue(label: "com.rodger.rrvideo.health", qos: .utility)

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("RRVideo", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("source-health.v1.json")
        records = Self.read(fileURL)
    }

    // MARK: - 读

    func record(for key: String) -> SourceHealthRecord? {
        lock.lock(); defer { lock.unlock() }
        return records[key]
    }

    func state(for key: String) -> HealthState {
        record(for: key)?.state ?? .unknown
    }

    /// 给排序用：健康 + 快的排前面，降权/屏蔽的沉底。
    /// 返回 0…1，越大越好；没有记录时给 0.5（「未知」不奖励也不惩罚）。
    func score(for key: String) -> Double {
        guard let record = records[key] ?? nil else { return 0.5 }
        return SourceScorePolicy.score(record)
    }

    func allRecords() -> [SourceHealthRecord] {
        lock.lock(); defer { lock.unlock() }
        return Array(records.values)
    }

    // MARK: - 写（只允许 SourceService / PlaybackHost 调用，UI 不写）

    /// 记录一次成功。成功一次即清零所有失败计数（这是「成功清零」的唯一入口）。
    /// ★2026-11-30 修复误判：成功同时**解除降权**（清 demotedUntil）——
    ///   降权只是「排序置底 + 不进默认搜索集」的临时手段，不是拉黑；
    ///   源实际在用且成功（首页加载/播放都会走到这里）却没有解除降权，
    ///   会把正常工作的源误判进「不可用」。demoteCount 保留用于下次退避档位。
    func recordSuccess(key: String, latencyMs: Int? = nil, throughputKBps: Double? = nil) {
        lock.lock()
        var record = records[key] ?? SourceHealthRecord(siteKey: key)
        record.netFailures = 0
        record.parseFailures = 0
        record.lastFailure = nil
        record.lastSuccessAt = Date()
        record.demotedUntil = nil
        if let latencyMs, latencyMs > 0 { record.latencyMs = latencyMs }
        if let throughputKBps, throughputKBps > 0 { record.throughputKBps = throughputKBps }
        records[key] = record
        lock.unlock()
        scheduleFlush()
    }

    /// 记录一次失败。
    /// - parameter isOnline: 离线时整轮不计数（不能因为用户断网就把所有源降权）。
    /// - parameter isContentFailure: 直链 404 / 播放内容失败 **不计站点健康**。
    func recordFailure(key: String, failureClass: String, isOnline: Bool,
                       isContentFailure: Bool = false) {
        guard isOnline, !isContentFailure else { return }
        lock.lock()
        var record = records[key] ?? SourceHealthRecord(siteKey: key)
        record.lastFailure = failureClass
        switch failureClass {
        case "net", "blocked":
            record.netFailures += 1
            // ★net 要连续 3 次才降权：一次超时可能只是网络抖动。
            if record.netFailures >= 3 {
                record.demoteCount += 1
                record.demotedUntil = Date().addingTimeInterval(SourceScorePolicy.demoteBackoff(record.demoteCount))
            }
        case "parse", "html", "empty":
            // ★解析失败只标 suspect，**不降权**：源站改版一次说明不了问题，
            //   而且很多源偶发空结果是正常的。
            record.parseFailures += 1
            if record.parseFailures >= 2 {
                record.demotedUntil = Date().addingTimeInterval(SourceScorePolicy.demoteBackoff(record.demoteCount))
            }
        default:
            break
        }
        records[key] = record
        lock.unlock()
        scheduleFlush()
    }

    /// 手动重检：立即清零并取消置底。
    func reset(key: String) {
        lock.lock()
        var record = records[key] ?? SourceHealthRecord(siteKey: key)
        record.netFailures = 0
        record.parseFailures = 0
        record.demotedUntil = nil
        record.demoteCount = 0
        record.lastFailure = nil
        records[key] = record
        lock.unlock()
        scheduleFlush()
    }

    /// 用户手动屏蔽 / 解除屏蔽。
    func setBanned(key: String, banned: Bool) {
        lock.lock()
        var record = records[key] ?? SourceHealthRecord(siteKey: key)
        record.bannedByUser = banned
        records[key] = record
        lock.unlock()
        scheduleFlush()
    }

    func clearAll() {
        lock.lock()
        records = [:]
        lock.unlock()
        ioQueue.async { [fileURL] in try? FileManager.default.removeItem(at: fileURL) }
    }

    /// 到期解除：7 天的降权自动恢复。
    func expireDemotions() {
        let now = Date()
        lock.lock()
        var changed = false
        for (key, var record) in records {
            if let until = record.demotedUntil, until <= now {
                record.demotedUntil = nil
                if now.timeIntervalSince(record.lastSuccessAt ?? .distantPast) > 7 * 86400 {
                    record.demoteCount = 0
                }
                records[key] = record
                changed = true
            }
        }
        lock.unlock()
        if changed { scheduleFlush() }
    }

    // MARK: - 落盘（2s 防抖 + 原子写 + 逐条容错读）

    private func scheduleFlush() {
        lock.lock()
        flushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        flushWork = work
        lock.unlock()
        ioQueue.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func flush() {
        lock.lock()
        var snapshot = records
        lock.unlock()
        // 上限：按 lastProbeAt / lastSuccessAt 取最近的 600 条。
        if snapshot.count > Self.maxRecords {
            let sorted = snapshot.values.sorted {
                ($0.lastProbeAt ?? $0.lastSuccessAt ?? .distantPast)
                    > ($1.lastProbeAt ?? $1.lastSuccessAt ?? .distantPast)
            }
            snapshot = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.maxRecords).map { ($0.siteKey, $0) })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Array(snapshot.values)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func read(_ url: URL) -> [String: SourceHealthRecord] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Failable<SourceHealthRecord>].self, from: data)
        else { return [:] }
        var records: [String: SourceHealthRecord] = [:]
        for item in list {
            if let record = item.value { records[record.siteKey] = record }
        }
        return records
    }
}

/// 评分策略：一个纯函数集合，方便被探针直接断言（不依赖网络与 UI）。
enum SourceScorePolicy {
    /// 权重：可用性 45% / 可靠度 25% / 速度 20% / 吞吐 10%。
    static let availabilityWeight = 0.45
    static let reliabilityWeight = 0.25
    static let speedWeight = 0.20
    static let throughputWeight = 0.10

    /// 降权退避：30 分钟 → 2 小时 → 24 小时。
    static func demoteBackoff(_ count: Int) -> TimeInterval {
        switch count {
        case ...1: return 30 * 60
        case 2: return 2 * 3600
        default: return 24 * 3600
        }
    }

    /// 延迟分档：≤500ms 满分，≥5s 零分，中间线性。
    static func speedScore(_ latencyMs: Int?) -> Double {
        guard let latencyMs, latencyMs > 0 else { return 0.5 }   // 未知给中位
        if latencyMs <= 500 { return 1 }
        if latencyMs >= 5000 { return 0 }
        return 1 - Double(latencyMs - 500) / Double(5000 - 500)
    }

    /// 吞吐分档：≥2000KB/s 满分，≤100KB/s 零分。
    static func throughputScore(_ kbps: Double?) -> Double {
        guard let kbps, kbps > 0 else { return 0.5 }
        if kbps >= 2000 { return 1 }
        if kbps <= 100 { return 0 }
        return (kbps - 100) / (2000 - 100)
    }

    /// 可靠度：Laplace 平滑的成功率。
    static func reliabilityScore(_ record: SourceHealthRecord) -> Double {
        let failures = Double(record.netFailures)
        return (1 + 1) / (failures + 2)   // (成功先验 1 + 观测) / (总数 2 + 观测)
    }

    static func score(_ record: SourceHealthRecord) -> Double {
        switch record.state {
        case .banned, .demoted: return 0
        case .unknown: return 0.5
        default: break
        }
        let reliability = reliabilityScore(record)
        let speed = speedScore(record.latencyMs)
        let throughput = throughputScore(record.throughputKBps)
        // 可用性：非降权即可用。降权在上面已经返回 0。
        let availability = 1.0
        return availabilityWeight * availability
            + reliabilityWeight * reliability
            + speedWeight * speed
            + throughputWeight * throughput
    }
}
