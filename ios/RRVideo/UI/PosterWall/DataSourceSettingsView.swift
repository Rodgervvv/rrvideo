import SwiftUI

/// 「数据源与凭据」：TMDB / Trakt 等外部服务的集中配置页。
///
/// 样式照 `ConfigListView`（片源与配置）：
///   顶部说明卡 → 服务分组（每个服务一行，右侧显示状态）→ 数据源开关分组 → 数据说明卡。
/// 点服务行进入 `CredentialEditorView`（输入 → 验证 → 保存），不再用弹窗。
struct DataSourceSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var router: AppRouter

    @State private var translationCacheCount = 0
    /// 已保存凭据的在线状态：进入页面时各验证一次（只用于展示，不阻塞任何操作）。
    @State private var tmdbCheck: CredentialCheck?
    @State private var traktCheck: CredentialCheck?
    @State private var isVerifying = false

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    intro
                    credentialsSection
                    sourcesSection
                    translationSection
                    explainSection
                }
                .padding(.vertical, 16)
                .padding(.bottom, 30)
            }
        }
        .navigationTitle("数据源与凭据")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .onAppear {
            refreshCacheCount()
            Task { await verifyAll() }
        }
        .onChange(of: store.settings) { _, _ in store.saveSettings() }
    }

    // MARK: - 说明卡

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "network")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                Text("外部数据源")
                    .font(.system(size: AppTheme.fsTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }
            Text("新版首页的片单、海报与评分来自这些服务。凭据只保存在本机 Keychain，不上传、不写入备份。")
                .font(.system(size: AppTheme.fsBody))
                .foregroundStyle(AppTheme.secondary)
                .lineSpacing(3)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous).fill(AppTheme.surface))
        .padding(.horizontal, AppTheme.horizontalPadding)
    }

    // MARK: - 凭据

    private var credentialsSection: some View {
        SettingsGroup(title: "凭据",
                      footer: "点任意一行进入录入页：填好后点「验证」，通过才能保存。TMDB 只需填一个（API Key 或读访问令牌）；Trakt 只需要 Client ID。") {
            SettingRow(icon: "film", title: "TMDB",
                       subtitle: tmdbSubtitle,
                       accessory: .value(tmdbStatusText)) {
                router.push(.credentialEditor(.tmdb))
            }
            RowDivider()
            SettingRow(icon: "chart.bar.fill", title: "Trakt",
                       subtitle: traktSubtitle,
                       accessory: .value(traktStatusText)) {
                router.push(.credentialEditor(.trakt))
            }
        }
    }

    private var tmdbSubtitle: String {
        guard TMDBProvider.Credentials.isConfigured else {
            return "未配置：新版首页的类型 / 年代 / 地区与中文元数据都来自 TMDB"
        }
        switch tmdbCheck {
        case .valid: return "已配置，在线验证通过"
        case .invalid(let message): return "已配置，但验证失败：\(message)"
        case .unreachable(let message): return "已配置，暂时无法验证：\(message)"
        case nil: return "已配置"
        }
    }

    private var tmdbStatusText: String {
        if isVerifying, TMDBProvider.Credentials.isConfigured { return "验证中…" }
        guard TMDBProvider.Credentials.isConfigured else { return "未配置" }
        switch tmdbCheck {
        case .valid: return "已验证"
        case .invalid: return "无效"
        case .unreachable: return "未验证"
        case nil: return "已配置"
        }
    }

    private var traktSubtitle: String {
        guard !store.settings.traktClientId.isEmpty else {
            return "未配置：详情页不显示 Trakt 评分"
        }
        switch traktCheck {
        case .valid: return "已配置，在线验证通过"
        case .invalid(let message): return "已配置，但验证失败：\(message)"
        case .unreachable(let message): return "已配置，暂时无法验证：\(message)"
        case nil: return "已配置"
        }
    }

    private var traktStatusText: String {
        if isVerifying, !store.settings.traktClientId.isEmpty { return "验证中…" }
        guard !store.settings.traktClientId.isEmpty else { return "未配置" }
        switch traktCheck {
        case .valid: return "已验证"
        case .invalid: return "无效"
        case .unreachable: return "未验证"
        case nil: return "已配置"
        }
    }

    // MARK: - 数据源开关

    private var sourcesSection: some View {
        SettingsGroup(title: "数据源",
                      footer: "豆瓣始终启用（中文主源）。IMDb 与 AniList 关闭后，新版首页不出现对应片单。") {
            SettingRow(icon: "leaf", title: "豆瓣",
                       subtitle: "中文片单、榜单、主题与条目详情",
                       accessory: .value("始终启用"))
            RowDivider()
            SettingRow(icon: "globe", title: "IMDb 榜单",
                       subtitle: "Top 250 / 热门电影 / 高分剧集",
                       accessory: .toggle($store.settings.imdbChartsEnabled))
            RowDivider()
            SettingRow(icon: "sparkles.tv", title: "AniList 动画",
                       subtitle: "当季新番与动画目录（只进动画区）",
                       accessory: .toggle($store.settings.aniListEnabled))
        }
    }

    // MARK: - 翻译缓存

    private var translationSection: some View {
        SettingsGroup(title: "翻译",
                      footer: "端侧翻译，文本不出设备。iOS 18 以下没有系统翻译框架，英文标题会保留原文并标「译」。") {
            SettingRow(icon: "character.bubble", title: "翻译缓存",
                       subtitle: "标题与简介的端侧译文，可随时清理",
                       accessory: .value("\(translationCacheCount) 条")) {
                clearTranslationCache()
            }
        }
    }

    // MARK: - 数据说明

    private var explainSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("说明")
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
            Text(explanations)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
                .lineSpacing(3)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous).fill(AppTheme.groupedCard))
        }
        .padding(.horizontal, AppTheme.horizontalPadding)
    }

    private var explanations: String {
        """
        · TMDB：v3 API Key 与 v4 读访问令牌是同一种授权的两种写法，任填其一即可，页面会自动识别。
        · Trakt：公开评分接口只需要 Client ID，不需要 OAuth 授权。
        · 验证失败分两种：401/403 是凭据确实无效；超时或 DNS 失败是网络问题，凭据本身无法判定。
        · 数据来源：豆瓣 · TMDB · IMDb · AniList。IMDb 数据仅限非商业使用。
        """
    }

    // MARK: - 行为

    private func refreshCacheCount() {
        Task {
            let count = await TranslationService.shared.cachedCount()
            await MainActor.run { translationCacheCount = count }
        }
    }

    private func clearTranslationCache() {
        Task {
            await TranslationService.shared.clear()
            await MainActor.run {
                translationCacheCount = 0
                dialogs.showToast("已清除翻译缓存", icon: "checkmark")
            }
        }
    }

    /// 两种凭据各验证一次；网络不可达时如实展示「未验证」，不误判为无效。
    private func verifyAll() async {
        guard !isVerifying else { return }
        isVerifying = true
        if TMDBProvider.Credentials.isConfigured {
            let credential = TMDBProvider.Credentials.credential
            tmdbCheck = await CredentialValidator.tmdb(credential)
        } else {
            tmdbCheck = nil
        }
        if !store.settings.traktClientId.isEmpty {
            traktCheck = await CredentialValidator.trakt(clientID: store.settings.traktClientId)
        } else {
            traktCheck = nil
        }
        isVerifying = false
    }
}
