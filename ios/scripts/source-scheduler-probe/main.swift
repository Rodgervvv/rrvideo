import Foundation

/// 调度器回归（S3）。
///
/// 这层此前连出三个死锁（重复计数 / defer+Task 顺序 / 取消不穿透排队），
/// 每次的表现都是「首页空白 + 搜索无结果」而不报错，所以必须有探针盯住。
@main
struct SchedulerProbe {
    static var failures = 0
    static func check(_ name: String, _ ok: Bool) {
        if ok { print("  PASS \(name)") } else { print("  FAIL \(name)"); failures += 1 }
    }

    static func site(_ key: String, host: String, type: Int = 1) -> Site {
        var site = Site()
        site.key = key
        site.name = key
        site.type = type
        site.api = "https://\(host)/api.php/provide/vod"
        return site
    }

    static func main() async {
        print("== 1. 全局并发上限 ==")
        await checkLimit()

        print("\n== 2. 同 host 限流 ==")
        await checkPerHost()

        print("\n== 3. JS 车道串行 ==")
        await checkJSLane()

        print("\n== 4. 取消穿透排队（不泄漏槽）==")
        await checkCancellation()

        print("\n== 5. 探活让路（搜索优先）==")
        await checkProbeYields()

        print("\n== 6. 错峰归还：异常路径也还槽 ==")
        await checkErrorReleases()

        if failures == 0 { print("\nAll scheduler checks passed") }
        else { print("\n\(failures) scheduler check(s) failed"); exit(1) }
    }

    // 1
    static func checkLimit() async {
        await SourceScheduler.shared.setLimit(3)
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    _ = try? await SourceScheduler.run(
                        site: site("s\(index)", host: "h\(index).example")) {
                        await counter.enter()
                        try? await Task.sleep(nanoseconds: 40_000_000)
                        await counter.leave()
                    }
                }
            }
        }
        let peak = await counter.peakValue
        check("在飞峰值不超过 3（实测 \(peak)）", peak <= 3)
        let after = await SourceScheduler.shared.currentLoad()
        check("全部归还后 inFlight 归零（实测 \(after)）", after == 0)
    }

    // 2
    static func checkPerHost() async {
        await SourceScheduler.shared.setLimit(8)
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    _ = try? await SourceScheduler.run(
                        site: site("p\(index)", host: "same.example")) {
                        await counter.enter()
                        try? await Task.sleep(nanoseconds: 40_000_000)
                        await counter.leave()
                    }
                }
            }
        }
        let peak = await counter.peakValue
        check("同 host 峰值不超过 2（实测 \(peak)）", peak <= 2)
        check("同 host 全部执行完（计数 8）", await counter.total == 8)
    }

    // 3
    static func checkJSLane() async {
        var jsSite = site("js", host: "js.example", type: 3)
        jsSite.driver = "https://js.example/driver.js"
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    _ = try? await SourceScheduler.run(site: jsSite) {
                        await counter.enter()
                        try? await Task.sleep(nanoseconds: 40_000_000)
                        await counter.leave()
                    }
                }
            }
        }
        check("JS 车道同一时刻只有 1 个（实测 \(await counter.peakValue)）",
              await counter.peakValue <= 1)
        check("JS 任务全部执行完", await counter.total == 4)
    }

    // 4
    static func checkCancellation() async {
        await SourceScheduler.shared.setLimit(2)
        // 先用两个长任务占满槽。
        let hold = Hold()
        let tasks = (0..<2).map { index in
            Task {
                _ = try? await SourceScheduler.run(
                    site: site("hold\(index)", host: "hold.example")) {
                    await hold.markStarted()
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
        }
        await hold.waitStarted(2)
        // 再来一个，它一定在排队；立刻取消。
        let queued = Task {
            _ = try? await SourceScheduler.run(
                site: site("queued", host: "queued.example")) {
                Issue.record("被取消的任务不应执行")
                return
            }
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        queued.cancel()
        _ = await queued.value
        // 等占位任务结束后，槽必须全部还回来。
        for task in tasks { _ = await task.value }
        let load = await SourceScheduler.shared.currentLoad()
        check("取消后不泄漏槽（inFlight=\(load)）", load == 0)
        check("被取消的任务没有执行", !Issue.wasRecorded)
    }

    // 5
    static func checkProbeYields() async {
        await SourceScheduler.shared.setLimit(2)
        let order = Order()
        // 先塞 6 个探活。★每个探活要有一定耗时，否则它们会在搜索入队前就跑完，
        //   测不出「让路」这件事（探活真实也是网络请求，不是瞬时完成）。
        let probes = (0..<6).map { index in
            Task {
                _ = try? await SourceScheduler.run(
                    site: site("probe\(index)", host: "probe\(index).example"), isProbe: true) {
                    await order.record("probe")
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
            }
        }
        // 再塞 2 个搜索，它们必须全部先于剩余探活完成。
        try? await Task.sleep(nanoseconds: 20_000_000)
        let searches = (0..<2).map { index in
            Task {
                _ = try? await SourceScheduler.run(
                    site: site("search\(index)", host: "search.example")) {
                    await order.record("search")
                }
            }
        }
        for task in searches { _ = await task.value }
        // ★期望要准确：limit=2 时，探活队列前 2 个**已经拿到槽**（不能抢占已有槽），
        //   所以「前两个是 probe」是正常的。真正要保证的是：**还没拿到槽的探活不抢**，
        //   即搜索在这轮完成后，剩余探活才开始 —— 所以前 4 个事件里必须出现 search。
        let firstFour = await order.firstN(4)
        check("搜索抢在排队的探活之前（前 4 个=\(firstFour)）",
              firstFour.contains("search"))
        for task in probes { _ = await task.value }
        let load = await SourceScheduler.shared.currentLoad()
        check("探活跑完后 inFlight=\(load)", load == 0)
    }

    // 6
    static func checkErrorReleases() async {
        await SourceScheduler.shared.setLimit(2)
        for _ in 0..<6 {
            _ = try? await SourceScheduler.run(site: site("err", host: "err.example")) {
                throw RRVideoError.parse("模拟失败")
            }
        }
        let load = await SourceScheduler.shared.currentLoad()
        check("抛错路径也归还槽（inFlight=\(load)）", load == 0)
    }
}

// MARK: - 辅助

actor Counter {
    private var current = 0
    private(set) var peakValue = 0
    private(set) var total = 0
    func enter() {
        current += 1
        total += 1
        peakValue = max(peakValue, current)
    }
    func leave() { current = max(0, current - 1) }
}

actor Hold {
    private var started = 0
    func markStarted() { started += 1 }
    func waitStarted(_ count: Int) async {
        while started < count {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

actor Order {
    private var events: [String] = []
    func record(_ value: String) { events.append(value) }
    func firstN(_ count: Int) -> [String] { Array(events.prefix(count)) }
}

enum Issue {
    nonisolated(unsafe) private static var recorded = false
    nonisolated(unsafe) private static var lock = NSLock()
    static var wasRecorded: Bool {
        lock.lock(); defer { lock.unlock() }; return recorded
    }
    static func record(_ message: String) {
        lock.lock(); recorded = true; lock.unlock()
        print("      ⚠️ \(message)")
    }
}
