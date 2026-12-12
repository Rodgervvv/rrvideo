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
///   - 搜索优先于探活（探活只在搜索队列清空后放行）
///
/// ★设计要点（2026-11-29 重写，此前同一处连出三个死锁）：
///   1. **槽用 `Lease` 表示**，拿到就必须还（`run` 里 do/catch 两路都还），
///      不再靠「调用方记得配对 release」这种容易漏的约定。
///   2. **每个等待者只会被唤醒一次**：
///      - 被 `drain()` 唤醒 → 拿到 Lease，正常执行
///      - 被 `cancelWaiter()` 唤醒 → 抛 `CancellationError`，**从未占用过槽**
///      两种情况互斥，因为「从队列里移除」在 actor 内是原子的。
///      —— 这就消掉了此前 `granted` 标记集合 + 两个 resume 路径的竞态。
///   3. **取消必须能穿透排队**：`CheckedContinuation` 本身不响应取消，
///      所以外层套 `withTaskCancellationHandler`，在 onCancel 里从队列摘掉并 resume(throwing)。
///      （此前用 `withCheckedContinuation` 不响应取消 → 排队中的请求永远挂着、
///        槽永远不还，最终所有源都排队，表现是首页空白 + 搜索无结果。）
///
/// ★覆盖范围：只管经 `NetworkClient` 的调用（CMS 列表/详情/搜索、配置导入、Emby、探活）。
///   JS 的 `req()` 走 `JSHostHTTP` 自己的 session，靠「JS 车道串行」天然限 1。
actor SourceScheduler {
    static let shared = SourceScheduler()

    /// 一次 acquire 的产物。持有它就意味着占用了一个槽，必须通过 `release(_:)` 归还。
    struct Lease: Sendable {
        fileprivate let host: String
        fileprivate let lane: Lane
    }

    enum Lane: Sendable {
        case network
        case js
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Lease, Error>
        let host: String
        let lane: Lane
    }

    private var limit = 8
    private var inFlight = 0
    private var hostInFlight: [String: Int] = [:]
    private var jsInFlight = 0
    /// 搜索与探活分开排队：探活只在搜索队列清空后才放行。
    private var searchWaiters: [Waiter] = []
    private var probeWaiters: [Waiter] = []

    /// 由 AppStore 在设置变化时调用。钳到 2…16。
    func setLimit(_ value: Int) {
        limit = max(2, min(16, value))
        drain()
    }

    /// 调试用：当前在飞数量。
    func currentLoad() -> Int { inFlight }

    // MARK: - 获取 / 归还

    /// 取得一个执行槽。
    /// - parameter host: 归一化后的 host，用于同 host 限流。
    /// - parameter isProbe: 探活任务，排在搜索之后。
    /// - parameter isJS: JS 车道（全局只有 1 个槽）。
    /// - Throws: `CancellationError` —— 排队期间被取消，**从未占用槽**，不要归还。
    func acquire(host: String, isProbe: Bool = false, isJS: Bool = false) async throws -> Lease {
        let lane: Lane = isJS ? .js : .network
        // 入队前就已经被取消：直接退出，不占槽。
        try Task.checkCancellation()
        if canStart(host: host, lane: lane) {
            start(host: host, lane: lane)
            return Lease(host: host, lane: lane)
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let waiter = Waiter(id: id, continuation: continuation,
                                    host: host, lane: lane)
                if isProbe { probeWaiters.append(waiter) }
                else { searchWaiters.append(waiter) }
            }
        } onCancel: {
            // 取消发生在排队中 → 从队列摘掉并以 CancellationError 唤醒。
            // 若 drain() 已经把它唤醒（不在队列里了），这里什么都不做，
            // 调用方会正常拿到 Lease 并自己归还。
            Task { await self.cancelWaiter(id) }
        }
    }

    /// 归还一个槽。**必须**与拿到的 `Lease` 一一对应。
    func release(_ lease: Lease) {
        switch lease.lane {
        case .js:
            jsInFlight = max(0, jsInFlight - 1)
        case .network:
            inFlight = max(0, inFlight - 1)
            if let count = hostInFlight[lease.host] {
                if count <= 1 { hostInFlight.removeValue(forKey: lease.host) }
                else { hostInFlight[lease.host] = count - 1 }
            }
        }
        drain()
    }

    // MARK: - 内部

    private func canStart(host: String, lane: Lane) -> Bool {
        if lane == .js { return jsInFlight == 0 }
        guard inFlight < limit else { return false }
        guard (hostInFlight[host] ?? 0) < 2 else { return false }
        return true
    }

    private func start(host: String, lane: Lane) {
        if lane == .js {
            jsInFlight += 1
            return
        }
        inFlight += 1
        hostInFlight[host] = (hostInFlight[host] ?? 0) + 1
    }

    /// 取消一个还在排队的请求。**只有它真的还在队列里时才唤醒**（保证「只唤醒一次」）。
    private func cancelWaiter(_ id: UUID) {
        if let index = searchWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = searchWaiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
            return
        }
        if let index = probeWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = probeWaiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    /// 分配空出来的槽：先满足搜索，全部排完后再考虑探活。
    private func drain() {
        // 搜索优先：反复扫描，直到队列不再缩短。
        var progressed = true
        while progressed, !searchWaiters.isEmpty {
            progressed = false
            var remaining: [Waiter] = []
            for waiter in searchWaiters {
                if canStart(host: waiter.host, lane: waiter.lane) {
                    start(host: waiter.host, lane: waiter.lane)
                    waiter.continuation.resume(returning: Lease(host: waiter.host, lane: waiter.lane))
                    progressed = true
                } else {
                    remaining.append(waiter)
                }
            }
            searchWaiters = remaining
        }
        // 搜索队列空了才轮到探活。
        guard searchWaiters.isEmpty, !probeWaiters.isEmpty else { return }
        var remainingProbes: [Waiter] = []
        for waiter in probeWaiters {
            if canStart(host: waiter.host, lane: waiter.lane) {
                start(host: waiter.host, lane: waiter.lane)
                waiter.continuation.resume(returning: Lease(host: waiter.host, lane: waiter.lane))
            } else {
                remainingProbes.append(waiter)
            }
        }
        probeWaiters = remainingProbes
    }
}

extension SourceScheduler {
    /// 在调度器预算内执行一段取数工作。
    ///
    /// ★归还槽必须**结构化地**等它跑完（`do/catch` 而不是 `defer { Task { … } }`）：
    ///   `Task {}` 不保证顺序，release 可能排到下一个 acquire 之后 → 死锁；
    ///   而且抛错路径必须也归还，否则一次失败就永久漏一个槽。
    static func run<T: Sendable>(site: Site, isProbe: Bool = false,
                                 _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let host = URLComponents(string: site.api)?.host?.lowercased() ?? "unknown"
        let isJS = site.kind == .jsSpider
        let lease = try await shared.acquire(host: host, isProbe: isProbe, isJS: isJS)
        do {
            let value = try await work()
            await shared.release(lease)
            return value
        } catch {
            await shared.release(lease)
            throw error
        }
    }
}
