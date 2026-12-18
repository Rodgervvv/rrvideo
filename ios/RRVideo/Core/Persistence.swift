import Foundation
import Security

enum KeychainStore {
    private static let service = "com.rodger.rrvideo.ios"

    @discardableResult
    static func save(_ value: String, key: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let deleted = SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return deleted == errSecSuccess || deleted == errSecItemNotFound }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func load(key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func delete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func tokenKey(_ siteKey: String) -> String { "site.\(siteKey).token" }
    static func passwordKey(_ siteKey: String) -> String { "site.\(siteKey).password" }
}

/// 快照的「宽松镜像」：每个集合都允许整段缺失或损坏。
///
/// ★为什么不直接用 `AppSnapshot` 解码：`AppFileStore.load()` 是**整份**解码，
///   `AppSnapshot` 里任何一个字段类型不匹配（老版本写入、手改、写坏）都会抛错，
///   旧实现用 `try?` 直接把用户的收藏/历史/续播全部清空。
///   这一层只用来抢救「能救的部分」：坏掉的 config 只丢那一条，坏掉的 resume 只丢那一条。
struct LooseSnapshot: Decodable {
    var configs: [ConfigEntry]?
    var activeConfigID: UUID?
    var activeSiteKey: String?
    var favorites: [SavedMovie]?
    var history: [HistoryItem]?
    /// ★逐值 Failable：一个 ResumeSpot 坏掉不能拖丢全部续播。
    var resumes: [String: Failable<ResumeSpotSafe>]?
    var settings: LooseSettings?
    var watchlist: [Failable<WatchlistItem>]?
    var playlistBookmarks: [Failable<PlaylistBookmark>]?
    /// 已看过：整段坏掉就丢整段（它只是过滤用的辅助数据，不能让快照整体降级）。
    var watchHistory: WatchHistoryStore?

    struct LooseSettings: Decodable {
        private enum CodingKeys: String, CodingKey {
            case autoNext, autoResume, preferredRate, seekForward, seekBackward
            case keepAwake, skipAd, adFilterProxy, showResumeToast, autoPlayOnDetail
            case hdPoster, searchConcurrency
            case preferredAudioLanguage, preferredSubtitleLanguage, traktClientId
            case verboseLog, doubleTapSeek, swipeBackHaptic
            case sourceProbeOnImport, sourceProbeOnForeground, probeFreshHours
            case searchSiteLimit, mergeRepoLimit
            case includeDemotedInSearch, autoSourceFallback, probeOnWiFiOnly
            case posterWallEnabled, tasteProfile, imdbChartsEnabled, aniListEnabled
            case hiddenResumeKeys
        }

        var settings = AppSettings()

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // 与 AppSettings.init(from:) 同一套写法：每一项都无法解析时回落到默认值。
            settings.autoNext = (try? c.decodeIfPresent(Bool.self, forKey: .autoNext)) ?? true
            settings.autoResume = (try? c.decodeIfPresent(Bool.self, forKey: .autoResume)) ?? true
            settings.preferredRate = (try? c.decodeIfPresent(Float.self, forKey: .preferredRate)) ?? 1.0
            settings.seekForward = (try? c.decodeIfPresent(Int.self, forKey: .seekForward)) ?? 10
            settings.seekBackward = (try? c.decodeIfPresent(Int.self, forKey: .seekBackward)) ?? 10
            settings.keepAwake = (try? c.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? true
            settings.skipAd = (try? c.decodeIfPresent(Bool.self, forKey: .skipAd)) ?? true
            settings.adFilterProxy = (try? c.decodeIfPresent(Bool.self, forKey: .adFilterProxy)) ?? true
            settings.showResumeToast = (try? c.decodeIfPresent(Bool.self, forKey: .showResumeToast)) ?? true
            settings.autoPlayOnDetail = (try? c.decodeIfPresent(Bool.self, forKey: .autoPlayOnDetail)) ?? false
            settings.hdPoster = (try? c.decodeIfPresent(Bool.self, forKey: .hdPoster)) ?? true
            settings.searchConcurrency = (try? c.decodeIfPresent(Int.self, forKey: .searchConcurrency)) ?? 8
            settings.preferredAudioLanguage = (try? c.decodeIfPresent(String.self, forKey: .preferredAudioLanguage)) ?? ""
            settings.preferredSubtitleLanguage = (try? c.decodeIfPresent(String.self, forKey: .preferredSubtitleLanguage)) ?? ""
            settings.traktClientId = (try? c.decodeIfPresent(String.self, forKey: .traktClientId)) ?? ""
            settings.verboseLog = (try? c.decodeIfPresent(Bool.self, forKey: .verboseLog)) ?? false
            settings.doubleTapSeek = (try? c.decodeIfPresent(Bool.self, forKey: .doubleTapSeek)) ?? true
            settings.swipeBackHaptic = (try? c.decodeIfPresent(Bool.self, forKey: .swipeBackHaptic)) ?? true
            settings.sourceProbeOnImport = (try? c.decodeIfPresent(Bool.self, forKey: .sourceProbeOnImport)) ?? true
            settings.sourceProbeOnForeground = (try? c.decodeIfPresent(Bool.self, forKey: .sourceProbeOnForeground)) ?? true
            settings.probeFreshHours = (try? c.decodeIfPresent(Int.self, forKey: .probeFreshHours)) ?? 12
            settings.searchSiteLimit = (try? c.decodeIfPresent(Int.self, forKey: .searchSiteLimit)) ?? 12
            settings.mergeRepoLimit = (try? c.decodeIfPresent(Int.self, forKey: .mergeRepoLimit)) ?? 3
            settings.includeDemotedInSearch = (try? c.decodeIfPresent(Bool.self, forKey: .includeDemotedInSearch)) ?? false
            settings.autoSourceFallback = (try? c.decodeIfPresent(Bool.self, forKey: .autoSourceFallback)) ?? true
            settings.probeOnWiFiOnly = (try? c.decodeIfPresent(Bool.self, forKey: .probeOnWiFiOnly)) ?? false
            settings.posterWallEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .posterWallEnabled)) ?? settings.posterWallEnabled
            settings.tasteProfile = (try? c.decodeIfPresent(TasteProfile.self, forKey: .tasteProfile)) ?? TasteProfile()
            settings.imdbChartsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .imdbChartsEnabled)) ?? true
            settings.aniListEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .aniListEnabled)) ?? true
            settings.hiddenResumeKeys = (try? c.decodeIfPresent([String].self, forKey: .hiddenResumeKeys)) ?? []
        }
    }
}

/// `LooseSnapshot` 里续播的「安全镜像」——用原始类型逐个读，避开 ResumeSpot 的合成解码。
struct ResumeSpotSafe: Decodable {
    var episodeIndex: Int?
    var positionMs: Double?
    var durationMs: Double?
    var updatedAt: Double?

    var spot: ResumeSpot {
        var spot = ResumeSpot()
        spot.episodeIndex = episodeIndex ?? 0
        spot.positionMs = positionMs ?? 0
        spot.durationMs = durationMs ?? 0
        if let updatedAt { spot.updatedAt = Date(timeIntervalSince1970: updatedAt) }
        return spot
    }
}

/// 一次加载的结果，用于诊断页展示「这次是否修复过、救回了多少」。
struct SnapshotLoadReport: Sendable {
    enum Tier: String, Sendable {
        case strict        // 原文件直接解码成功
        case backup        // 用了 snapshot.bak
        case loose         // 用宽松镜像救回了部分
        case empty         // 全都没救回来
    }

    var tier: Tier = .strict
    var configs = 0
    var favorites = 0
    var history = 0
    var resumes = 0
    /// 被丢弃的条数（诊断用）。
    var droppedConfigs = 0
    var droppedResumes = 0

    var repaired: Bool { tier != .strict }
}

final class AppFileStore {
    private let directory: URL
    private let fileURL: URL
    private let backupURL: URL
    private let quarantineURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// 宽松镜像用第二个 decoder：它必须宽容日期（老文件可能是 Double 也可能是 ISO8601）。
    private let looseDecoder = JSONDecoder()

    /// 上一次加载的诊断信息（启动时写一次，诊断页可读）。
    private(set) var lastLoadReport = SnapshotLoadReport()

    init(directory customDirectory: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = customDirectory ?? base.appendingPathComponent("RRVideo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directory = dir
        fileURL = dir.appendingPathComponent("snapshot.json")
        backupURL = dir.appendingPathComponent("snapshot.bak")
        quarantineURL = dir.appendingPathComponent("snapshot.corrupt")
        encoder.outputFormatting = [.sortedKeys]
    }

    // MARK: - 加载（四级阶梯）

    func load() -> AppSnapshot {
        // 1) 严格：原文件原样解码。
        if let data = try? Data(contentsOf: fileURL),
           let snapshot = try? decoder.decode(AppSnapshot.self, from: data) {
            lastLoadReport = Self.report(for: snapshot, tier: .strict)
            return snapshot
        }
        // 2) 备份：上一份成功的快照。
        if let data = try? Data(contentsOf: backupURL),
           let snapshot = try? decoder.decode(AppSnapshot.self, from: data) {
            lastLoadReport = Self.report(for: snapshot, tier: .backup)
            quarantineCurrentFile()
            return snapshot
        }
        // 3) 宽松镜像：逐条抢救。
        if let data = try? Data(contentsOf: fileURL),
           let loose = try? looseDecoder.decode(LooseSnapshot.self, from: data) {
            let snapshot = Self.salvage(loose)
            lastLoadReport = Self.report(for: snapshot, tier: .loose)
            quarantineCurrentFile()
            return snapshot
        }
        // 4) 全部失败：保留坏文件供排查，然后从空快照起步。
        if FileManager.default.fileExists(atPath: fileURL.path) {
            quarantineCurrentFile()
        }
        lastLoadReport = SnapshotLoadReport(tier: .empty)
        return AppSnapshot()
    }

    // MARK: - 保存（先轮转备份）

    func save(_ snapshot: AppSnapshot) throws {
        var snapshot = snapshot
        snapshot.schemaVersion = 2
        let data = try encoder.encode(snapshot)
        // 轮转：现有文件先变成 .bak，再写新文件。只保留 1 份备份，
        // 因为一轮失败后要回得去的「上一份好文件」就只有一份。
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
        }
        try data.write(to: fileURL, options: .atomic)
    }

    // MARK: - 内部

    private func quarantineCurrentFile() {
        // 坏文件挪到 snapshot.corrupt（覆盖上一份），避免它在下次启动继续干扰。
        try? FileManager.default.removeItem(at: quarantineURL)
        try? FileManager.default.moveItem(at: fileURL, to: quarantineURL)
    }

    private static func salvage(_ loose: LooseSnapshot) -> AppSnapshot {
        var snapshot = AppSnapshot()
        snapshot.schemaVersion = loose.configs == nil ? 1 : 2
        snapshot.configs = loose.configs ?? []
        snapshot.activeConfigID = loose.activeConfigID
        snapshot.activeSiteKey = loose.activeSiteKey
        snapshot.favorites = loose.favorites ?? []
        snapshot.history = loose.history ?? []
        snapshot.resumes = (loose.resumes ?? [:]).compactMapValues { $0.value?.spot }
        snapshot.settings = loose.settings?.settings ?? AppSettings()
        snapshot.watchlist = (loose.watchlist ?? []).compactMap { $0.value }
        snapshot.playlistBookmarks = (loose.playlistBookmarks ?? []).compactMap { $0.value }
        snapshot.watchHistory = loose.watchHistory
        return snapshot
    }

    private static func report(for snapshot: AppSnapshot, tier: SnapshotLoadReport.Tier) -> SnapshotLoadReport {
        var report = SnapshotLoadReport(tier: tier)
        report.configs = snapshot.configs.count
        report.favorites = snapshot.favorites.count
        report.history = snapshot.history.count
        report.resumes = snapshot.resumes.count
        return report
    }
}
