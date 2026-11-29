import Foundation

/// 跨源自动换源的候选与决策（纯逻辑，方便被探针直接断言）。
///
/// 用户目标：「尽量少让用户自己理解和操作『换源』」。
/// 目录、体检、归一化都只是「让候选更好」；真正把用户的换源动作降到 0 次的，是这里。
///
/// 纪律（与鸿蒙 AutoSource 同一套思路，但收敛得更严）：
///   - 只对**同线路重试 + 换线用尽**之后才跨源
///   - 跳过 blocked / demoted / banned / Emby / `changeable == false`
///   - 会话内每个源只试一次（失败后进会话黑名单）
///   - 最多 3 个源、12 个候选
///   - 保持集号（集号 → 集名 → 索引 三级回退），成功后只记一条历史、只 toast 一次
enum AutoSourcePolicy {
    static let maxSources = 3
    static let maxCandidates = 12

    struct Candidate: Hashable, Sendable {
        var site: Site
        /// 标题精确度得分（0…1，越高越接近原片）。
        var titleScore: Double
        /// 健康分（0…1）。
        var healthScore: Double
    }

    /// 从候选源里挑出可以尝试的源，按「标题精确度 + 健康分」排序。
    /// - parameter attempted: 本次会话里已经试过的 siteKey（黑名单）。
    static func plan(target: Movie,
                     pools: [[Movie]],
                     sites: [Site],
                     attempted: Set<String>,
                     healthScore: (String) -> Double) -> [Candidate] {
        var candidates: [Candidate] = []
        var seenKeys = Set<String>()
        for (index, pool) in pools.enumerated() {
            guard sites.indices.contains(index) else { continue }
            let site = sites[index]
            guard !attempted.contains(site.key), !seenKeys.contains(site.key) else { continue }
            guard SourceCapabilityResolver.resolve(site).playable else { continue }
            guard !site.isEmby else { continue }
            if let changeable = site.extras?.changeable, changeable == false { continue }
            // 标题精确度：同名最高；只差季号次之；否则 0（不参与）。
            let best = pool.compactMap { movie -> Double? in
                let score = titleScore(target: target, candidate: movie)
                return score > 0 ? score : nil
            }.max()
            guard let best, best >= 0.5 else { continue }
            seenKeys.insert(site.key)
            candidates.append(Candidate(site: site, titleScore: best,
                                        healthScore: healthScore(site.key)))
        }
        // 排序：标题精确度优先，其次健康分；同等时保持原顺序（稳定）。
        let ranked = candidates.enumerated().sorted { lhs, rhs in
            if lhs.element.titleScore != rhs.element.titleScore {
                return lhs.element.titleScore > rhs.element.titleScore
            }
            if lhs.element.healthScore != rhs.element.healthScore {
                return lhs.element.healthScore > rhs.element.healthScore
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        return Array(ranked.prefix(maxSources)).prefix(maxCandidates).map { $0 }
    }

    /// 标题匹配得分。用 `TitleKey` 的归一化基名，避免「庆余年 第二季」被当成不同片。
    static func titleScore(target: Movie, candidate: Movie) -> Double {
        // 用 seriesKey（已去掉季号/语种/括号噪声），避免「庆余年 第二季」被当成不同片。
        let targetKey = TitleKey.seriesKey(target.name)
        let candidateKey = TitleKey.seriesKey(candidate.name)
        guard !targetKey.isEmpty, !candidateKey.isEmpty else { return 0 }
        if targetKey == candidateKey {
            // 同名且年份也一致：最高。
            let targetYear = TitleMeta.year(target)
            let candidateYear = TitleMeta.year(candidate)
            if targetYear > 0, candidateYear > 0, targetYear == candidateYear { return 1.0 }
            return 0.9
        }
        // 一方是另一方的前缀（「某某」vs「某某 粤语」）也算接近，但要求长度差不大。
        if targetKey.hasPrefix(candidateKey) || candidateKey.hasPrefix(targetKey) {
            let shorter = min(targetKey.count, candidateKey.count)
            let longer = max(targetKey.count, candidateKey.count)
            if shorter > 0, Double(shorter) / Double(longer) >= 0.75 { return 0.7 }
        }
        return 0
    }

    /// 在新源里找回同一集：**集号 → 集名 → 索引** 三级回退。
    static func episodeIndex(in groups: [PlayGroup], previousIndex: Int,
                             previousName: String, fallbackGroupIndex: Int) -> (group: Int, episode: Int) {
        let groupIndex = groups.indices.contains(fallbackGroupIndex) ? fallbackGroupIndex : 0
        guard groups.indices.contains(groupIndex) else { return (0, 0) }
        let episodes = groups[groupIndex].episodes
        guard !episodes.isEmpty else { return (groupIndex, 0) }

        // 1) 集名完全一致（最可靠：「第12集」「第 12 集」「EP12」各种写法的源站不同）
        let name = previousName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty,
           let index = episodes.firstIndex(where: {
               TitleMeta.normalized($0.name) == TitleMeta.normalized(name)
           }) {
            return (groupIndex, index)
        }
        // 2) 集号：旧索引在新源的合法范围内就直接用（两边集数一致时这是对的）。
        if episodes.indices.contains(previousIndex) { return (groupIndex, previousIndex) }
        // 3) 兜底：最后一集（新源更短的常见情况）。
        return (groupIndex, max(0, episodes.count - 1))
    }
}

/// 一次播放会话里跨源自动换源的状态机。
/// ★只做决策与记账，真正的起播由 PlaybackHost 执行（避免这里依赖 AVFoundation）。
@MainActor
final class AutoSourceSession: ObservableObject {
    /// 本次会话里已经试过的源（失败后进黑名单，不重复尝试）。
    private(set) var attempted: Set<String> = []
    /// 已经跨源切换过几次。
    private(set) var switchCount = 0
    /// 是否已经给用户提示过（只 toast 一次）。
    private(set) var didNotify = false
    /// 原始失败原因，全部失败时回退展示它。
    private(set) var originalError: String?

    func reset() {
        attempted = []
        switchCount = 0
        didNotify = false
        originalError = nil
    }

    func markAttempted(_ siteKey: String) {
        attempted.insert(siteKey)
    }

    func noteOriginalError(_ message: String) {
        if originalError == nil { originalError = message }
    }

    /// 是否还能继续尝试（未超上限）。
    var canContinue: Bool { switchCount < AutoSourcePolicy.maxSources }

    func noteSwitch() {
        switchCount += 1
        didNotify = true
    }
}
