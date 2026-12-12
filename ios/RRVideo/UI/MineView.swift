import SwiftUI
import UIKit

// MARK: - 我的

struct MineView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    favoritesCard
                    historyCard
                    if store.settings.posterWallEnabled {
                        watchlistCard
                        playlistBookmarkCard
                    }
                    preferenceCard
                    footer
                }
                .padding(.vertical, 16)
                .padding(.bottom, 24)
            }
        }
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
    }

    // MARK: 收藏（大卡片 + 最近几张海报）

    /// ★2026-11-29 用户定稿：收藏与历史各自是一块**大卡片**，直接把最近的内容摊开，
    ///   不再只给一个「N 部影片」的入口；同时去掉「本地用户 / 当前配置」那一行。
    private var favoritesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(icon: "heart.fill", title: "收藏",
                       count: store.favoriteCount, tint: AppTheme.red) {
                router.push(.favorites)
            }
            if store.favorites.isEmpty {
                emptyHint("在详情页点心形按钮收藏，会出现在这里")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(store.favorites.prefix(10)) { saved in
                            PosterCard(movie: saved.movie, width: 112) {
                                router.push(.detail(saved.movie))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollClipDisabled()
            }
        }
        .padding(.vertical, 16)
        .background(cardBackground)
        .padding(.horizontal, 16)
    }

    // MARK: 历史（大卡片 + 最近几条带进度）

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(icon: "clock.fill", title: "观看历史",
                       count: store.historyCount, tint: AppTheme.blue) {
                router.push(.history)
            }
            if store.history.isEmpty {
                emptyHint("开始播放后会自动记录进度")
            } else {
                VStack(spacing: 0) {
                    let recent = Array(store.history.prefix(5))
                    ForEach(Array(recent.enumerated()), id: \.element.id) { index, item in
                        Button {
                            router.push(.detail(item.movie))
                        } label: {
                            historyRow(item)
                        }
                        .buttonStyle(.plain)
                        if index < recent.count - 1 { RowDivider().padding(.leading, 16) }
                    }
                }
            }
        }
        .padding(.vertical, 16)
        .background(cardBackground)
        .padding(.horizontal, 16)
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        HStack(spacing: 12) {
            PosterImage(urlString: item.movie.pic, movie: item.movie)
                .frame(width: 60, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.radiusBadge, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(item.movie.name)
                    .font(.system(size: AppTheme.fsSubtitle))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Text(historyLine(item))
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(1)
                progressBar(item)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    /// 「第 3 集 · 已看 12:34」：集名优先，没有就用集号。
    private func historyLine(_ item: HistoryItem) -> String {
        let episode = item.episodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let episodeText = episode.isEmpty ? "第 \(item.episodeIndex + 1) 集" : episode
        let position = TitleMeta.durationText(max(0, item.positionMs / 1000))
        return "\(episodeText) · 已看 \(position)"
    }

    @ViewBuilder
    private func progressBar(_ item: HistoryItem) -> some View {
        if item.durationMs > 0, item.positionMs > 0 {
            let ratio = min(1, max(0, item.positionMs / item.durationMs))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(AppTheme.surfaceRaised)
                    Capsule().fill(AppTheme.accent.opacity(0.85))
                        .frame(width: max(3, geo.size.width * ratio))
                }
            }
            .frame(height: 3)
            .padding(.top, 1)
        }
    }

    // MARK: 偏好与推荐

    private var preferenceCard: some View {
        Group {
            if store.settings.posterWallEnabled {
                SettingsGroup(title: "偏好与推荐",
                              footer: "按媒体站的分类挑喜欢的（电影/剧集、题材、年代、地区），海报墙会按这些排序推荐。") {
                    SettingRow(icon: "sparkles", title: "口味设置",
                               subtitle: store.settings.tasteProfile.summary,
                               accessory: .value(store.settings.tasteProfile.isEmpty ? "未设置" : "已设置")) {
                        router.push(.tasteProfile)
                    }
                }
            } else {
                SettingsGroup(title: "偏好与推荐",
                              footer: "按内容类型（喜剧片、爱情剧…）挑喜欢的，首页横幅会优先推荐。") {
                    SettingRow(icon: "sparkles", title: "我想看的类型",
                               subtitle: preferenceSummary,
                               accessory: .value(store.settings.preferredGenres.isEmpty
                                                  ? "未设置" : "\(store.settings.preferredGenres.count) 项")) {
                        router.push(.preferences)
                    }
                }
            }
        }
    }

    /// 想看：目录条目（不一定可播）的本地清单。
    private var watchlistCard: some View {
        SettingsGroup(title: "想看",
                      footer: "在找片源时没有命中的条目可以加到这里；点重新查找。") {
            if store.watchlist.isEmpty {
                SettingRow(icon: "bookmark", title: "还没有想看的内容",
                           subtitle: "找片源没有命中时，可以点「收藏到想看」")
            } else {
                ForEach(Array(store.watchlist.prefix(6).enumerated()), id: \.element.id) { index, item in
                    Button {
                        router.push(.watchlist)
                    } label: {
                        HStack(spacing: 12) {
                            PosterImage(urlString: item.work.poster, cornerRadius: 6)
                                .frame(width: 38, height: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.work.title)
                                    .font(.system(size: AppTheme.fsSubtitle))
                                    .foregroundStyle(AppTheme.text)
                                    .lineLimit(1)
                                Text(item.work.metaLine)
                                    .font(.system(size: AppTheme.fsCaption))
                                    .foregroundStyle(AppTheme.tertiary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < min(5, store.watchlist.count - 1) { RowDivider() }
                }
                if store.watchlist.count > 6 {
                    RowDivider()
                    SettingRow(icon: "list.bullet", title: "查看全部 \(store.watchlist.count) 部") {
                        router.push(.watchlist)
                    }
                }
            }
        }
    }

    private var playlistBookmarkCard: some View {
        SettingsGroup(title: "收藏片单",
                      footer: "在片单详情页点心形收藏；v1 只支持收藏，不支持自建片单。") {
            if store.playlistBookmarks.isEmpty {
                SettingRow(icon: "rectangle.stack", title: "还没有收藏片单",
                           subtitle: "片单详情页右上角可以收藏")
            } else {
                ForEach(Array(store.playlistBookmarks.prefix(5).enumerated()), id: \.element.id) { index, item in
                    SettingRow(icon: "rectangle.stack.fill", title: item.playlist.title,
                               subtitle: item.playlist.subtitle,
                               accessory: .value("查看")) {
                        router.push(.playlist(item.playlist))
                    }
                    if index < min(4, store.playlistBookmarks.count - 1) { RowDivider() }
                }
            }
        }
    }

    private var preferenceSummary: String {
        let genres = store.settings.preferredGenres
        if genres.isEmpty { return "尚未设置，首页按热度与新鲜度推荐" }
        if genres.count <= 3 { return genres.joined(separator: "、") }
        return "\(genres.prefix(3).joined(separator: "、")) 等 \(genres.count) 类"
    }

    // MARK: 通用

    private func cardHeader(icon: String, title: String, count: Int, tint: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint.opacity(0.14)))
                Text(title)
                    .font(.system(size: AppTheme.fsTitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                Text("\(count)")
                    .font(.system(size: AppTheme.fsLabel, weight: .medium))
                    .foregroundStyle(AppTheme.tertiary)
                Spacer(minLength: 6)
                if count > 0 {
                    HStack(spacing: 2) {
                        Text("全部")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: AppTheme.fsCaption))
            .foregroundStyle(AppTheme.tertiary)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
            .fill(AppTheme.surface)
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Text("RR影视 · iOS")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
            Text("数据仅保存在本机")
                .font(.system(size: AppTheme.fsBadge))
                .foregroundStyle(AppTheme.tertiary.opacity(0.7))
        }
        .padding(.top, 4)
    }
}

// MARK: - 收藏 / 历史

enum MyListMode {
    case favorites
    case history

    var title: String {
        switch self {
        case .favorites: return "我的收藏"
        case .history: return "观看历史"
        }
    }
}

struct MyListView: View {
    var mode: MyListMode
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @State private var managing = false

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            if items.isEmpty {
                EmptyStateView(icon: mode == .favorites ? "heart" : "clock",
                               title: mode == .favorites ? "还没有收藏" : "还没有观看记录",
                               message: mode == .favorites ? "在详情页点心形按钮即可收藏" : "开始播放后会自动记录进度")
            } else {
                ScrollView(showsIndicators: false) {
                    if mode == .favorites {
                        favoritesGrid
                    } else {
                        historyList
                    }
                }
            }
        }
        .navigationTitle(mode.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !items.isEmpty {
                    Button(managing ? "完成" : "管理") {
                        withAnimation(.easeOut(duration: 0.18)) { managing.toggle() }
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
        }
    }

    private var items: [Movie] {
        switch mode {
        case .favorites: return store.favorites.map(\.movie)
        case .history: return store.history.map(\.movie)
        }
    }

    private var favoritesGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)], spacing: 16) {
            ForEach(store.favorites) { saved in
                ZStack(alignment: .topTrailing) {
                    PosterCard(movie: saved.movie, width: 112) {
                        router.push(.detail(saved.movie))
                    }
                    if managing {
                        Button {
                            withAnimation { store.toggleFavorite(saved.movie) }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.white, AppTheme.red)
                        }
                        .padding(4)
                    }
                }
            }
        }
        .padding(16)
    }

    private var historyList: some View {
        LazyVStack(spacing: 0) {
            ForEach(store.history) { item in
                Button {
                    router.push(.detail(item.movie))
                } label: {
                    HStack(spacing: 12) {
                        PosterImage(urlString: item.movie.pic, movie: item.movie)
                            .frame(width: 64, height: 90)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.movie.name)
                                .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                                .foregroundStyle(AppTheme.text)
                                .lineLimit(1)
                            Text(item.episodeName.isEmpty ? "第 \(item.episodeIndex + 1) 集" : item.episodeName)
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.secondary)
                                .lineLimit(1)
                            if item.durationMs > 0 {
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(AppTheme.surfaceRaised)
                                        Capsule().fill(AppTheme.accent)
                                            .frame(width: geo.size.width * min(1, max(0, item.positionMs / item.durationMs)))
                                    }
                                }
                                .frame(height: 3)
                                .padding(.top, 2)
                            }
                            Text(historyProgressText(item))
                                .font(.system(size: AppTheme.fsBadge, weight: .medium))
                                .foregroundStyle(AppTheme.accent)
                            Text(Self.relative(item.updatedAt))
                                .font(.system(size: AppTheme.fsBadge))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                        Spacer(minLength: 6)
                        if managing {
                            Button {
                                withAnimation { store.removeHistory(item) }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 15))
                                    .foregroundStyle(AppTheme.red)
                                    .frame(width: 38, height: 38)
                                    .modifier(GlassCircleChrome())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Image(systemName: "play.circle")
                                .font(.system(size: 22, weight: .light))
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                RowDivider().padding(.leading, 92)
            }
        }
        .padding(.top, 8)
    }

    /// 历史记录显示「已看到第几集，mm:ss」；不再显示百分比。
    private func historyProgressText(_ item: HistoryItem) -> String {
        let seconds = max(0, item.positionMs / 1000)
        let positionText = TitleMeta.durationText(seconds)
        let episode = item.episodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let episodeText = episode.isEmpty ? "第 \(item.episodeIndex + 1) 集" : episode
        return "已看到\(episodeText)，\(positionText)"
    }

    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    // ★2026-11-29 用户定稿（三十八改）：按用途与使用路径重新归类 ——
                    //   内容与推荐 / 播放偏好 / 片源 / 数据与其它；播放中的实时开关统一在播放器面板。
                    SettingsGroup(title: "内容与推荐",
                                  footer: "海报墙：豆瓣 + TMDB 双主源，IMDb 补榜单、AniList 补动画；偏好类型在「我的 → 偏好与推荐」里设置。") {
                        SettingRow(icon: "square.stack.3d.up", title: "新版首页",
                                   accessory: .toggle($store.settings.posterWallEnabled))
                        RowDivider()
                        SettingRow(icon: "key.fill", title: "TMDB 读访问令牌 / Key",
                                   subtitle: TMDBProvider.Credentials.isConfigured
                                    ? "已配置，用于类型 / 年代 / 地区与中文元数据"
                                    : "未配置，海报墙将没有 TMDB 数据",
                                   accessory: .value(TMDBProvider.Credentials.isConfigured ? "已配置" : "未配置")) {
                            editTMDBToken()
                        }
                        RowDivider()
                        SettingRow(icon: "globe", title: "IMDb 榜单",
                                   subtitle: "Top 250 / 热门电影 / 高分剧集",
                                   accessory: .toggle($store.settings.imdbChartsEnabled))
                        RowDivider()
                        SettingRow(icon: "sparkles.tv", title: "AniList 动画",
                                   subtitle: "当季新番与动画目录（只进动画区）",
                                   accessory: .toggle($store.settings.aniListEnabled))
                        RowDivider()
                        SettingRow(icon: "character.bubble", title: "翻译缓存",
                                   subtitle: "标题与简介的端侧译文，可随时清理",
                                   accessory: .value("\(translationCacheCount) 条")) {
                            clearTranslationCache()
                        }
                        RowDivider()
                        SettingRow(icon: "chart.bar.fill", title: "Trakt Client ID",
                                   subtitle: store.settings.traktClientId.isEmpty
                                    ? "未设置，详情页不显示 Trakt 评分"
                                    : "已设置，仅用于读取公开评分",
                                   accessory: .value(store.settings.traktClientId.isEmpty ? "未设置" : "已启用")) {
                            editTrakt()
                        }
                    }

                    SettingsGroup(title: "播放",
                                  footer: "连播、续播、跳过广告、常亮与常驻时间电量都在播放器右上角的设置面板里，播放中可实时调整。") {
                        SettingRow(icon: "play.rectangle", title: "播放偏好",
                                   subtitle: "默认倍速、进入详情自动播放与画面") {
                            router.push(.playbackSettings)
                        }
                    }

                    SettingsGroup(title: "片源") {
                        SettingRow(icon: "antenna.radiowaves.left.and.right", title: "片源与配置",
                                   subtitle: "\(store.configs.count) 个配置 · \(store.playableSites.count) 个可用源") {
                            router.push(.configs)
                        }
                        RowDivider()
                        SettingRow(icon: "list.number", title: "搜索源数量",
                                   subtitle: "一次最多并发检索的源",
                                   accessory: .value("\(store.settings.searchSiteLimit) 个")) {
                            editSearchSiteLimit()
                        }
                        RowDivider()
                        SettingRow(icon: "arrow.triangle.2.circlepath", title: "并发检索数",
                                   subtitle: "全局同时在飞的源请求上限",
                                   accessory: .value("\(store.settings.searchConcurrency)")) {
                            editSearchConcurrency()
                        }
                    }
                    SettingsGroup(title: "数据与其它") {
                        SettingRow(icon: "externaldrive", title: "数据管理",
                                   subtitle: "备份、迁移与清理") {
                            router.push(.dataSettings)
                        }
                        RowDivider()
                        SettingRow(icon: "waveform.path.ecg", title: "诊断") {
                            router.push(.diagnostics)
                        }
                        RowDivider()
                        SettingRow(icon: "info.circle", title: "关于 RR影视") {
                            router.push(.about)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .onChange(of: store.settings) { _, _ in store.saveSettings() }
        .onAppear { refreshTranslationCacheCount() }
    }

    private func editTrakt() {
        dialogs.showPrompt(
            title: "Trakt Client ID",
            message: "在 trakt.tv 的 API 应用页注册一个应用即可拿到 Client ID。留空表示不使用 Trakt 评分。",
            placeholder: "例如 0123abc…",
            initial: store.settings.traktClientId,
            confirmTitle: "保存"
        ) { value in
            store.settings.traktClientId = value
            store.saveSettings()
            dialogs.showToast(value.isEmpty ? "已清除 Trakt 凭据" : "Trakt 评分已启用",
                              icon: value.isEmpty ? nil : "checkmark")
        }
    }

    @State private var translationCacheCount = 0

    private func refreshTranslationCacheCount() {
        Task {
            let count = await TranslationService.shared.cachedCount()
            translationCacheCount = count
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

    private func editTMDBToken() {
        dialogs.showPrompt(
            title: "TMDB 读访问令牌 / Key",
            message: "填 v4 读访问令牌（推荐）或 v3 API Key。只保存在本机 Keychain，不写入备份。",
            placeholder: "粘贴令牌",
            initial: TMDBProvider.Credentials.accessToken.isEmpty
                ? TMDBProvider.Credentials.apiKey
                : TMDBProvider.Credentials.accessToken,
            confirmTitle: "保存"
        ) { value in
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            KeychainStore.delete(key: TMDBProvider.Credentials.tokenKey)
            KeychainStore.delete(key: TMDBProvider.Credentials.apiKeyKey)
            if !text.isEmpty {
                // v4 读访问令牌通常是 JWT（两段点），v3 Key 是 32 位十六进制。
                if text.contains(".") {
                    KeychainStore.save(text, key: TMDBProvider.Credentials.tokenKey)
                } else {
                    KeychainStore.save(text, key: TMDBProvider.Credentials.apiKeyKey)
                }
            }
            dialogs.showToast(text.isEmpty ? "已清除 TMDB 凭据" : "TMDB 凭据已保存",
                              icon: text.isEmpty ? nil : "checkmark")
        }
    }

    private func editSearchSiteLimit() {
        dialogs.showPrompt(
            title: "搜索源数量",
            message: "一次搜索最多并发检索多少个源（1–40）。源很多时调小可以省流量、更快出结果。",
            placeholder: "例如 12",
            initial: "\(store.settings.searchSiteLimit)",
            confirmTitle: "保存"
        ) { value in
            let number = max(1, min(40, Int(value) ?? store.settings.searchSiteLimit))
            store.settings.searchSiteLimit = number
            store.saveSettings()
            dialogs.showToast("搜索源数量：\(number)", icon: "checkmark")
        }
    }

    private func editSearchConcurrency() {
        dialogs.showPrompt(
            title: "并发检索数",
            message: "全局同时在飞的源请求上限（2–16）。调低更省流量，调高搜索更快但更容易被源站限流。",
            placeholder: "例如 8",
            initial: "\(store.settings.searchConcurrency)",
            confirmTitle: "保存"
        ) { value in
            let number = max(2, min(16, Int(value) ?? store.settings.searchConcurrency))
            store.settings.searchConcurrency = number
            store.saveSettings()
            Task { await SourceScheduler.shared.setLimit(number) }
            dialogs.showToast("并发检索数：\(number)", icon: "checkmark")
        }
    }
}

struct PlaybackSettingsView: View {
    @EnvironmentObject private var store: AppStore

    private let rateOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    // ★2026-11-29 三十八改：连播/续播/跳过广告/常亮/常驻状态已收进播放器面板，
                    //   这里只保留「起播前」才需要定的偏好，避免同一个开关多处出现。
                    SettingsGroup(title: "起播") {
                        SettingRow(icon: "speedometer", title: "默认倍速",
                                   subtitle: "新开播放时使用的初始倍速",
                                   accessory: .custom(AnyView(ratePicker)))
                        RowDivider()
                        SettingRow(icon: "rectangle.on.rectangle", title: "进入详情自动播放",
                                   subtitle: "打开详情页后自动开始播放",
                                   accessory: .toggle($store.settings.autoPlayOnDetail))
                    }

                    SettingsGroup(title: "画面") {
                        SettingRow(icon: "photo", title: "高清海报", subtitle: "使用高清封面，流量更大",
                                   accessory: .toggle($store.settings.hdPoster))
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("播放偏好")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .onChange(of: store.settings) { _, _ in store.saveSettings() }
    }

    private func rateLabel(_ rate: Float) -> String {
        // ★格式必须用 %g（6 位有效数字）。原来写的是 %.2g，1.25 会被截成「1.2×」——
        //   菜单里明明选的是 1.25 倍，显示却像 1.2 倍（2026-11-26 截图核对时发现）。
        rate == 1.0 ? "1.0×（正常）" : String(format: "%g×", rate)
    }

    /// 行尾的菜单式 Picker：点一下从底部弹出选项，选完自动收起 —— iOS 设置页的标准形态。
    private var ratePicker: some View {
        Picker("播放速度", selection: $store.settings.preferredRate) {
            ForEach(rateOptions, id: \.self) { rate in
                Text(rateLabel(rate)).tag(rate)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .tint(AppTheme.secondary)
    }

}

struct DataSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @State private var cacheSize = "计算中…"
    @State private var showExportOptions = false
    @State private var shareItem: ShareItem?
    @State private var showImporter = false
    @State private var pendingImport: Data?

    private struct ShareItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    SettingsGroup(title: "本机数据") {
                        SettingRow(icon: "heart", title: "收藏", accessory: .value("\(store.favoriteCount) 部"))
                        RowDivider()
                        SettingRow(icon: "clock", title: "观看历史", accessory: .value("\(store.historyCount) 条"))
                        RowDivider()
                        SettingRow(icon: "photo.stack", title: "海报缓存", accessory: .value(cacheSize))
                    }

                    SettingsGroup(title: "备份与迁移",
                                  footer: "备份包含片源配置、收藏、历史、续播位置与全部设置。不含凭据的备份恢复后需要重新登录 Emby。") {
                        SettingRow(icon: "square.and.arrow.up", title: "导出备份") {
                            showExportOptions = true
                        }
                        RowDivider()
                        SettingRow(icon: "square.and.arrow.down", title: "导入备份") {
                            showImporter = true
                        }
                    }

                    SettingsGroup(title: "清理") {
                        SettingRow(icon: "trash", title: "清空海报缓存", tint: AppTheme.text) {
                            PosterStore.shared.clear()
                            refreshSize()
                            dialogs.showToast("海报缓存已清空", icon: "checkmark")
                        }
                        RowDivider()
                        SettingRow(icon: "heart.slash", title: "清空收藏", tint: AppTheme.red) {
                            dialogs.confirm(title: "清空收藏", message: "将删除全部 \(store.favoriteCount) 部收藏，无法恢复。") {
                                store.clearFavorites()
                                dialogs.showToast("收藏已清空")
                            }
                        }
                        RowDivider()
                        SettingRow(icon: "clock.badge.xmark", title: "清空观看历史", tint: AppTheme.red) {
                            dialogs.confirm(title: "清空历史", message: "观看历史与续播位置将一并删除。") {
                                store.clearHistory()
                                dialogs.showToast("历史已清空")
                            }
                        }
                    }

                    SettingsGroup(title: "危险操作", footer: "重置会删除所有配置、收藏、历史与设置。") {
                        SettingRow(icon: "arrow.counterclockwise", title: "重置全部数据", tint: AppTheme.red) {
                            dialogs.confirm(title: "重置全部数据",
                                            message: "所有配置、Emby 登录、收藏、历史和设置都会被删除，且无法恢复。",
                                            confirmTitle: "重置") {
                                store.deleteAllLocalData()
                                PosterStore.shared.clear()
                                dialogs.showToast("已恢复初始状态")
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("数据管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .task { refreshSize() }
        .confirmationDialog("导出备份", isPresented: $showExportOptions, titleVisibility: .visible) {
            Button("包含登录凭据") { exportBackup(includeCredentials: true) }
            Button("不含登录凭据") { exportBackup(includeCredentials: false) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("包含凭据的备份文件里有 Emby 的账号密码，请勿分享给他人。")
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
        .alert("确认导入", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        )) {
            Button("取消", role: .cancel) { pendingImport = nil }
            Button("覆盖导入", role: .destructive) { applyImport() }
        } message: {
            Text("导入会覆盖当前的片源配置、收藏、历史与设置，且无法撤销。")
        }
    }

    private func exportBackup(includeCredentials: Bool) {
        do {
            let data = try store.exportBackup(includeCredentials: includeCredentials)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmm"
            let name = "RR影视备份-\(formatter.string(from: Date()))\(includeCredentials ? "-含凭据" : "").json"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            shareItem = ShareItem(url: url)
        } catch {
            dialogs.showToast("导出失败：\(error.localizedDescription)", icon: "exclamationmark.triangle")
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            // 文件选择器给的 URL 在安全作用域外，必须先申请访问权限
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                pendingImport = try Data(contentsOf: url)
            } catch {
                dialogs.showToast("读取失败：\(error.localizedDescription)", icon: "exclamationmark.triangle")
            }
        case .failure(let error):
            dialogs.showToast("导入失败：\(error.localizedDescription)", icon: "exclamationmark.triangle")
        }
    }

    private func applyImport() {
        guard let data = pendingImport else { return }
        pendingImport = nil
        do {
            let summary = try store.importBackup(data)
            refreshSize()
            var text = "已导入 \(summary.configs) 个配置 / \(summary.favorites) 部收藏"
            if !summary.includesCredentials, store.playableSites.contains(where: \.isEmby) {
                text += "，Emby 需重新登录"
            }
            dialogs.showToast(text, icon: "checkmark")
        } catch {
            dialogs.showToast("导入失败：\(error.localizedDescription)", icon: "exclamationmark.triangle")
        }
    }

    private func refreshSize() {
        Task.detached {
            let bytes = PosterStore.shared.diskUsage()
            let text = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            await MainActor.run { cacheSize = text }
        }
    }
}

/// 系统分享面板（导出备份用）。
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct DiagnosticsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter
    @State private var cacheSize = "—"
    @State private var jsStatus = "自检"
    @State private var jsRunning = false

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    SettingsGroup(title: "运行状态") {
                        infoRow("应用版本", AppInfo.version)
                        RowDivider()
                        infoRow("当前片源", store.activeSite?.presentableName ?? "未选择")
                        RowDivider()
                        infoRow("片源类型", store.activeSite?.sourceLabel ?? "—")
                        RowDivider()
                        infoRow("配置数量", "\(store.configs.count)")
                        RowDivider()
                        infoRow("可用片源", "\(store.playableSites.count)")
                        RowDivider()
                        infoRow("海报缓存", cacheSize)
                        RowDivider()
                        infoRow("广告过滤代理", proxyStatus)
                        RowDivider()
                        infoRow("最近错误", store.lastError ?? "无")
                    }

                    if let error = store.lastError, !error.isEmpty {
                        SettingsGroup(title: "恢复建议") {
                            Text("先尝试切换片源或检查网络；若为 Emby，请确认服务器地址可达、账号未过期。原始错误：\(error)")
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.secondary)
                                .padding(14)
                        }
                    }

                    SettingsGroup(title: "工具") {
                        SettingRow(icon: "doc.on.doc", title: "复制诊断信息") {
                            UIPasteboard.general.string = diagnosticsText
                            dialogs.showToast("已复制到剪贴板", icon: "doc.on.doc")
                        }
                        RowDivider()
                        SettingRow(icon: "checkmark.shield", title: "QuickJS 引擎自检",
                                   subtitle: "type3 JS 源的运行环境",
                                   accessory: .value(jsStatus)) {
                            runJSSelfTest()
                        }
                    }
                }
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("诊断")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .task {
            let bytes = await Task.detached { PosterStore.shared.diskUsage() }.value
            cacheSize = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
    }

    /// 引擎自检在串行 JS 队列上跑（同步阻塞），必须离开主线程。
    private func runJSSelfTest() {
        guard !jsRunning else { return }
        jsRunning = true
        jsStatus = "运行中…"
        Task.detached(priority: .userInitiated) {
            let result = JSEngine.shared.selfTest()
            await MainActor.run {
                jsRunning = false
                if result.ok {
                    jsStatus = "通过"
                    dialogs.showAlert(title: "QuickJS 引擎正常",
                                      message: "耗时 \(result.elapsedMs)ms\n\(result.value)")
                } else {
                    jsStatus = "失败"
                    dialogs.showAlert(title: "QuickJS 引擎异常", message: result.error)
                }
            }
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: AppTheme.fsSubtitle)).foregroundStyle(AppTheme.text)
            Spacer()
            Text(value)
                .font(.system(size: AppTheme.fsBody))
                .foregroundStyle(AppTheme.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var proxyStatus: String {        guard store.settings.skipAd else { return "已关闭" }
        let stats = HLSAdProxy.shared.snapshotStats()
        let port = HLSAdProxy.shared.currentPort
        if port == 0 { return "未启动（走兜底跳过）" }
        var text = "127.0.0.1:\(port) · 清单 \(stats.playlists)"
        if stats.filteredPlaylists > 0 {
            text += " · 过滤 \(stats.filteredPlaylists) · 剔除 \(stats.removedSegments) 段"
        }
        if !stats.lastAbort.isEmpty {
            text += " · 最近放弃(\(stats.lastAbort))"
        }
        return text
    }

    private var diagnosticsText: String {
        """
        RR影视 iOS \(AppInfo.version) (\(AppInfo.build))
        设备: \(UIDevice.current.model) / iOS \(UIDevice.current.systemVersion)
        配置数: \(store.configs.count) 可用源: \(store.playableSites.count)
        当前源: \(store.activeSite?.name ?? "无") [\(store.activeSite?.sourceLabel ?? "-")] \(store.activeSite?.api ?? "")
        收藏: \(store.favoriteCount) 历史: \(store.historyCount)
        最近错误: \(store.lastError ?? "无")
        """
    }
}

struct AboutView: View {
    @EnvironmentObject private var dialogs: DialogCenter

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: AppTheme.radiusPanel + 6, style: .continuous)
                                .fill(LinearGradient(colors: [AppTheme.accent, AppTheme.accent.opacity(0.65)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 78, height: 78)
                            Text("RR")
                                .font(.system(size: 30, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        Text("RR影视")
                            .font(.system(size: AppTheme.fsHeadline, weight: .bold))
                            .foregroundStyle(AppTheme.text)
                        Text("版本 \(AppInfo.version) (\(AppInfo.build))")
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(AppTheme.tertiary)
                    }
                    .padding(.top, 20)

                    SettingsGroup {
                        Text("""
                        RR影视是一个本地优先的影视聚合客户端。所有配置、收藏、观看记录仅保存在本机，不上传任何服务器。

                        本应用不提供、不托管任何影视内容。片源来自用户自行添加的配置，请在遵守当地法律与版权规定的前提下使用。

                        播放内核：系统 AVPlayer + MobileVLCKit（LGPLv2.1）。Emby 播放地址由服务器返回，客户端不做转码。
                        """)
                        .font(.system(size: AppTheme.fsBody))
                        .foregroundStyle(AppTheme.secondary)
                        .lineSpacing(5)
                        .padding(16)
                    }

                    SettingsGroup(title: "声明") {
                        SettingRow(icon: "hand.raised", title: "仅限私人学习使用",
                                   subtitle: "请勿传播配置或用于商业用途", accessory: .none)
                        RowDivider()
                        SettingRow(icon: "lock.shield", title: "数据不出本机", accessory: .none)
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }
}
