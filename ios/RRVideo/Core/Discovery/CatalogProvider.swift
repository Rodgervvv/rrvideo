import Foundation

/// 目录 provider 的公共协议。
protocol CatalogProvider: Sendable {
    var source: CatalogSource { get }
    /// 一页发现结果。`offset` 由各 provider 自己换算成页码 / start。
    func fetch(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage
    /// 条目详情（补简介、集数、IMDb ID 等）。
    func detail(_ record: CatalogRecord) async throws -> CatalogRecord
}

extension CatalogProvider {
    func detail(_ record: CatalogRecord) async throws -> CatalogRecord { record }
}

/// provider 请求闸门：单飞 + 最小间隔 + 退避。
///
/// ★豆瓣匿名配额按 IP 计，**并发**才是打爆它的主因；TMDB 也有速率限制。
/// 每个 provider 一个实例，任意时刻只有一个请求在飞。
actor RequestGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var lastRequestAt = Date.distantPast
    private var cooldownUntil = Date.distantPast
    private let minimumGap: TimeInterval

    init(minimumGap: TimeInterval) {
        self.minimumGap = minimumGap
    }

    func acquire() async {
        if !busy {
            busy = true
        } else {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        // 冷却（429 / 418 退避）期间排队，最短间隔也在这里补。
        let now = Date()
        let waitUntil = max(lastRequestAt.addingTimeInterval(minimumGap), cooldownUntil)
        if waitUntil > now {
            try? await Task.sleep(nanoseconds: UInt64(waitUntil.timeIntervalSince(now) * 1_000_000_000))
        }
        lastRequestAt = Date()
    }

    func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// 触发退避：`seconds` 内的请求全部排队等待。
    func backoff(_ seconds: TimeInterval) {
        cooldownUntil = max(cooldownUntil, Date().addingTimeInterval(seconds))
    }

    func cooldownRemaining() -> TimeInterval {
        max(0, cooldownUntil.timeIntervalSinceNow)
    }
}

/// 带闸门的 HTTP 取数：provider 里所有请求都走它。
enum CatalogHTTP {
    static func text(_ urlString: String, headers: [String: String] = [:],
                     gate: RequestGate, timeout: TimeInterval = 12) async throws -> String {
        await gate.acquire()
        let result: HTTPResult
        do {
            result = try await NetworkClient.shared.send("GET", urlString: urlString,
                                                         headers: headers, timeout: timeout)
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
        if result.status == 429 || result.status == 418 {
            await gate.backoff(60)
            throw CatalogError.throttled
        }
        guard (200..<300).contains(result.status) else {
            throw CatalogError.unavailable("HTTP \(result.status)")
        }
        guard !result.data.isEmpty else { throw CatalogError.badResponse }
        return result.text
    }

    static func json(_ urlString: String, headers: [String: String] = [:],
                     gate: RequestGate, timeout: TimeInterval = 12) async throws -> Any {
        let text = try await text(urlString, headers: headers, gate: gate, timeout: timeout)
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            throw CatalogError.badResponse
        }
        return object
    }

    static func postJSON(_ urlString: String, body: String, headers: [String: String] = [:],
                         gate: RequestGate, timeout: TimeInterval = 15) async throws -> Any {
        await gate.acquire()
        var merged = headers
        merged["Content-Type"] = "application/json"
        let result: HTTPResult
        do {
            result = try await NetworkClient.shared.send("POST", urlString: urlString,
                                                         headers: merged,
                                                         body: body.data(using: .utf8),
                                                         timeout: timeout)
            await gate.release()
        } catch {
            await gate.release()
            throw error
        }
        if result.status == 429 { await gate.backoff(60); throw CatalogError.throttled }
        guard (200..<300).contains(result.status) else {
            throw CatalogError.unavailable("HTTP \(result.status)")
        }
        guard let data = result.data as Data?,
              let object = try? JSONSerialization.jsonObject(with: data) else {
            throw CatalogError.badResponse
        }
        return object
    }
}

// MARK: - 轻量 JSON 读取

extension Dictionary where Key == String, Value == Any {
    func int(_ key: String) -> Int? {
        if let value = self[key] as? Int { return value }
        if let value = self[key] as? Double { return Int(value) }
        if let value = self[key] as? String { return Int(value) }
        return nil
    }

    func double(_ key: String) -> Double? {
        if let value = self[key] as? Double { return value }
        if let value = self[key] as? Int { return Double(value) }
        if let value = self[key] as? String { return Double(value) }
        return nil
    }

    func str(_ key: String) -> String {
        if let value = self[key] as? String { return value }
        if let value = self[key] as? Int { return String(value) }
        return ""
    }

    func strings(_ key: String) -> [String] {
        if let list = self[key] as? [String] { return list }
        if let list = self[key] as? [Any] { return list.compactMap { $0 as? String } }
        return []
    }

    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func array(_ key: String) -> [Any]? { self[key] as? [Any] }
}
