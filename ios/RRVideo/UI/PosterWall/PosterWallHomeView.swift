import SwiftUI

/// 新版首页（v2，设置里叫「新版首页」）：精选 / 类型 / 年代 / 片单。
///
/// 数据来自豆瓣 + TMDB（IMDb 榜单、AniList 动画按设置开关）；
/// 点海报时先走半屏找片源，解析缓存命中则直接进详情。
struct PosterWallHomeView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @StateObject private var model = PosterWallModel()

    @State private var resolveWork: CatalogWork?

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    ModeStrip(items: PosterWallModel.Mode.allCases,
                               title: { $0.title },
                               selection: model.mode) { mode in
                        model.mode = mode
                        Task { await reloadMode() }
                    }
                    switch model.mode {
                    case .featured:
                        featuredContent
                    case .genre:
                        genreContent
                    case .era:
                        eraContent
                    case .playlist:
                        playlistContent
                    }
                }
                .padding(.vertical, 12)
                .padding(.bottom, 28)
            }
            .refreshable { await refresh() }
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
        // ★首屏也要跟着设置变：数据源开关 / 口味变化后重新取，而不是等冷启动。
        .task(id: featuredTaskKey) {
            await model.loadFeatured(settings: store.settings)
        }
        .modifier(CatalogTranslationHost(model: model))
        .sheet(item: $resolveWork) { work in
            ResolveSheet(work: work)
        }
    }

    private var featuredTaskKey: String {
        "\(store.settings.posterWallEnabled)|\(store.settings.imdbChartsEnabled)|\(store.settings.aniListEnabled)|\(store.settings.tasteProfile.genres.joined(separator: ","))|\(store.settings.tasteProfile.blockedGenres.joined(separator: ","))"
    }

    // MARK: - 精选

    private var featuredContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let hero = model.heroWork {
                heroCard(hero)
            }
            if !store.settings.tasteProfile.isEmpty, let recommend = recommendWorks {
                row(title: "为你推荐",
                    subtitle: "按你的口味排序",
                    works: recommend,
                    onSeeAll: { router.push(.posterGrid(.recommend(kind: recommendKind,
                                                                  genres: store.settings.tasteProfile.genres,
                                                                  regions: store.settings.tasteProfile.regions))) })
            }
            ForEach(model.featuredRows) { playlist in
                let works = (model.rows[playlist.id] ?? []).filter { $0.id != model.heroWork?.id }
                if !works.isEmpty {
                    CatalogRow(playlist: playlist, works: works,
                               onSeeAll: { router.push(.playlist(playlist)) },
                               onSelect: { open($0) })
                }
            }
            if model.isLoading && model.rows.isEmpty {
                skeletonRows
            }
        }
    }

    /// 「为你推荐 → 全部」的网格范围：口味里只选了一种内容形态就按它取，否则跨形态。
    private var recommendKind: CatalogKind? {
        let kinds = store.settings.tasteProfile.media.compactMap { CatalogTaxonomy.kind(named: $0)?.kind }
        return kinds.count == 1 ? kinds[0] : nil
    }

    private var recommendWorks: [CatalogWork]? {
        let all = model.rows.values.flatMap { $0 }
        let sorted = model.applyTaste(all, profile: store.settings.tasteProfile)
        let unique = Array(sorted.prefix(20))
        return unique.isEmpty ? nil : unique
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

    private func row(title: String, subtitle: String, works: [CatalogWork],
                     onSeeAll: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: title, subtitle: subtitle, trailing: "全部", action: onSeeAll)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(works) { work in
                        CatalogPosterCard(work: work, width: 108) { open(work) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    // MARK: - 类型

    private var genreContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            StringChipStrip(options: CatalogTaxonomy.kinds.map(\.name),
                            selection: kindOptionName,
                            allowsAll: false) { name in
                if let option = CatalogTaxonomy.kinds.first(where: { $0.name == name }),
                   let kind = option.kind {
                    model.selectedKind = kind
                    Task { await reloadMode() }
                }
            }
            StringChipStrip(options: CatalogTaxonomy.genres.map(\.name),
                            selection: model.selectedGenre,
                            allowsAll: true) { genre in
                model.selectedGenre = genre
                Task { await reloadMode() }
            }
            StringChipStrip(options: ["口碑", "热门", "最新"],
                            selection: sortName,
                            allowsAll: false) { name in
                model.sort = name == "热门" ? "U" : (name == "最新" ? "latest" : "S")
                Task { await reloadMode() }
            }
            gridContent
        }
    }

    private var kindOptionName: String {
        CatalogTaxonomy.kinds.first { $0.kind == model.selectedKind }?.name ?? "电影"
    }

    private var sortName: String {
        switch model.sort {
        case "U": return "热门"
        case "latest": return "最新"
        default: return "口碑"
        }
    }

    // MARK: - 年代

    private var eraContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            StringChipStrip(options: CatalogTaxonomy.eras.map(\.name),
                            selection: model.selectedEra,
                            allowsAll: false) { name in
                guard let name else { return }
                model.selectedEra = name
                Task { await reloadMode() }
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(HomeCatalog.eraPlaylists(eraName: model.selectedEra)) { playlist in
                    let works = model.rows[playlist.id] ?? []
                    if !works.isEmpty {
                        CatalogRow(playlist: playlist, works: works,
                                   onSeeAll: { router.push(.playlist(playlist)) },
                                   onSelect: { open($0) })
                    }
                }
            }
        }
    }

    // MARK: - 片单

    private var playlistContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                      spacing: 12) {
                ForEach(model.playlists) { playlist in
                    let works = model.rows[playlist.id] ?? []
                    PlaylistMosaicCard(playlist: playlist, works: works) {
                        router.push(.playlist(playlist))
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    /// 类型 / 年代共用：网格或片单行。
    @ViewBuilder
    private var gridContent: some View {
        if model.isLoading && model.rows.isEmpty {
            skeletonRows
        } else {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(HomeCatalog.genrePlaylists(kind: model.selectedKind,
                                                   genre: model.selectedGenre,
                                                   sort: model.sort)) { playlist in
                    let works = model.rows[playlist.id] ?? []
                    if !works.isEmpty {
                        CatalogRow(playlist: playlist, works: works,
                                   onSeeAll: { router.push(.playlist(playlist)) },
                                   onSelect: { open($0) })
                    }
                }
            }
        }
    }

    private var skeletonRows: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 4).fill(AppTheme.skeleton)
                        .frame(width: 120, height: 14)
                        .padding(.horizontal, 16)
                    // ★必须放进横向 ScrollView 并限高：裸 HStack 的固有宽度是 4×108+30，
                    //   在窄屏上会把整个 VStack 撑宽，连问候语/模式条一起被挤出左边缘。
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
        }
    }

    // MARK: - 行为

    private func reloadMode() async {
        switch model.mode {
        case .featured: await model.loadFeatured(settings: store.settings)
        case .genre: await model.loadGenre()
        case .era: await model.loadEra()
        case .playlist: await model.loadPlaylists()
        }
    }

    private func refresh() async {
        if model.mode == .featured {
            await model.refreshFeatured(settings: store.settings)
            return
        }
        await reloadMode()
    }

    /// 点海报：解析缓存命中直接进详情；否则半屏找片源。
    private func open(_ work: CatalogWork) {
        Task {
            if let matches = await CatalogResolver.shared.cachedMatches(for: work),
               let first = matches.first {
                await MainActor.run { router.push(.detail(first.movie)) }
            } else {
                await MainActor.run { resolveWork = work }
            }
        }
    }
}

