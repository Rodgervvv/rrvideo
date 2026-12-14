import Foundation

/// 目录层磁盘缓存：`Caches/Discovery/<sha>.json`，按写入时间 LRU 裁剪。
/// 只存可重建的元数据，不进快照 / 备份。
final class CatalogCache: @unchecked Sendable {
    static let shared = CatalogCache()

    private let directory: URL
    private let ioQueue = DispatchQueue(label: "com.rodger.rrvideo.catalogcache", qos: .utility)
    private let maxBytes = 50 * 1024 * 1024
    private let trimBatch = DiskTrimBatch()

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = base.appendingPathComponent("Discovery", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func read<T: Decodable>(_ key: String, as type: T.Type, ttl: TimeInterval) -> T? {
        let url = fileURL(key)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < ttl,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func write<T: Encodable>(_ key: String, _ value: T) {
        let url = fileURL(key)
        ioQueue.async { [url] in
            guard let data = try? JSONEncoder().encode(value) else { return }
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            let limit = self.maxBytes
            self.trimBatch.didWrite(data.count, limit: limit, on: self.ioQueue) {
                Self.trim(to: limit)
            }
        }
    }

    func clear() {
        ioQueue.async { [directory] in
            self.trimBatch.reset()
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private func fileURL(_ key: String) -> URL {
        let digest = SHA256ish(key)
        return directory.appendingPathComponent(digest + ".json")
    }

    /// 轻量稳定哈希：目录缓存不参与安全边界，用字符串摘要即可，避免引入 CommonCrypto。
    private func SHA256ish(_ key: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    private static func trim(to limit: Int) {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("Discovery", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: dir,
                                                      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var entries: [(URL, Int, Date)] = []
        for file in files {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            entries.append((file, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast))
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        for entry in entries.sorted(by: { $0.2 < $1.2 }) {
            try? fm.removeItem(at: entry.0)
            total -= entry.1
            if total <= limit { break }
        }
    }
}

/// 每个磁盘池一份，所有操作都在所属缓存的串行 ioQueue 上执行。
/// 空闲 2 秒合并扫描；连续写入达到预算的 1/8 就提前检查，避免一直推迟。
/// 覆盖写也计入触发量，真正是否裁剪仍以扫描得到的磁盘大小为准。
final class DiskTrimBatch {
    private var pendingBytes = 0
    private var timer: DispatchSourceTimer?

    func didWrite(_ bytes: Int, limit: Int, on queue: DispatchQueue, trim: @escaping @Sendable () -> Void) {
        pendingBytes += bytes
        if pendingBytes >= limit / 8 {
            reset()
            trim()
            return
        }
        if timer == nil {
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.reset()
                trim()
            }
            source.activate()
            timer = source
        }
        timer?.schedule(deadline: .now() + .seconds(2))
    }

    func reset() {
        timer?.cancel()
        timer = nil
        pendingBytes = 0
    }
}
