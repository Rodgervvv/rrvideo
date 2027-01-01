import SwiftUI

/// 某个配置下的**片源清单**。
///
/// 需求来源（2026-11-26）：「内置的源也要在设置的地方列出来，能够允许我删除或者修改」。
/// 之前「片源与配置」只列配置（内置片源 / 每个 TVBox 订阅算一行），单个源改不了也删不掉；
/// 而且启动时的 `bootstrapIfNeeded` 会把整个配置按包内 JSON 重写，删了下次启动又回来。
/// 现在：清单在这里逐条列出 → 改名 / 改接口 / 参与搜索 / 删除；启动不再覆盖用户改动。
struct SourceManageView: View {
    var configID: UUID

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var editing: Site?
    /// 正在切换的多仓仓库 URL（空 = 没在切换）
    @State private var switchingRepo = ""
    /// 切换仓库失败原因（内联显示，避免被 sheet/转场挡住）
    @State private var switchError = ""
    /// 右上角「测试全部片源」的进行中状态（按钮转圈并禁用重复点击）
    @State private var testing = false

    /// 可测试的源（可运行且能播放）；没有时右上角按钮置灰。
    private var testableSites: [Site] {
        (config?.sites ?? []).filter {
            let resolved = SourceCapabilityResolver.resolve($0)
            return resolved.playable && !$0.isEmby
        }
    }

    private var config: ConfigEntry? { store.configs.first { $0.id == configID } }
    private var isBuiltin: Bool {
        config?.sourceURL.lowercased().hasPrefix("builtin://") ?? false
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    if let config {
                        header(config)
                        if let repos = config.repos, repos.count > 0 {
                            repoSection(config, repos: repos)
                            if !switchError.isEmpty {
                                Text(switchError)
                                    .font(.system(size: AppTheme.fsCaption))
                                    .foregroundStyle(AppTheme.yellow)
                                    .padding(.horizontal, 20)
                            }
                        }
                        if config.sites.isEmpty {
                            EmptyStateView(icon: "antenna.radiowaves.left.and.right.slash",
                                           title: "这个配置里没有片源了",
                                           message: isBuiltin ? "可以在下方恢复内置源，或直接删除这个配置。" : "可以返回上一页删除这个配置。")
                        } else {
                            siteSection(config)
                        }
                        if isBuiltin { restoreSection }
                        maintenanceSection(config)
                        tipSection
                    } else {
                        EmptyStateView(icon: "questionmark.folder", title: "配置不存在",
                                       message: "它可能已经被删除了。")
                    }
                }
                .padding(.vertical, 16)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle("片源列表")
        .navigationBarTitleDisplayMode(.inline)
        .compatToolbarBackgroundHidden()
        .immersiveScrollEdge()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // ★「测试全部片源」放右上角（2026-11-29 用户定稿）：
                //   它是这个页面的主要动作，放列表最下方要滑到底才看得到。
                Button {
                    startTest()
                } label: {
                    if testing {
                        ProgressView().controlSize(.small).tint(AppTheme.text)
                    } else {
                        Image(systemName: "bolt.horizontal")
                            .font(.system(size: 17))
                            .foregroundStyle(AppTheme.text)
                    }
                }
                .disabled(testing || testableSites.isEmpty)
                .accessibilityLabel("测试全部片源")
            }
        }
        .sheet(item: $editing) { site in
            SiteEditSheet(site: site) { name, api, searchable in
                store.updateSite(configID: configID, siteKey: site.key,
                                 name: name, api: api, searchable: searchable)
                dialogs.showToast("已保存", icon: "checkmark.circle")
            }
        }
    }

    // MARK: 头部

    private func header(_ config: ConfigEntry) -> some View {
        let active = config.id == store.activeConfigID
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(config.name)
                    .font(.system(size: AppTheme.fsTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                if active {
                    Text("当前配置")
                        .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AppTheme.accentSoft))
                }
                Spacer()
            }
            Text(subtitle(config))
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
                .lineLimit(2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous).fill(AppTheme.surface))
        .padding(.horizontal, 16)
    }

    private func subtitle(_ config: ConfigEntry) -> String {
        let playable = config.playableSites.count
        let total = config.sites.count
        let host = config.sourceURL.lowercased().hasPrefix("builtin://")
            ? "随 App 内置" : (URL(string: config.sourceURL)?.host ?? config.sourceURL)
        return "\(total) 个片源 · \(playable) 个可播放 · \(host)"
    }

    // MARK: 多仓仓库

    /// 多仓配置：列出所有仓库，当前仓库打勾；点其它仓库即切换（会重新抓取并替换片源）。
    private func repoSection(_ config: ConfigEntry, repos: [ConfigRepo]) -> some View {
        SettingsGroup(title: "仓库（\(repos.count)）",
                      footer: "切换仓库会重新抓取该仓的片源列表；当前仓库的改动不会保留。") {
            ForEach(Array(repos.enumerated()), id: \.element.id) { index, repo in
                let current = repo.url == config.repoURL
                Button {
                    guard !current, switchingRepo.isEmpty else { return }
                    switchError = ""
                    switchingRepo = repo.url
                    Task {
                        do {
                            try await store.switchRepo(configID: configID, repo: repo)
                            if store.activeConfigID == configID,
                               let updated = store.configs.first(where: { $0.id == configID }) {
                                // 重新选中同一配置：把 activeSiteKey 指到新仓的第一个可用源，
                                // 首页/搜索的 reload 才会立刻生效。
                                store.selectConfig(updated)
                            }
                            // 切换面板可能已被返回手势收起：提示照样从根视图弹。
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                dialogs.showToast("已切换到 \(repo.name)", icon: "checkmark.circle")
                            }
                        } catch {
                            switchError = error.localizedDescription
                        }
                        switchingRepo = ""
                    }
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(repo.name)
                                .font(.system(size: AppTheme.fsBody, weight: current ? .semibold : .regular))
                                .foregroundStyle(AppTheme.text)
                                .lineLimit(1)
                            Text(repo.url)
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if switchingRepo == repo.url {
                            ProgressView().controlSize(.small)
                        } else if current {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("repo-\(repo.name)")
                if index < repos.count - 1 { RowDivider().padding(.leading, 16) }
            }
        }
    }

    // MARK: 片源列表

    /// ★2026-11-30 性能修复：片源可能上千，SettingsGroup 内部是普通 VStack，
    ///   打开页面就同步构建全部行 + RowDivider，滚动严重掉帧。
    ///   改用 LazyVStack 惰性构建；卡片外观、标题不变（RowDivider 也省掉以减少视图数）。
    private func siteSection(_ config: ConfigEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("片源（\(config.sites.count)）")
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
                .padding(.leading, 28)
            LazyVStack(spacing: 0) {
                ForEach(config.sites, id: \.id) { site in
                    siteRow(site, config: config)
                }
            }
            .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous).fill(AppTheme.groupedCard))
        }
        .padding(.horizontal, AppTheme.horizontalPadding)
    }

    private func siteRow(_ site: Site, config: ConfigEntry) -> some View {
        let isActive = config.id == store.activeConfigID && site.key == store.activeSiteKey
        return HStack(spacing: 12) {
            Image(systemName: site.isEmby ? "server.rack" : "antenna.radiowaves.left.and.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isActive ? AppTheme.accent : AppTheme.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(isActive ? AppTheme.accentSoft : AppTheme.surfaceRaised))

            Button {
                editing = site
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(site.presentableName)
                            .font(.system(size: AppTheme.fsSubtitle))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)
                        // 能力徽标：不支持的协议优先显示（它比「不搜索」更能说明问题）。
                        if let resolved = SourceCapabilityResolver.resolve(site).reason,
                           resolved == .cspJava || resolved == .jarDex || resolved == .python
                            || resolved == .unsupportedType || resolved == .driverUnresolvable {
                            Text("协议不支持")
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                .foregroundStyle(AppTheme.tertiary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(AppTheme.surfaceRaised))
                        } else {
                            // 健康徽标（只有体检过的源才显示，避免整列都是「未检测」）。
                            let state = SourceHealthStore.shared.state(for: site.key)
                            if state != .unknown {
                                Text(state.label)
                                    .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                    .foregroundStyle(healthColor(state))
                            }
                        }
                        if !site.searchable {
                            Text("不搜索")
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                    }
                    Text(siteSubtitle(site))
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isActive {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(AppTheme.accent)
            }

            Menu {
                Button {
                    editing = site
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button {
                    store.selectSite(site)
                } label: {
                    Label("设为当前片源", systemImage: "checkmark.circle")
                }
                Button {
                    retest([site])
                } label: {
                    Label("重新测试", systemImage: "bolt.horizontal")
                }
                // 被降权的源可以手动解除（用户定稿：不删除，可恢复）。
                if SourceHealthStore.shared.state(for: site.key) == .demoted {
                    Button {
                        SourceHealthStore.shared.reset(key: site.key)
                        dialogs.showToast("已解除置底", icon: "arrow.up.circle")
                    } label: {
                        Label("解除置底", systemImage: "arrow.up.circle")
                    }
                }
                Divider()
                Button(role: .destructive) {
                    confirmDelete(site, config: config)
                } label: {
                    Label("删除片源", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .foregroundStyle(AppTheme.tertiary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func siteSubtitle(_ site: Site) -> String {
        var parts = [site.sourceLabel]
        if let host = URL(string: site.api)?.host, !host.isEmpty {
            parts.append(host)
        } else if !site.unsupported.isEmpty {
            parts.append(site.unsupported)
        }
        // 测速信息：解析名字里的 `[493KB/s|3512ms|中]`，以可读形式放在副标题。
        if let summary = site.label.speedSummary {
            parts.append(summary)
        }
        // 不可运行的源把原因说清楚（不再只有一句「不可用」）。
        let resolved = SourceCapabilityResolver.resolve(site)
        if resolved.capability == .unrunnable, let copy = resolved.copy {
            parts.append(copy.detail)
        }
        return parts.joined(separator: " · ")
    }

    private func healthColor(_ state: HealthState) -> Color {
        switch state {
        case .healthy: return AppTheme.accent
        case .slow, .suspect: return AppTheme.yellow
        case .demoted, .banned: return AppTheme.tertiary
        case .unknown: return AppTheme.tertiary
        }
    }

    /// 手动重新测试：T1 延迟必测，可播的 CMS 源再抽样测一次吞吐。
    /// 跑一轮探测。`onFinish` 在全部结束后回调（右上角按钮用它收起转圈）。
    private func retest(_ sites: [Site], onFinish: (() -> Void)? = nil) {
        guard !sites.isEmpty else { onFinish?(); return }
        // ★2026-11-30：只探测 CMS 源（JSON/XML/JSONLegacy）；JS 源走 JS 引擎代价高、
        //   Emby 有自己的 API，CMS 方式的 ac=list 对它们必然失败并污染健康库。
        let cmsSites = sites.filter { $0.kind == .cmsJSON || $0.kind == .cmsXML }
        let skipped = sites.count - cmsSites.count
        let skippedNote = skipped > 0 ? "（跳过 \(skipped) 个 JS/Emby 源）" : ""
        dialogs.showToast("正在测试 \(cmsSites.count) 个源…\(skippedNote)", icon: "bolt.horizontal")
        Task {
            defer { onFinish?() }
            for site in cmsSites {
                let result = await SourceProbe.shared.probeLatency(site: site)
                if result.ok {
                    SourceHealthStore.shared.recordSuccess(key: site.key, latencyMs: result.latencyMs)
                    // 抽样播放只在 CMS 可播源上做；
                    // 用户开了「仅 Wi-Fi 下测速」时，蜂窝网络只保留 T1 延迟。
                    if SourceCapabilityResolver.resolve(site).playable, !site.isEmby,
                       NetworkMonitor.shared.allowsPlaybackProbe(
                        wifiOnly: store.settings.probeOnWiFiOnly) {
                        let throughput = await SourceProbe.shared.probeThroughput(site: site)
                        if throughput.ok {
                            SourceHealthStore.shared.recordSuccess(key: site.key,
                                                                   throughputKBps: throughput.throughputKBps)
                        }
                    }
                } else {
                    SourceHealthStore.shared.recordFailure(key: site.key,
                                                           failureClass: result.failureClass ?? "net",
                                                           isOnline: NetworkMonitor.shared.isOnline)
                }
            }
            dialogs.showToast("测试完成", icon: "checkmark.circle")
        }
    }

    private func confirmDelete(_ site: Site, config: ConfigEntry) {
        dialogs.confirm(title: "删除片源",
                        message: "将从「\(config.name)」中移除「\(site.presentableName)」。收藏与历史不受影响，下次启动也不会自动恢复。",
                        confirmTitle: "删除") {
            store.removeSite(configID: configID, siteKey: site.key)
        }
    }

    // MARK: 恢复内置源

    /// 右上角按钮的动作：对全部可运行源做一轮探测。
    private func startTest() {
        let sites = testableSites
        guard !sites.isEmpty else {
            dialogs.showAlert(title: "没有可测试的源", message: "当前配置里没有可运行的源。")
            return
        }
        testing = true
        retest(sites) { testing = false }
    }

    /// 多仓配置的维护动作：刷新此仓（测试入口已移到右上角）。
    @ViewBuilder
    private func maintenanceSection(_ config: ConfigEntry) -> some View {
        if let repos = config.repos, repos.count > 1 {
            SettingsGroup(title: "维护",
                          footer: "刷新会用最新抓取结果替换片源；你的重命名与已删除的源会保留。") {
                SettingRow(icon: "arrow.clockwise", title: "刷新当前仓库",
                           subtitle: "重新抓取「\(repoName(config))」并替换源（保留你的改名与删除）") {
                    Task {
                        if let report = await store.refreshActiveRepo(configID: config.id) {
                            if let error = report.errorText {
                                dialogs.showAlert(title: "刷新失败", message: error)
                            } else {
                                dialogs.showToast("已刷新 · \(report.totals.summaryText)",
                                                  icon: "checkmark.circle")
                            }
                        }
                    }
                }
            }
        }
    }

    private func repoName(_ config: ConfigEntry) -> String {
        guard let repos = config.repos, let activeID = config.activeRepoID else { return config.name }
        return repos.first { SourceIdentity.repoID(for: $0.url) == activeID }?.name ?? config.name
    }

    private var restoreSection: some View {
        SettingsGroup(title: "维护", footer: "恢复会按 App 包内的内置源清单重建本配置：已删除的源会回来，改过的名称与接口会被覆盖。") {
            SettingRow(icon: "arrow.counterclockwise", title: "恢复内置源",
                       subtitle: "重新导入随包的内置源清单",
                       tint: AppTheme.accent) {
                dialogs.confirm(title: "恢复内置源",
                                message: "将按 App 包内的清单重建「内置片源」，本配置里改过的名称、接口以及已删除的源都会被覆盖。",
                                confirmTitle: "恢复") {
                    let count = store.restoreBuiltinSources()
                    if count > 0 {
                        dialogs.showToast("已恢复 \(count) 个内置源", icon: "checkmark.circle")
                    } else {
                        dialogs.showAlert(title: "没有可恢复的内置源",
                                          message: "当前安装包里没有内置源清单。公开构建不携带片源，请到「片库 → 设置 → 我的片源」添加你自己的订阅地址。")
                    }
                }
            }
        }
    }

    private var tipSection: some View {
        Text("· 点片源名称可改名称与接口（`key` 不变，收藏/历史/续播不受影响）。\n· 关闭「参与搜索」后该源不再出现在全局搜索里，但仍可浏览与播放。\n· 删除是立即生效且不会被启动流程还原的。")
            .font(.system(size: AppTheme.fsCaption))
            .foregroundStyle(AppTheme.tertiary)
            .lineSpacing(3)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 编辑表单

private struct SiteEditSheet: View {
    var site: Site
    var onSave: (String, String, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var api = ""
    @State private var searchable = true

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    field(label: "名称", placeholder: "片源名称", text: $name)
                    if site.isEmby {
                        Text("Emby 的服务器地址由登录结果生成，手改会失效，因此不提供编辑。")
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(AppTheme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        field(label: "接口地址", placeholder: "https://example.com/api.php/provide/vod",
                              text: $api, urlKeyboard: true)
                    }

                    Toggle(isOn: $searchable) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("参与搜索")
                                .font(.system(size: AppTheme.fsBody))
                                .foregroundStyle(AppTheme.text)
                            Text("关闭后不在全局搜索里出现，仍可浏览与播放")
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                    }
                    .tint(AppTheme.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: AppTheme.radius).fill(AppTheme.surface))

                    Text("片源标识（\(site.key)）不会改变，收藏、历史与续播点都按它关联。")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle("编辑片源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(AppTheme.secondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(name, api, searchable)
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .compatPresentationDetents([.large])
        .onAppear {
            name = site.name
            api = site.api
            searchable = site.searchable
        }
    }

    private func field(label: String, placeholder: String, text: Binding<String>,
                       urlKeyboard: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
            TextField(placeholder, text: text)
                .font(.system(size: AppTheme.fsBody))
                .foregroundStyle(AppTheme.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(urlKeyboard ? .URL : .default)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous).fill(AppTheme.controlBackground))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous).strokeBorder(AppTheme.divider, lineWidth: 0.5))
        }
    }
}
