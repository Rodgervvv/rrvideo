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
                        if config.sites.isEmpty {
                            EmptyStateView(icon: "antenna.radiowaves.left.and.right.slash",
                                           title: "这个配置里没有片源了",
                                           message: isBuiltin ? "可以在下方恢复内置源，或直接删除这个配置。" : "可以返回上一页删除这个配置。")
                        } else {
                            siteSection(config)
                        }
                        if isBuiltin { restoreSection }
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
        .toolbarBackground(AppTheme.background, for: .navigationBar)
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

    // MARK: 片源列表

    private func siteSection(_ config: ConfigEntry) -> some View {
        SettingsGroup(title: "片源（\(config.sites.count)）") {
            ForEach(Array(config.sites.enumerated()), id: \.element.id) { index, site in
                siteRow(site, config: config)
                if index < config.sites.count - 1 { RowDivider() }
            }
        }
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
                        Text(site.displayName)
                            .font(.system(size: AppTheme.fsSubtitle))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)
                        if !site.isPlayableSource {
                            Text("不可用")
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                .foregroundStyle(AppTheme.tertiary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(AppTheme.surfaceRaised))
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
        return parts.joined(separator: " · ")
    }

    private func confirmDelete(_ site: Site, config: ConfigEntry) {
        dialogs.confirm(title: "删除片源",
                        message: "将从「\(config.name)」中移除「\(site.displayName)」。收藏与历史不受影响，下次启动也不会自动恢复。",
                        confirmTitle: "删除") {
            store.removeSite(configID: configID, siteKey: site.key)
        }
    }

    // MARK: 恢复内置源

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
                                          message: "当前安装包里没有 BuiltinSources.json。")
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
        NavigationStack {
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
                    .fontWeight(.semibold)
                    .foregroundStyle(AppTheme.accent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.large])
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
                .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AppTheme.divider, lineWidth: 0.5))
        }
    }
}
