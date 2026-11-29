import Foundation

/// 源名与评分的纯逻辑回归（S4/S5）。
/// 不联网、不碰磁盘：`SourcePresentation` 与 `SourceScorePolicy` 都是纯函数。
@main
struct SourceLabelProbe {
    static var failures = 0

    static func check(_ name: String, _ condition: @autoclosure () -> Bool) {
        if condition() { print("  PASS \(name)") }
        else { print("  FAIL \(name)"); failures += 1 }
    }

    static func main() {
        print("== 1. 三种测速前缀 ==")
        checkMultirepoTag()
        checkSimpleTag()
        checkFullTag()

        print("\n== 2. 去噪与短名 ==")
        checkDecorativePrefix()
        checkShortLabel()

        print("\n== 3. 评分策略 ==")
        checkScore()

        print("\n== 4. 自动换源策略 ==")
        checkAutoSourcePlan()

        print("\n== 5. 身份 ==")
        checkIdentity()

        if failures == 0 { print("\nAll source label checks passed") }
        else { print("\n\(failures) source label check(s) failed"); exit(1) }
    }

    static func site(_ name: String, api: String = "https://a.example/vod", type: Int = 1) -> Site {
        var site = Site()
        site.key = name
        site.name = name
        site.type = type
        site.api = api
        return site
    }

    // 1

    static func checkMultirepoTag() {
        let label = site("[196ms] 电视").label
        check("多仓前缀：延迟解析为 196", label.speed.latencyMs == 196)
        check("多仓前缀：显示名干净", label.displayName == "电视")
        check("多仓前缀：没有残留的 [", !label.displayName.contains("["))
    }

    static func checkSimpleTag() {
        let label = site("[493KB/s|3512ms|中] 360").label
        check("简洁版：吞吐 493KB/s", label.speed.speedKBps == 493)
        check("简洁版：延迟 3512ms", label.speed.latencyMs == 3512)
        check("简洁版：稳定度「中」", label.speed.stability == "中")
        check("简洁版：显示名干净", label.displayName == "360")
        check("简洁版：速度摘要可读", label.speedSummary == "493KB/s · 3.5s · 中")
    }

    static func checkFullTag() {
        let label = site("[73ms|vv] 影视 • 索尼[直连]").label
        check("全量版：延迟 73ms", label.speed.latencyMs == 73)
        check("全量版：来源标签 vv", label.speed.origin == "vv")
        check("全量版：显示名保留主体", label.displayName.contains("索尼"))
        check("全量版：显示名不含前缀", !label.displayName.hasPrefix("["))
    }

    // 2

    static func checkDecorativePrefix() {
        check("表情前缀被去掉", site("🔥┃小胡┃4K").label.displayName == "小胡┃4K")
        check("竖线分隔被去掉", site("❤️无尽资源").label.displayName == "无尽资源")
        check("普通中文名不受影响", site("豆瓣").label.displayName == "豆瓣")
    }

    static func checkShortLabel() {
        let label = site("这是一个非常非常长的片源名称").label.shortLabel
        // 短名按扩展字形簇计数：10 个字 + 省略号。
        check("短名被截断", label.count <= 11)
        check("短名带省略号", label.hasSuffix("…"))
    }

    // 3

    static func checkScore() {
        var record = SourceHealthRecord(siteKey: "x")
        record.latencyMs = 200
        record.throughputKBps = 3000
        // ★必须给 lastSuccessAt：没有成功记录的源状态是 .unknown，策略直接返回 0.5，
        //   不管延迟多快。这是刻意的（「没测过的源不奖励也不惩罚」）。
        record.lastSuccessAt = Date()
        let fast = SourceScorePolicy.score(record)
        // 满分构成：可用性 0.45 + 可靠度 0.25（无失败 → Laplace 1.0）+ 速度 0.20（≤500ms 满分）
        // + 吞吐 0.10（≥2000KB/s 满分）= 1.0。
        check("快源满分（>0.95）", fast > 0.95)

        var slow = SourceHealthRecord(siteKey: "y")
        slow.latencyMs = 4800
        slow.throughputKBps = 120
        slow.lastSuccessAt = Date()
        let slowScore = SourceScorePolicy.score(slow)
        // 速度 0.068 + 吞吐 0.001 + 可用性 0.45 + 可靠度 0.25 ≈ 0.77。
        check("慢源分数明显低于快源", slowScore < 0.80)
        check("快源排在慢源前", fast > slowScore)

        var demoted = SourceHealthRecord(siteKey: "z")
        demoted.demotedUntil = Date().addingTimeInterval(3600)
        check("降权源分数为 0", SourceScorePolicy.score(demoted) == 0)

        check("未知源给 0.5", SourceScorePolicy.score(SourceHealthRecord(siteKey: "u")) == 0.5)
        check("退避 30 分钟", SourceScorePolicy.demoteBackoff(1) == 1800)
        check("退避 2 小时", SourceScorePolicy.demoteBackoff(2) == 7200)
        check("退避 24 小时", SourceScorePolicy.demoteBackoff(3) == 86400)
    }

    // 4

    static func checkAutoSourcePlan() {
        var target = Movie()
        target.name = "庆余年"
        target.year = "2024"

        func movie(_ name: String, _ year: String) -> Movie {
            var m = Movie(); m.name = name; m.year = year; return m
        }

        var good = site("好源")
        good.extras = SiteExtras()
        var blocked = site("csp源")
        blocked.runnable = false
        blocked.extras = SiteExtras()
        blocked.extras?.protocolClass = "cspJava"

        let plan = AutoSourcePolicy.plan(
            target: target,
            pools: [[movie("庆余年", "2024")], [movie("庆余年", "2024")], [movie("别的片", "2020")]],
            sites: [good, blocked, site("弱源")],
            attempted: [],
            healthScore: { $0 == "好源" ? 0.9 : 0.3 })

        check("只要标题匹配的源", plan.allSatisfy { $0.titleScore >= 0.5 })
        check("跳过 csp 源", !plan.contains { $0.site.key == "csp源" })
        check("最多 3 个源", plan.count <= AutoSourcePolicy.maxSources)
        check("同名片年份得满分", plan.first?.titleScore == 1.0)

        // 已试过的源不再出现。
        let again = AutoSourcePolicy.plan(target: target,
                                          pools: [[movie("庆余年", "2024")]],
                                          sites: [good], attempted: ["好源"],
                                          healthScore: { _ in 0.5 })
        check("会话黑名单生效", again.isEmpty)

        // 集号三级回退。
        let groups = [PlayGroup(from: "A", episodes: [
            Episode(name: "第1集", url: "a1"), Episode(name: "第2集", url: "a2"),
        ])]
        let mapped = AutoSourcePolicy.episodeIndex(in: groups, previousIndex: 1,
                                                   previousName: "第2集", fallbackGroupIndex: 0)
        check("集名命中", mapped.episode == 1)
        let clamped = AutoSourcePolicy.episodeIndex(in: groups, previousIndex: 9,
                                                    previousName: "不存在", fallbackGroupIndex: 0)
        check("越界回退到最后一集", clamped.episode == 1)
    }

    // 5

    static func checkIdentity() {
        let a = SourceIdentity.repoID(for: "https://x.example/a.json?sign=1")
        let b = SourceIdentity.repoID(for: "https://x.example/a.json?sign=2")
        check("签名参数不影响 repoID", a == b)
        check("repoID 长度 12", a.count == 12)

        let c = SourceIdentity.repoID(for: "https://x.example/b.json")
        check("不同仓得到不同 repoID", a != c)

        let key = SourceIdentity.namespacedKey("豆瓣", repoID: "abcdef123456")
        check("命名空间化 key", key == "豆瓣@abcdef12")

        check("归一化 api 去掉 query",
              SourceIdentity.normalizedAPI("https://a.example/vod?ac=list")
              == SourceIdentity.normalizedAPI("https://a.example/vod"))
    }
}
