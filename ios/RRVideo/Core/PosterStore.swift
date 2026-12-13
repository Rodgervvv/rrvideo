import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import ImageIO
import CryptoKit

/// 两级海报缓存：内存 NSCache + 磁盘双池（普通 40MB / 高清 80MB）。
/// 所有解码走 ImageIO 降采样，避免长列表把原图整张解到内存。
///
/// macOS 移植：`UIImage` 全部换成 `PlatformImage`（`NSImage`），
/// 解码/降采样仍走 ImageIO，缓存键、池大小与淘汰策略不变。
final class PosterStore: @unchecked Sendable {
    static let shared = PosterStore()

    private let memory: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.totalCostLimit = 120 * 1024 * 1024
        cache.countLimit = 600
        return cache
    }()

    private let ioQueue = DispatchQueue(label: "com.rodger.rrvideo.poster", qos: .utility)
    private let lock = NSLock()
    private var inFlight: Set<String> = []
    private var negative: Set<String> = []

    private let lowDir: URL
    private let hdDir: URL
    /// 列表小图（搜索行、历史行 48–64pt）专用池：按 320px 解码，
    /// 避免把 640px 的图解码进内存再缩到 64pt 显示。
    private let thumbDir: URL
    private let lowLimit = 40 * 1024 * 1024
    private let hdLimit = 80 * 1024 * 1024
    private let thumbLimit = 24 * 1024 * 1024

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = nil
        return URLSession(configuration: config, delegate: nil, delegateQueue: nil)
    }()

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        lowDir = base.appendingPathComponent("Posters/low", isDirectory: true)
        hdDir = base.appendingPathComponent("Posters/hd", isDirectory: true)
        thumbDir = base.appendingPathComponent("Posters/thumb", isDirectory: true)
        try? FileManager.default.createDirectory(at: lowDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: hdDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        ioQueue.async { [weak self] in
            self?.pruneIfNeeded()
        }
    }

    // MARK: - Public

    func memoryImage(_ urlString: String, hd: Bool, thumb: Bool = false) -> PlatformImage? {
        guard !urlString.isEmpty else { return nil }
        return memory.object(forKey: cacheKey(urlString, hd: hd, thumb: thumb) as NSString)
    }

    /// 目录条目海报：媒体站图床需要显式 Referer（豆瓣无 Referer 会 418）。
    /// 复用同一个内存/磁盘池；referer 不同不改变缓存键（同一 URL 的图内容一样）。
    func image(urlString: String, hd: Bool = false, thumb: Bool = false,
               referer: String) async -> PlatformImage? {
        await image(urlString: urlString, hd: hd, thumb: thumb, explicitReferer: referer)
    }

    func image(urlString: String, hd: Bool = false, thumb: Bool = false) async -> PlatformImage? {
        await image(urlString: urlString, hd: hd, thumb: thumb, explicitReferer: nil)
    }

    func image(urlString: String, hd: Bool, thumb: Bool = false,
               explicitReferer: String?) async -> PlatformImage? {
        let raw = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let key = cacheKey(raw, hd: hd, thumb: thumb)
        if let hit = memory.object(forKey: key as NSString) { return hit }

        switch beginLoad(key) {
        case .negative:
            return nil
        case .inFlight:
            // 同 URL 正在加载，短暂退避后读内存，避免同帧重复下载。
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 60_000_000)
                if let hit = memory.object(forKey: key as NSString) { return hit }
            }
            return nil
        case .started:
            break
        }

        defer {
            endLoad(key)
        }

        let fileURL = diskURL(for: raw, hd: hd, thumb: thumb)
        if let data = try? Data(contentsOf: fileURL),
           let decoded = downsampled(data, maxPixel: maxPixel(hd: hd, thumb: thumb)) {
            store(decoded, key: key)
            return decoded
        }

        guard let url = normalizedURL(raw) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(NetworkClient.defaultUA, forHTTPHeaderField: "User-Agent")
        let refererValue = explicitReferer.flatMap { $0.isEmpty ? nil : $0 } ?? referer(for: url)
        if !refererValue.isEmpty {
            request.setValue(refererValue, forHTTPHeaderField: "Referer")
        }
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                markNegative(key)
                return nil
            }
            guard !data.isEmpty else {
                markNegative(key)
                return nil
            }
            guard let decoded = downsampled(data, maxPixel: maxPixel(hd: hd, thumb: thumb)) else {
                markNegative(key)
                return nil
            }
            try? data.write(to: fileURL, options: .atomic)
            store(decoded, key: key)
            ioQueue.async { [weak self] in self?.pruneIfNeeded() }
            return decoded
        } catch {
            markNegative(key)
            return nil
        }
    }

    /// 详情/首页大图：优先高清池，失败回退普通池。
    func heroImage(urlString: String) async -> PlatformImage? {
        if let hd = await image(urlString: urlString, hd: true) { return hd }
        return await image(urlString: urlString, hd: false)
    }

    func prefetch(_ urls: [String], hd: Bool = false, thumb: Bool = false) {
        let unique = Array(Set(urls.filter { !$0.isEmpty })).prefix(12)
        for url in unique {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.image(urlString: url, hd: hd, thumb: thumb)
            }
        }
    }

    func clear() {
        memory.removeAllObjects()
        lock.lock(); negative.removeAll(); lock.unlock()
        try? FileManager.default.removeItem(at: lowDir)
        try? FileManager.default.removeItem(at: hdDir)
        try? FileManager.default.removeItem(at: thumbDir)
        try? FileManager.default.createDirectory(at: lowDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: hdDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
    }

    func diskUsage() -> Int {
        directorySize(lowDir) + directorySize(hdDir) + directorySize(thumbDir)
    }

    // MARK: - Internals

    private func normalizedURL(_ raw: String) -> URL? {
        var value = raw
        if value.hasPrefix("//") { value = "https:" + value }
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return URL(string: value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value)
        }
        return nil
    }

    private func referer(for url: URL) -> String {
        guard let scheme = url.scheme, let host = url.host else { return "" }
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/"
    }

    private func cacheKey(_ url: String, hd: Bool, thumb: Bool = false) -> String {
        let pool = thumb ? "thumb" : (hd ? "hd" : "low")
        return "\(pool)|\(url)"
    }

    private func diskURL(for url: String, hd: Bool, thumb: Bool = false) -> URL {
        let digest = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = thumb ? thumbDir : (hd ? hdDir : lowDir)
        return directory.appendingPathComponent(digest + ".img")
    }

    private func maxPixel(hd: Bool, thumb: Bool) -> CGFloat {
        if thumb { return 320 }
        return hd ? 1200 : 640
    }

    private func store(_ image: PlatformImage, key: String) {
        // NSCache 的 cost 必须按**解码后的像素内存**算；用压缩字节数会严重低估，
        // 让 120MB 的缓存实际占用远高于预算。
        let pixels = platformImagePixelSize(image)
        let cost = Int(max(0, pixels.width * pixels.height * 4))
        memory.setObject(image, forKey: key as NSString, cost: min(cost, 16 * 1024 * 1024))
    }

    private enum LoadState {
        case negative
        case inFlight
        case started
    }

    private func beginLoad(_ key: String) -> LoadState {
        lock.lock()
        defer { lock.unlock() }
        if negative.contains(key) { return .negative }
        if inFlight.contains(key) { return .inFlight }
        inFlight.insert(key)
        return .started
    }

    private func endLoad(_ key: String) {
        lock.lock()
        inFlight.remove(key)
        lock.unlock()
    }

    private func markNegative(_ key: String) {
        lock.lock()
        if negative.count > 2000 { negative.removeAll() }
        negative.insert(key)
        lock.unlock()
    }

    private func downsampled(_ data: Data, maxPixel: CGFloat) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return platformImage(data: data)
        }
        return platformImage(from: cg)
    }

    private func pruneIfNeeded() {
        prune(directory: lowDir, limit: lowLimit)
        prune(directory: hdDir, limit: hdLimit)
        prune(directory: thumbDir, limit: thumbLimit)
    }

    private func prune(directory: URL, limit: Int) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                     includingPropertiesForKeys: keys) else { return }
        var total = 0
        var entries: [(URL, Int, Date)] = []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { continue }
            let size = values.fileSize ?? 0
            total += size
            entries.append((file, size, values.contentModificationDate ?? .distantPast))
        }
        guard total > limit else { return }
        let ordered = entries.sorted { $0.2 < $1.2 }
        var current = total
        for entry in ordered {
            guard current > limit * 3 / 4 else { break }
            try? FileManager.default.removeItem(at: entry.0)
            current -= entry.1
        }
    }

    private func directorySize(_ url: URL) -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { partial, file in
            partial + ((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }
}
