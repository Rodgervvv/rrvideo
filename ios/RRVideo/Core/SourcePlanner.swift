import Foundation

/// 从「一堆源」推导出 UI 与业务真正使用的四个集合。
///
/// ★为什么集中：现在默认源、可搜索集、聚合集、换源候选分散在 AppStore 的多个地方，
///   各自用不同的过滤条件（`playableSites.first` / `searchable && key != current` 等），
///   导致「搜索里能搜到的源」和「换源面板里能选的源」不是同一套。
final class SourcePlanner {
    private let health = SourceHealthStore.shared

    struct Input {
        var sites: [Site]
        var activeSiteKey: String?
        var settings: AppSettings
        /// 当前源是否仍然健康（用于滞后保护）。
        var activeStillHealthy: Bool
    }

    // MARK: - 默认源（滞后保护）

    /// 默认源选择：**已经选中的不要无缘无故换掉**。
    /// 只有它被 demote / banned / 不存在时才切到最高分的源，并返回切换原因让 UI 提示。
    struct DefaultPick {
        var site: Site?
        /// 发生了切换时的提示文案（nil = 没换）。
        var switchedFrom: String?
    }

    func pickDefault(_ input: Input) -> DefaultPick {
        let usable = input.sites.filter { isUsable($0) }
        guard !usable.isEmpty else { return DefaultPick(site: input.sites.first, switchedFrom: nil) }

        if let key = input.activeSiteKey,
           let current = input.sites.first(where: { $0.key == key }) {
            if isUsable(current) {
                // 滞后保护：仍然可用就不动，哪怕别的源分更高。
                return DefaultPick(site: current, switchedFrom: nil)
            }
            let best = ranked(usable).first
            let oldLabel = current.presentableName
            return DefaultPick(site: best, switchedFrom: oldLabel)
        }
        return DefaultPick(site: ranked(usable).first, switchedFrom: nil)
    }

    // MARK: - 可搜索集

    /// 搜索用的源集：当前源置顶 + 健康且可搜索的源。
    /// - 排除 blocked / banned
    /// - 默认排除 demoted（`includeDemotedInSearch` 打开时保留但在末尾）
    /// - 受 `searchSiteLimit` 限制（防止 53 个源一次打出去）
    func searchableSites(_ input: Input) -> [Site] {
        let current = input.activeSiteKey.flatMap { key in input.sites.first { $0.key == key } }
        var candidates = input.sites.filter { site in
            guard isUsable(site) else { return false }
            guard site.searchable else { return false }
            let resolved = SourceCapabilityResolver.resolve(site)
            guard resolved.searchable else { return false }
            if health.state(for: site.key) == .demoted, !input.settings.includeDemotedInSearch {
                return false
            }
            return true
        }
        candidates = ranked(candidates)
        // 当前源无论如何排最前：用户刚选的源应该立刻能搜。
        if let current, current.searchable, isUsable(current),
           candidates.contains(where: { $0.key == current.key }) {
            candidates.removeAll { $0.key == current.key }
            candidates.insert(current, at: 0)
        }
        let limit = max(1, input.settings.searchSiteLimit)
        return Array(candidates.prefix(limit))
    }

    // MARK: - 聚合集

    /// 聚合首页用的源：健康 top K，且**每个仓至少保证 1 个代表**，避免单仓垄断。
    func aggregateSites(_ input: Input) -> [Site] {
        var candidates = input.sites.filter { site in
            guard isUsable(site) else { return false }
            guard SourceCapabilityResolver.resolve(site).playable else { return false }
            if health.state(for: site.key) == .demoted { return false }
            return true
        }
        candidates = ranked(candidates)
        let limit = max(1, input.settings.aggregateSiteLimit)
        guard input.settings.aggregateAcrossRepos else {
            return Array(candidates.prefix(limit))
        }
        // 每仓先取一个代表，再按分数补满。
        var picked: [Site] = []
        var seenRepos = Set<String>()
        var rest: [Site] = []
        for site in candidates {
            guard let repoID = site.extras?.repoID else {
                rest.append(site)
                continue
            }
            if seenRepos.insert(repoID).inserted, picked.count < limit {
                picked.append(site)
            } else {
                rest.append(site)
            }
        }
        for site in rest where picked.count < limit {
            picked.append(site)
        }
        return picked
    }

    // MARK: - 换源候选

    /// 换源面板与自动换源用：全部可播源，按分数排序，失败原因随行带出。
    /// ★`changeable == false` 的源**不进自动换源候选**（源站声明了不允许换源），
    ///   但换源面板里仍然可见（用户手动点不受这个限制）。
    func switchCandidates(_ input: Input) -> [Site] {
        ranked(input.sites.filter { SourceCapabilityResolver.resolve($0).playable && isUsable($0) })
    }

    func autoSwitchCandidates(_ input: Input) -> [Site] {
        ranked(input.sites.filter { site in
            guard SourceCapabilityResolver.resolve(site).playable else { return false }
            guard isUsable(site) else { return false }
            // Emby 不参与自动换源：集数语义不同（500 上限），而且它是用户自己的服务器。
            guard !site.isEmby else { return false }
            // 源站声明「不允许换源」。
            if let changeable = site.extras?.changeable, changeable == false { return false }
            // 已经 demote 的也不再用。
            if health.state(for: site.key) == .demoted { return false }
            return true
        })
    }

    // MARK: - 排序

    /// 按健康分降序；同分时保持原有顺序（稳定排序，避免每次刷新顺序乱跳）。
    func ranked(_ sites: [Site]) -> [Site] {
        let scores = sites.map { health.score(for: $0.key) }
        return sites.enumerated()
            .sorted { lhs, rhs in
                if scores[lhs.offset] != scores[rhs.offset] {
                    return scores[lhs.offset] > scores[rhs.offset]
                }
                return lhs.offset < rhs.offset
            }
            .map { $0.element }
    }

    private func isUsable(_ site: Site) -> Bool {
        let resolved = SourceCapabilityResolver.resolve(site)
        guard resolved.capability != .unrunnable else { return false }
        let state = health.state(for: site.key)
        return state.usable
    }
}
