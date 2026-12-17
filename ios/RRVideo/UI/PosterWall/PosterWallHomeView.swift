import SwiftUI

/// 新版首页（v2，设置里叫「新版首页」）。
///
/// ★2026-12-12 起只有「精选」一页：去掉了类型 / 年代 / 片单切换条，
///   改成一条长页，每行一个独立角度（榜单 / 内容形态 / 题材 / 主题 / 年代 / 地区 / 当季）。
///   行的定义见 `HomeCatalog.rows`。
///
/// 数据来自豆瓣 + TMDB（IMDb 榜单、AniList 动画按设置开关）；
/// 点海报直接进详情：详情页自己等待并展示找源进度。
struct PosterWallHomeView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @State private var libraryRefresh = 0
    // ★与「为你推荐」详情页共用同一个模型（推荐池与排序在那里定义）。
    @ObservedObject private var model = PosterWallModel.shared

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                // ★LazyVStack：精选现在有 20+ 行，普通 VStack 会一次性把每行 20 张海报
                //   全部下发（400+ 张图），既打爆图床也拖慢首屏。惰性容器只建可见行。
                LazyVStack(alignment: .leading, spacing: 18) {
                    featuredContent
                }
                .padding(.vertical, 12)
                .padding(.bottom, 28)
            }
            .refreshable {
                libraryRefresh += 1
                await model.refreshFeatured(settings: store.settings, key: featuredTaskKey)
            }
        }
        .navigationTitle("发现")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    router.push(.tasteProfile)
                } label: {
                    Image(systemName: "sparkles")
                        .foregroundStyle(AppTheme.text)
                }
                .accessibilityLabel("口味设置")
                Button {
                    router.showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(AppTheme.text)
                }
                .accessibilityLabel("搜索")
                .accessibilityIdentifier("home-search")
            }
        }
        // 数据源开关或当季变化时重新取片单。
        .task(id: featuredTaskKey) {
            await model.loadFeatured(settings: store.settings,
                                     watched: store.watchHistory,
                                     key: featuredTaskKey)
        }
        // 「已看过」变化（手动标记 / 播放到 95%）后重贴卡片标记并重算推荐池。
        .onChange(of: store.watchHistory) { _, new in
            model.applyWatched(new, profile: store.settings.tasteProfile)
        }
        .modifier(CatalogTranslationHost(model: model))
    }

    private var featuredTaskKey: String {
        let date = Date()
        let calendar = Calendar.current
        let season = AniListProvider.season(month: calendar.component(.month, from: date))
        let year = calendar.component(.year, from: date)
        return "\(store.settings.posterWallEnabled)|\(store.settings.imdbChartsEnabled)|\(store.settings.aniListEnabled)|\(year)-\(season)|cred:\(TMDBProvider.Credentials.isConfigured)"
    }
    // MARK: - 精选

    private var featuredContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let configID = store.activeConfigID, let site = store.activeSite, site.isPlayableSource {
                let selection = SourceLibraryShelf.Selection(configID: configID, site: site)
                SourceLibraryShelf(selection: selection, refresh: libraryRefresh).id(selection)
            }
            if let hero = model.heroWork {
                heroCard(hero)
            }
            // 「为你推荐」常驻第一行：口味为空时退化成「按热度与评分」的全行混排，
            // 这样第一个栏目永远是用户最想要的「猜你喜欢」，而不是某一张固定榜单。
            if !model.recommendWorks.isEmpty {
                let recommend = model.recommendWorks
                let tuned = !store.settings.tasteProfile.isEmpty
                CatalogRow(playlist: CatalogPlaylist.makeCustom(
                    id: "taste.recommend", title: "为你推荐",
                    subtitle: tuned ? "按你的口味排序" : "近期优先 · 可到「口味设置」调整",
                    source: .douban, items: recommend.count),
                           works: recommend,
                           onSeeAll: { router.push(.recommend) },
                           onSelect: { open($0) },
                           onToggleWatched: { toggleWatched($0) })
            }
            ForEach(model.featuredRows) { playlist in
                let works = model.rows[playlist.id] ?? []
                if let page = model.featuredPages[playlist], !works.isEmpty {
                    CatalogRow(playlist: playlist, works: works,
                               onSeeAll: {
                                   let preview = model.playlistPreview(for: playlist, works: works, page: page)
                                   router.push(.playlist(playlist, preview: preview))
                               },
                               onSelect: { open($0) },
                               onToggleWatched: { toggleWatched($0) })
                }
            }
            // 加载中的占位行：只在这一行还没数据时出现（某一行永久取不到就永远不画，
            // 而不是让整页停在骨架屏）。
            if model.isLoading {
                ForEach(model.featuredRows.filter { model.rows[$0.id] == nil }.prefix(2)) { _ in
                    skeletonRow
                }
            }
        }
    }


    /// 编辑精选：横版卡片（海报左、信息右），高度约 128pt。
    /// ★不做全宽大图：首屏要同时露出「为你推荐 / 片单行」，大图会把它挤到第二屏。
    private func heroCard(_ work: CatalogWork) -> some View {
        Button {
            open(work)
        } label: {
            HStack(spacing: 12) {
                CatalogPosterImage(url: work.poster, alts: work.posterAlternates,
                                   cornerRadius: 8)
                    .frame(width: 80, height: 120)
                VStack(alignment: .leading, spacing: 5) {
                    Text("编辑精选")
                        .font(.system(size: AppTheme.fsBadge, weight: .bold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AppTheme.accentSoft))
                    Text(work.title)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    HStack(spacing: 6) {
                        if let rating = work.rating, rating > 0 {
                            Text("\(work.ratingSource) \(String(format: "%.1f", rating))")
                                .font(.system(size: AppTheme.fsLabel, weight: .semibold))
                                .foregroundStyle(AppTheme.gold)
                            Text("·").foregroundStyle(AppTheme.tertiary)
                        }
                        Text(work.metaLine)
                            .font(.system(size: AppTheme.fsLabel))
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(1)
                    }
                    if !work.genres.isEmpty {
                        Text(work.genres.joined(separator: " / "))
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(AppTheme.tertiary)
                            .lineLimit(1)
                    }
                    Text("在片源中查找 →")
                        .font(.system(size: AppTheme.fsCaption, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                    .fill(AppTheme.surface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.97))
        .padding(.horizontal, 16)
        .accessibilityIdentifier("posterwall-hero")
    }

    /// 单行骨架：标题条 + 4 张占位海报。
    ///
    /// ★海报必须放进横向 ScrollView 并限高：裸 HStack 的固有宽度是 4×108+30，
    ///   在窄屏上会把整个 VStack 撑宽，连导航栏一起被挤出左边缘。
    private var skeletonRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 4).fill(AppTheme.skeleton)
                .frame(width: 120, height: 14)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: AppTheme.posterRadius)
                            .fill(AppTheme.skeleton)
                            .frame(width: 108, height: 162)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollDisabled(true)
            .frame(height: 162)
        }
    }

    // MARK: - 行为

    /// 长按「标记 / 取消已看过」：写进 store，`onChange(of: store.watchHistory)`
    /// 会重贴卡片角标并重建推荐池（已看过的从「为你推荐」里剔除）。
    private func toggleWatched(_ work: CatalogWork) {
        let watched = store.toggleWatched(work)
        let icon = watched ? "checkmark.circle.fill" : "checkmark.circle"
        dialogs.showToast(watched ? "已标记看过" : "已取消标记", icon: icon)
    }

    /// 点海报：直接进目录详情页，由详情页自己搜索可播放源。
    private func open(_ work: CatalogWork) {
        router.push(.catalogDetail(work))
    }
}

private struct SourceLibraryShelf: View {
    struct Selection: Hashable {
        let configID: UUID
        let site: Site
    }

    let selection: Selection
    let refresh: Int
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @State private var movies: [Movie]?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("我的片库").font(.headline)
                        .accessibilityIdentifier("source-library-title")
                    Text(selection.site.presentableName)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("全部", systemImage: "chevron.right") {
                    router.push(.category(CategoryRoute(siteKey: selection.site.key, typeId: "", title: "我的片库")))
                }
                .font(.subheadline)
            }
            .padding(.horizontal, AppTheme.horizontalPadding)

            if let movies, !movies.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(movies) { movie in
                            PosterCard(movie: movie, width: 92) {
                                var selected = movie
                                selected.originConfigID = selection.configID
                                router.push(.detail(selected))
                            }
                            .accessibilityIdentifier("library-poster-\(movie.vodId)")
                        }
                    }
                    .padding(.horizontal, AppTheme.horizontalPadding)
                }
            } else if failed {
                Button("重新加载片库", systemImage: "arrow.clockwise") { retry += 1 }
                    .padding(.horizontal, AppTheme.horizontalPadding)
            } else if movies != nil {
                Text("片库暂无影片")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .padding(.horizontal, AppTheme.horizontalPadding)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 70)
            }
        }
        .task(id: refresh + retry) { await load() }
    }

    private func load() async {
        failed = false
        do {
            let entries: [Movie]
            if let preview = store.takeConnectedPreview(configID: selection.configID, site: selection.site) {
                entries = preview
                RLog.onboarding.info("Library shelf rendered quick preview \(entries.count, privacy: .public), cancelled \(Task.isCancelled, privacy: .public)")
            } else {
                let page = try await store.sourceService.list(site: selection.site, typeID: "", page: 1,
                                                              fresh: refresh > 0 || retry > 0)
                entries = page.list
                RLog.onboarding.info("Library shelf loaded \(page.list.count, privacy: .public) movies")
            }
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            movies = Array(entries.filter { !$0.name.isEmpty && seen.insert($0.id).inserted }.prefix(6))
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
