import SwiftUI
import Foundation

// MARK: - 首页片源列表（2026-11-29 三十八改）

/// 首页 Hero 左上角那颗片源胶囊点开的面板。
///
/// 用户定稿（2026-11-29）：
///   - 只做「选用哪个片源作为首页数据」，不再放全源聚合开关与配置管理；
///   - 打开时显示测速：先出健康库缓存并排序，后台重测后逐条更新、不可用立即置底；
///   - 不可用源单独收起，点进二级页只读查看原因，不提供操作。
struct SourcePickerSheet: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss

    @StateObject private var model = SourceListModel()
    /// 片源名称模糊筛选（本地过滤，不触发网络搜索）。
    @State private var searchText = ""

    var body: some View {
        CompatNavigationStack {
            // ★2026-11-30 定稿：不再用 List（plain 样式自带行分隔线，用户嫌丑）。
            //   改成与设置页同一套「分组卡片」语言：SettingsGroup 卡片 + 无分隔线行。
            // ★可用源可能上千：外层 ScrollView + 内层 LazyVStack 惰性构建行，
            //   否则打开 sheet 就同步构建全部行视图，滚动会明显掉帧。
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 18) {
                    searchField

                    if store.activeSites.isEmpty {
                        SettingsGroup {
                            Button {
                                dismiss()
                                router.push(.configs)
                            } label: {
                                Label("去「我的片源」添加片源", systemImage: "plus.circle")
                            }
                            .foregroundStyle(AppTheme.accent)
                        }
                    } else {
                        // ★可用源可能上千：这里**不用 SettingsGroup**（它内部是普通 VStack，
                        //   会把所有行一次性建出来）。按 SettingsGroup 的结构自绘：
                        //   外层统一水平留白 → 标题（卡片外）→ LazyVStack 行（惰性构建）→
                        //   卡片背景不额外缩进 → footer（卡片外）。行内 16pt 内边距保证不贴边。
                        LazyVStack(alignment: .leading, spacing: 8) {
                            Text("可用片源 · \(filteredAvailable.count)")
                                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                                .foregroundStyle(AppTheme.tertiary)
                                .padding(.leading, 12)

                            LazyVStack(spacing: 0) {
                                if filteredAvailable.isEmpty {
                                    Text(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                         ? "当前没有可用的片源"
                                         : "没有匹配的片源名称")
                                        .font(.system(size: AppTheme.fsCaption))
                                        .foregroundStyle(AppTheme.tertiary)
                                        .padding(.horizontal, AppTheme.settingsRowLeading)
                                        .padding(.vertical, 14)
                                } else {
                                    ForEach(filteredAvailable) { row in
                                        Button {
                                            select(row.site)
                                        } label: {
                                            SourcePickRow(row: row,
                                                          isActive: row.site.key == store.activeSiteKey)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityIdentifier("source-row-\(row.site.key)")
                                    }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                                .fill(AppTheme.groupedCard))

                            if let footer = probingFooter {
                                Text(footer)
                                    .font(.system(size: AppTheme.fsCaption))
                                    .foregroundStyle(AppTheme.tertiary)
                                    .padding(.leading, 12)
                            }
                        }
                        .padding(.horizontal, AppTheme.horizontalPadding)

                        if !filteredUnavailable.isEmpty {
                            SettingsGroup(title: "其他") {
                                NavigationLink {
                                    UnavailableSourcesView(model: model, filter: searchText) { site in
                                        select(site, force: true)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "exclamationmark.triangle")
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(AppTheme.tertiary)
                                        Text("不可用片源")
                                            .font(.system(size: AppTheme.fsSubtitle))
                                            .foregroundStyle(AppTheme.secondary)
                                        Spacer()
                                        Text("\(filteredUnavailable.count)")
                                            .font(.system(size: AppTheme.fsBody).monospacedDigit())
                                            .foregroundStyle(AppTheme.tertiary)
                                    }
                                    .padding(.horizontal, AppTheme.settingsRowLeading)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("source-unavailable")
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.bottom, 24)
            }
            .compatScrollDismissesKeyboard(.immediately)
            .background(Color.clear)
            .navigationTitle("切换片源")
            .navigationBarTitleDisplayMode(.inline)
        }
        // 挂在 NavigationStack 上而不是 List：进入「不可用片源」二级页时 List 会离屏，
        // 挂 List 上会导致返回时重新 reload / 重新测速。
        .task {
            model.reload(sites: store.activeSites,
                         settings: store.settings,
                         activeSiteKey: store.activeSiteKey)
        }
        .onDisappear { model.cancel() }
        .compatPresentationDetents([.medium, .large])
        .compatPresentationDragIndicator(true)
        // 系统 sheet 的玻璃材质：不再用纯黑背景；再压一层固定深色，
        // 避免 sheet 展开时采样到首页不同区域、导致行底色跟着变。
        .compatPresentationBackground {
            ZStack {
                Rectangle().fill(.thickMaterial)
                // 固定深色压一层：sheet 展开时不再随背后的首页海报变色。
                Rectangle().fill(Color.black.opacity(0.60))
            }
        }
    }

    /// 标题下方搜索框：只按片源名称做本地模糊筛选，不触发网络搜索。
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.tertiary)
            TextField("搜索片源名称", text: $searchText)
                .font(.system(size: AppTheme.fsBody))
                .foregroundStyle(AppTheme.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("source-search")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppTheme.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
            .fill(AppTheme.controlBackground))
        .padding(.horizontal, AppTheme.horizontalPadding)
    }

    private var probingFooter: String? {
        if model.isProbing { return "正在测速，结果会实时更新…" }
        return nil
    }

    private var filteredAvailable: [SourceListModel.Row] {
        filterByName(model.available)
    }

    private var filteredUnavailable: [SourceListModel.Row] {
        filterByName(model.unavailable)
    }

    private func filterByName(_ rows: [SourceListModel.Row]) -> [SourceListModel.Row] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rows }
        return rows.filter { $0.site.presentableName.localizedStandardContains(query) }
    }

    private func select(_ site: Site, force: Bool = false) {
        store.selectSite(site, force: force)
        dismiss()
    }
}

// MARK: - 测速模型

@MainActor
final class SourceListModel: ObservableObject {
    struct Row: Identifiable {
        let site: Site
        let order: Int
        var latencyMs: Int?
        var throughputKBps: Double?
        var isProbing = false
        /// 该源跳过了 CMS 方式的 T1/T2 探测（JS 源 / Emby）。
        var probeSkipped = false
        var failureText: String?

        var id: String { site.key }

        /// 行副标题里的测速摘要（例如「1.2 MB/s · 320ms」）。
        var speedText: String? {
            var parts: [String] = []
            if let throughputKBps, throughputKBps > 0 {
                parts.append(throughputKBps >= 1000
                    ? String(format: "%.1f MB/s", throughputKBps / 1000)
                    : String(format: "%.0f KB/s", throughputKBps))
            }
            if let latencyMs, latencyMs > 0 {
                parts.append(latencyMs >= 1000
                    ? String(format: "%.1fs", Double(latencyMs) / 1000)
                    : "\(latencyMs)ms")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    private struct ProbeOutcome: Sendable {
        var key: String
        var ok: Bool
        var latencyMs: Int?
        var throughputKBps: Double?
        var failureClass: String?
        var failureText: String?
        /// 跳过测速（JS/Emby 源）：保持原顺序，不参与速度排序。
        var probeSkipped: Bool = false
    }

    @Published private(set) var available: [Row] = []
    @Published private(set) var unavailable: [Row] = []
    @Published private(set) var isProbing = false

    private var probeTask: Task<Void, Never>?
    private var pendingFlushTask: Task<Void, Never>?
    private var pendingOutcomes: [ProbeOutcome] = []
    private var generation = 0

    func reload(sites: [Site], settings: AppSettings, activeSiteKey: String? = nil) {
        cancel()
        generation += 1
        let token = generation

        var usableRows: [Row] = []
        var blockedRows: [Row] = []
        for (index, site) in sites.enumerated() {
            let record = SourceHealthStore.shared.record(for: site.key)
            var row = Row(site: site,
                          order: index,
                          latencyMs: record?.latencyMs,
                          throughputKBps: record?.throughputKBps)
            // JS 源和 Emby 跳过 CMS 探测：标记 probeSkipped，不参与速度排序。
            let resolved = SourceCapabilityResolver.resolve(site)
            row.probeSkipped = resolved.capability == .unrunnable || !resolved.playable
                ? false   // 不可用的在下面 unavailableReason 处理
                : (site.kind != .cmsJSON && site.kind != .cmsXML)
            // ★当前选中源永不进「不可用」：它正在给首页供数，首页都加载出来了，
            //   健康库里的 demoted/降权记录必然是历史误伤（recordSuccess 现在会清，
            //   但旧记录要等下次成功才解）。
            if site.key == activeSiteKey {
                row.isProbing = !row.probeSkipped
                usableRows.append(row)
                continue
            }
            if let reason = Self.unavailableReason(for: site) {
                row.failureText = reason
                blockedRows.append(row)
            } else {
                row.isProbing = !row.probeSkipped
                usableRows.append(row)
            }
        }
        available = rank(usableRows)
        unavailable = blockedRows
        startProbe(settings: settings, token: token)
    }

    func cancel() {
        probeTask?.cancel()
        probeTask = nil
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        pendingOutcomes = []
        generation += 1
    }

    // MARK: 探测

    private func startProbe(settings: AppSettings, token: Int) {
        let sites = available.map(\.site)
        guard !sites.isEmpty else {
            isProbing = false
            return
        }
        isProbing = true
        let limit = max(1, min(settings.searchConcurrency, 8))
        let wifiOnly = settings.probeOnWiFiOnly

        // 缓存新鲜时跳过 T2 抽样吞吐，避免每次打开都把几十个源各下载 ≤512KB。
        let freshCutoff = Date().addingTimeInterval(-Double(max(1, settings.probeFreshHours)) * 3600)
        var freshThroughputKeys = Set<String>()
        for site in sites {
            guard let record = SourceHealthStore.shared.record(for: site.key),
                  let throughput = record.throughputKBps, throughput > 0,
                  let at = record.lastSuccessAt, at > freshCutoff else { continue }
            freshThroughputKeys.insert(site.key)
        }

        probeTask = Task { [weak self] in
            guard let self else { return }
            for start in stride(from: 0, to: sites.count, by: limit) {
                if Task.isCancelled { break }
                let chunk = Array(sites[start..<min(start + limit, sites.count)])
                await withTaskGroup(of: ProbeOutcome.self) { group in
                    for site in chunk {
                        let needsThroughput = !freshThroughputKeys.contains(site.key)
                        group.addTask {
                            await Self.probe(site: site,
                                             needsThroughput: needsThroughput,
                                             wifiOnly: wifiOnly)
                        }
                    }
                    for await outcome in group {
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        guard token == self.generation else { return }
                        self.apply(outcome)
                    }
                }
            }
            guard token == self.generation else { return }
            // 探测全部结束：先把缓冲里的结果刷入，再清 isProbing。
            self.flushPending()
            self.isProbing = false
            for index in self.available.indices { self.available[index].isProbing = false }
        }
    }

    nonisolated private static func probe(site: Site,
                                          needsThroughput: Bool,
                                          wifiOnly: Bool) async -> ProbeOutcome {
        // ★2026-11-30：JS 源和 Emby 不走 CMS 方式的 `?ac=list` 探测——
        //   JS 源的 api 是驱动脚本路径（相对路径 / assets://），Emby 是自己的 REST API，
        //   用 CMS 语义请求它们必然失败并被误判为不可用。直接标记为「跳过测速」，保持原顺序。
        let resolved = SourceCapabilityResolver.resolve(site)
        let cacheEligible = site.kind == .cmsJSON || site.kind == .cmsXML
        guard cacheEligible else {
            return ProbeOutcome(key: site.key,
                                ok: true,
                                latencyMs: nil,
                                throughputKBps: nil,
                                failureClass: nil,
                                failureText: nil,
                                probeSkipped: true)
        }

        let latency = await SourceProbe.shared.probeLatency(site: site)
        guard latency.ok else {
            return ProbeOutcome(key: site.key,
                                ok: false,
                                latencyMs: latency.latencyMs,
                                throughputKBps: nil,
                                failureClass: latency.failureClass,
                                failureText: latency.message ?? "连接失败")
        }

        var throughput: Double?
        if needsThroughput, resolved.playable, !site.isEmby,
           NetworkMonitor.shared.allowsPlaybackProbe(wifiOnly: wifiOnly) {
            let result = await SourceProbe.shared.probeThroughput(site: site)
            if result.ok { throughput = result.throughputKBps }
        }

        return ProbeOutcome(key: site.key,
                            ok: true,
                            latencyMs: latency.latencyMs,
                            throughputKBps: throughput,
                            failureClass: nil,
                            failureText: nil)
    }

    private func apply(_ outcome: ProbeOutcome) {
        // ★探测结果先缓冲，由 flushPending 批量刷入：1000+ 源时逐条 rank + 重建 1000 行
        //   会把主线程打满（滚动掉帧的根因之一）。节流到每 300ms 一次。
        pendingOutcomes.append(outcome)
        if pendingFlushTask == nil {
            pendingFlushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                self?.flushPending()
            }
        }
    }

    private func flushPending() {
        pendingFlushTask = nil
        guard !pendingOutcomes.isEmpty else { return }
        let outcomes = pendingOutcomes
        pendingOutcomes = []

        for outcome in outcomes {
            guard let index = available.firstIndex(where: { $0.site.key == outcome.key }) else { continue }
            var row = available[index]
            row.isProbing = false

            if outcome.ok {
                if let latency = outcome.latencyMs { row.latencyMs = latency }
                if let throughput = outcome.throughputKBps { row.throughputKBps = throughput }
                row.failureText = nil
                available[index] = row
                if NetworkMonitor.shared.isOnline {
                    SourceHealthStore.shared.recordSuccess(key: row.site.key,
                                                          latencyMs: outcome.latencyMs,
                                                          throughputKBps: outcome.throughputKBps)
                }
            } else {
                row.failureText = outcome.failureText ?? "探测失败"
                available.remove(at: index)
                unavailable.append(row)
                if NetworkMonitor.shared.isOnline {
                    SourceHealthStore.shared.recordFailure(key: row.site.key,
                                                           failureClass: outcome.failureClass ?? "net",
                                                           isOnline: true)
                }
            }
        }
        // 一次排序替代 N 次逐条排序。
        available = rank(available)
    }

    private func rank(_ rows: [Row]) -> [Row] {
        rows.sorted { lhs, rhs in
            // 跳过测速的源（JS/Emby）保持原始顺序、排在 CMS 源之后。
            let leftSkipped = lhs.probeSkipped
            let rightSkipped = rhs.probeSkipped
            if leftSkipped != rightSkipped { return !leftSkipped }

            let leftSpeed = lhs.throughputKBps ?? 0
            let rightSpeed = rhs.throughputKBps ?? 0
            if leftSpeed != rightSpeed { return leftSpeed > rightSpeed }

            let leftLatency = lhs.latencyMs ?? Int.max
            let rightLatency = rhs.latencyMs ?? Int.max
            if leftLatency != rightLatency { return leftLatency < rightLatency }

            let leftScore = SourceHealthStore.shared.score(for: lhs.site.key)
            let rightScore = SourceHealthStore.shared.score(for: rhs.site.key)
            if leftScore != rightScore { return leftScore > rightScore }

            return lhs.order < rhs.order
        }
    }

    /// 结构上不可运行 / 健康库判定不可用 → 收进「不可用」二级页。
    nonisolated private static func unavailableReason(for site: Site) -> String? {
        let resolved = SourceCapabilityResolver.resolve(site)
        if resolved.capability == .unrunnable || !resolved.playable {
            return resolved.copy?.detail ?? "该源当前无法播放"
        }
        let state = SourceHealthStore.shared.state(for: site.key)
        guard state.usable else { return "健康状态：\(state.label)" }
        return nil
    }
}

// MARK: - 行与不可用页

private struct SourcePickRow: View {
    var row: SourceListModel.Row
    var isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.site.presentableName)
                        .font(.system(size: AppTheme.fsSubtitle, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    if let health = healthLabel {
                        Text(health)
                            .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                            .foregroundStyle(AppTheme.yellow)
                    }
                }
                HStack(spacing: 4) {
                    Text(row.site.sourceLabel)
                    if let speed = row.speedText {
                        Text("· \(speed)")
                    } else if row.probeSkipped {
                        Text("· 不支持测速")
                    } else if row.isProbing {
                        Text("· 测速中…")
                    }
                }
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            // iOS 原生选择列表的惯例：选中态只在行尾打勾，未选中不画占位圈。
            if isActive {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
            }
        }
        .padding(.horizontal, AppTheme.settingsRowLeading)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var healthLabel: String? {
        let state = SourceHealthStore.shared.state(for: row.site.key)
        guard state != .healthy, state != .unknown else { return nil }
        return state.label
    }
}

/// 不可用源二级页：展示原因与上次测速，每行可**强行选用**（2026-11-30 用户要求，
/// 覆盖此前「只读不操作」的定稿）。
private struct UnavailableSourcesView: View {
    @ObservedObject var model: SourceListModel
    var filter: String = ""
    var onSelect: (Site) -> Void

    private var rows: [SourceListModel.Row] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.unavailable }
        return model.unavailable.filter { $0.site.presentableName.localizedStandardContains(query) }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 18) {
                if rows.isEmpty {
                    EmptyStateView(icon: "exclamationmark.triangle",
                                   title: "没有匹配的片源",
                                   message: "换个片源名称关键词试试")
                        .padding(.top, 40)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("不可用片源 · \(rows.count)")
                            .font(.system(size: AppTheme.fsCaption, weight: .medium))
                            .foregroundStyle(AppTheme.tertiary)
                            .padding(.leading, 12)

                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                UnavailableRow(row: row) { onSelect(row.site) }
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                            .fill(AppTheme.groupedCard))

                        Text("源标记不可用只代表结构不支持或最近探测失败；强行选用后若首页加载失败，可在首页重试或回到这里换源。")
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(AppTheme.tertiary)
                            .padding(.leading, 12)
                    }
                    .padding(.horizontal, AppTheme.horizontalPadding)
                }
            }
            .padding(.vertical, 12)
            .padding(.bottom, 24)
        }
        .navigationTitle("不可用片源")
        .navigationBarTitleDisplayMode(.inline)
        .background(AppTheme.background.ignoresSafeArea())
    }
}

private struct UnavailableRow: View {
    var row: SourceListModel.Row
    var onSelect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.site.presentableName)
                    .font(.system(size: AppTheme.fsSubtitle))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Text(row.failureText ?? "当前不可用")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(2)
                if let speed = row.speedText {
                    Text("上次测速：\(speed)")
                        .font(.system(size: AppTheme.fsBadge))
                        .foregroundStyle(AppTheme.secondary)
                }
            }

            Spacer(minLength: 8)

            Button(action: onSelect) {
                Text("选用")
                    .font(.system(size: AppTheme.fsLabel, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(AppTheme.accentSoft))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("source-force-\(row.site.key)")
        }
        .padding(.horizontal, AppTheme.settingsRowLeading)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
