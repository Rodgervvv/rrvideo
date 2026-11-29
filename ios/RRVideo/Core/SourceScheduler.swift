import Foundation

/// 源侧取数的全局并发闸门。
///
/// ★为什么需要：`SearchModel.fetch` 用 `withTaskGroup` 无上限并发，`searchableSites`
///   一旦到 53 个（目标源 `ok` 仓实测），就会一次性打出 53 个请求；
///   而 `AppSettings.searchConcurrency` 这个字段**全项目此前零读取**。
///
/// 约束：
///   - 全局在飞 ≤ `searchConcurrency`（钳到 2…16）
///   - 同 host ≤ 2（防止把单台接口打崩）
///   - **JS 车道并发 = 1**：`JSEngine` 只有一条串行队列，并发只会排队雪崩
///   - 搜索优先于探活：探活任务在搜索有积压时主动让路
///
/// ★覆盖范围要说清：这里只管经 `NetworkClient` 的调用（CMS 列表/详情/搜索、配置导入、Emby、探活）。
///   JS 的 `req()` 走 `JSHostHTTP` 自己的 session，靠「JS 车道串行」天然限 1。
actor SourceScheduler {
    static let shared = SourceScheduler()

    private var limit = 8
    private var inFlight = 0
    private var hostInFlight: [String: Int] = [:]
    private var jsInFlight = 0
    private var waiters: [Waiter] = []
    /// 搜索排队数。> 0 时探活让路。
    private var searchPressure = 0

    struct Waiter {
        var continuation: CheckedContinuation<Void, Never>
        var host: String
        var isProbe: Bool
    }

    /// 由 AppStore 在设置变化时调用。钳到 2…16。
    func setLimit(_ value: Int) {
        limit = max(2, min(16, value))
        drain()
    }

    /// 搜索开始/结束（成对调用），用来让探活让路。
    func beginSearchPressure() { searchPressure += 1 }
    func endSearchPressure() { searchPressure = max(0, searchPressure - 1); drain() }

    /// 取得一个执行槽。返回后**必须**调用 `release()`。
    /// - parameter host: 归一化后的 host，用于同 host 限流。
    /// - parameter isProbe: 探活任务，搜索有积压时会让路。
    /// - parameter isJS: JS 车道（全局只有 1 个槽）。
    func acquire(host: String, isProbe: Bool = false, isJS: Bool = false) async {
        // JS 车道单独计数，且不受全局 limit 影响（它天然只有 1）。
        if isJS {
            if jsInFlight == 0 {
                jsInFlight = 1
                return
            }
            // ★等待者被 drain() 唤醒时，drain() 已经把 jsInFlight 置 1 并 resume；
            //   这里**不能**再置一次（会变成 2 且 release 只减 1，永久卡死）。
            await withCheckedContinuation { continuation in
                waiters.append(Waiter(continuation: continuation, host: "js", isProbe: isProbe))
            }
            return
        }
        if canStart(host: host, isProbe: isProbe) {
            start(host: host)
            return
        }
        // ★同理：drain() 在唤醒前已经调用 start(host:)，这里不能再调一次。
        //   旧实现重复 start 会把 inFlight 加两次、release 只减一次 —— 计数泄漏后
        //   所有源都会「永远排队」，表现为列表/分类页一直骨架屏（2026-11-29 实测踩到）。
        await withCheckedContinuation { continuation in
            waiters.append(Waiter(continuation: continuation, host: host, isProbe: isProbe))
        }
    }

    func release(host: String, isJS: Bool = false) {
        if isJS {
            jsInFlight = 0
            drain()
            return
        }
        inFlight = max(0, inFlight - 1)
        if let count = hostInFlight[host] {
            if count <= 1 { hostInFlight.removeValue(forKey: host) }
            else { hostInFlight[host] = count - 1 }
        }
        drain()
    }

    /// 调试用：当前在飞数量。
    func currentLoad() -> Int { inFlight }

    // MARK: - 内部

    private func canStart(host: String, isProbe: Bool) -> Bool {
        guard inFlight < limit else { return false }
        guard (hostInFlight[host] ?? 0) < 2 else { return false }
        // 探活让路：只要还有搜索在排队，探活就不抢新槽。
        if isProbe, searchPressure > 0, !waiters.isEmpty { return false }
        return true
    }

    private func start(host: String) {
        inFlight += 1
        hostInFlight[host] = (hostInFlight[host] ?? 0) + 1
    }

    private func drain() {
        guard !waiters.isEmpty else { return }
        var remaining: [Waiter] = []
        for waiter in waiters {
            if waiter.host == "js" {
                if jsInFlight == 0 { jsInFlight = 1; waiter.continuation.resume() }
                else { remaining.append(waiter) }
                continue
            }
            if canStart(host: waiter.host, isProbe: waiter.isProbe) {
                start(host: waiter.host)
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        waiters = remaining
    }
}

extension SourceScheduler {
    /// 在调度器预算内执行一段取数工作。把「信号量」的 acquire/release 收在一处，
    /// 避免调用点漏写 release（漏写 = 永久卡死）。
    ///
    /// ★release 必须**结构化地**等它跑完（`do/catch` 而不是 `defer { Task { … } }`）：
    ///   `Task {}` 不保证顺序，release 可能排到下一个 acquire 之后 → 死锁。
    ///   同时保证抛错路径也一定释放（否则一次失败就永久占一个槽）。
    static func run<T: Sendable>(site: Site, isProbe: Bool = false,
                                 _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let host = URLComponents(string: site.api)?.host?.lowercased() ?? "unknown"
        let isJS = site.kind == .jsSpider
        await shared.acquire(host: host, isProbe: isProbe, isJS: isJS)
        do {
            let value = try await work()
            await shared.release(host: host, isJS: isJS)
            return value
        } catch {
            await shared.release(host: host, isJS: isJS)
            throw error
        }
    }
}
