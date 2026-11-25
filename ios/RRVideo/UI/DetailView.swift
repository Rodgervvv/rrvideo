import SwiftUI

@MainActor
final class DetailModel: ObservableObject {
    @Published var movie: Movie
    @Published private(set) var groups: [PlayGroup] = []
    @Published private(set) var similar: [Movie] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorText: String?
    @Published var groupIndex = 0
    @Published var episodeIndex = 0
    @Published var didAutoPlay = false
    @Published private(set) var meta: MetaBundle?
    /// 多平台评分（豆瓣/IMDb/烂番茄）。空串 = 该渠道无数据，UI 不渲染。
    @Published private(set) var ratings = RatingsInfo()

    private let service = SourceService()
    private var loadToken = 0
    private(set) var site: Site?

    init(movie: Movie) {
        self.movie = movie
    }

    func configure(site: Site?) {
        if self.site == nil { self.site = site }
    }

    func replace(movie: Movie, site: Site?) {
        self.movie = movie
        self.site = site
        groups = []
        similar = []
        errorText = nil
        groupIndex = 0
        episodeIndex = 0
        loadToken += 1
    }

    var currentGroup: PlayGroup? {
        groups.indices.contains(groupIndex) ? groups[groupIndex] : nil
    }

    var currentEpisode: Episode? {
        guard let group = currentGroup, group.episodes.indices.contains(episodeIndex) else { return nil }
        return group.episodes[episodeIndex]
    }

    func load(fresh: Bool = true, store: AppStore) async {
        guard let site else {
            errorText = "找不到该片源，可能已被删除"
            return
        }
        loadToken += 1
        let token = loadToken
        isLoading = true
        errorText = nil

        if !fresh, !movie.playUrl.isEmpty {
            apply(groups: PlayListParser.parseGroups(from: movie.playFrom, playURL: movie.playUrl), store: store)
        }

        do {
            if let detail = try await service.detail(site: site, id: movie.vodId, fresh: fresh) {
                guard token == loadToken else { return }
                var merged = detail
                merged.siteKey = movie.siteKey
                if merged.pic.isEmpty { merged.pic = movie.pic }
                if merged.content.isEmpty { merged.content = movie.content }
                if merged.actor.isEmpty { merged.actor = movie.actor }
                if merged.director.isEmpty { merged.director = movie.director }
                movie = merged
                apply(groups: PlayListParser.parseGroups(from: merged.playFrom, playURL: merged.playUrl), store: store)
            } else if groups.isEmpty {
                errorText = "详情为空，可能是片源接口异常"
            }
        } catch {
            guard token == loadToken else { return }
            if groups.isEmpty { errorText = error.localizedDescription }
        }
        isLoading = false

        await loadSimilar(site: site, token: token)
        let bundle = await MetaService.shared.enrich(movie)
        guard token == loadToken else { return }
        meta = bundle
        // 豆瓣分先在头部亮出来，IMDb/烂番茄是后到的（三个渠道各自独立，失败也不影响别的）
        ratings.douban = bundle.douban.map { $0.rating > 0 ? String(format: "%.1f", $0.rating) : "" } ?? ""
        if movie.pic.isEmpty, let cover = bundle.douban?.cover ?? bundle.baike?.cover, !cover.isEmpty {
            movie.pic = cover
        }
        if movie.year.isEmpty, let year = bundle.douban?.year, !year.isEmpty {
            movie.year = year
        }
        if movie.director.isEmpty, let directors = bundle.douban?.directors, !directors.isEmpty {
            movie.director = directors
        }
        if movie.actor.isEmpty, let actors = bundle.douban?.actors, !actors.isEmpty {
            movie.actor = actors
        }
        if let group = currentGroup {
            if let episode = group.episodes[safe: episodeIndex] {
                store.recordOpen(movie: movie, episodeIndex: episodeIndex, episodeName: episode.name)
            }
        }

        // 多平台评分放在最后：豆瓣/简介已经上屏，IMDb/烂番茄慢慢补，慢也不挡内容。
        // Trakt 是可选凭据：设置页没填 client_id 就传空串，链路直接不请求、不显示该 chip。
        let resolved = await RatingsApi.lookup(movie, douban: bundle.douban,
                                               traktClientId: store.settings.traktClientId)
        guard token == loadToken else { return }
        ratings = resolved
    }

    var displaySummary: String {
        let candidates = [meta?.baike?.abstract, meta?.douban?.intro, movie.content]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        func chinese(_ text: String) -> Bool {
            text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        }
        return candidates.first(where: chinese) ?? candidates.first ?? ""
    }

    var doubanRating: Double {
        meta?.douban?.rating ?? 0
    }

    private func apply(groups newGroups: [PlayGroup], store: AppStore) {
        groups = newGroups
        guard !newGroups.isEmpty else { return }
        if let history = store.history.first(where: { $0.movie.identity == movie.identity }) {
            groupIndex = min(max(0, history.episodeIndex), max(0, (newGroups.first?.episodes.count ?? 1) - 1))
            episodeIndex = min(max(0, history.episodeIndex), max(0, (newGroups.first?.episodes.count ?? 1) - 1))
        } else {
            groupIndex = min(groupIndex, newGroups.count - 1)
            episodeIndex = min(episodeIndex, max(0, (newGroups[groupIndex].episodes.count - 1)))
        }
    }

    private func loadSimilar(site: Site, token: Int) async {
        guard !movie.typeId.isEmpty else { return }
        guard let page = try? await service.list(site: site, typeID: movie.typeId, page: 1) else { return }
        guard token == loadToken else { return }
        similar = page.list.filter { $0.vodId != movie.vodId && !$0.pic.isEmpty }.prefix(12).map { $0 }
    }

    func selectGroup(_ index: Int) {
        guard groups.indices.contains(index) else { return }
        groupIndex = index
        episodeIndex = 0
    }

    func makeRequest() -> PlaybackRequest? {
        guard let site, currentGroup != nil else { return nil }
        return PlaybackRequest(movie: movie, site: site, groups: groups,
                               groupIndex: groupIndex, episodeIndex: episodeIndex)
    }
}

struct DetailView: View {
    var movie: Movie
    /// 同系列其它季（从首页系列卡进来时才有；普通入口为空）
    var seasons: [SeasonRef]

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var playback: PlaybackHost
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @StateObject private var model: DetailModel
    @State private var summaryExpanded = false
    @State private var favoritePulse = false
    @State private var showSources = false
    @State private var backdropLoaded = false

    init(movie: Movie, seasons: [SeasonRef] = []) {
        self.movie = movie
        self.seasons = seasons
        _model = StateObject(wrappedValue: DetailModel(movie: movie))
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppTheme.background.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    titleBlock
                    actionRow
                    if model.isLoading && model.groups.isEmpty {
                        loadingBlock
                    } else if let error = model.errorText, model.groups.isEmpty {
                        ErrorStateView(title: "详情加载失败", message: error) {
                            Task { await model.load(store: store) }
                        }
                    } else {
                        // 系列卡进来的带上各季：先给季切换条，再选具体集
                        if seasons.count > 1 { seasonSelector }
                        if model.groups.count > 1 { groupSelector }
                        if let group = model.currentGroup { episodeGrid(group) }
                        summaryBlock
                        similarBlock
                    }
                }
                .padding(.bottom, 120)
            }
            .ignoresSafeArea(edges: .top)

            navBar
        }
        .toolbar(.hidden, for: .navigationBar)
        .edgeSwipeBack(haptic: store.settings.swipeBackHaptic) { dismiss() }
        .task {
            model.configure(site: store.site(for: movie.siteKey) ?? store.activeSite)
            if !model.didAutoPlay {
                await model.load(store: store)
                if store.settings.autoPlayOnDetail, !model.didAutoPlay {
                    model.didAutoPlay = true
                    play()
                }
            }
        }
        .sheet(isPresented: $showSources) {
            SourceSwitchSheet(movie: model.movie) { replacement in
                showSources = false
                let site = store.site(for: replacement.siteKey)
                model.replace(movie: replacement, site: site)
                Task { await model.load(store: store) }
            }
        }
    }

    // MARK: 头部

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            PosterImage(urlString: model.movie.pic, cornerRadius: 0, hd: true)
                .frame(height: 430)
                .blur(radius: 26)
                .overlay(Color.black.opacity(0.42))
                .clipped()

            LinearGradient(stops: [
                .init(color: .black.opacity(0.35), location: 0),
                .init(color: .clear, location: 0.35),
                .init(color: AppTheme.background.opacity(0.75), location: 0.82),
                .init(color: AppTheme.background, location: 1)
            ], startPoint: .top, endPoint: .bottom)

            HStack(alignment: .bottom, spacing: 14) {
                PosterImage(urlString: model.movie.pic, hd: true)
                    .frame(width: 116, height: 164)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                VStack(alignment: .leading, spacing: 6) {
                    if !model.movie.remarks.isEmpty {
                        Text(model.movie.remarks)
                            .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.accent))
                    }
                    Text(model.movie.name)
                        .font(.system(size: 25, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    Text(metaLine)
                        .font(.system(size: AppTheme.fsLabel))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(2)
                    if !model.movie.director.isEmpty || !model.movie.actor.isEmpty {
                        Text("\(model.movie.director.isEmpty ? "" : "导演 \(model.movie.director)")\(model.movie.director.isEmpty || model.movie.actor.isEmpty ? "" : " · ")\(model.movie.actor.isEmpty ? "" : "主演 \(model.movie.actor)")")
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(2)
                    }
                }
                .padding(.bottom, 6)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .frame(height: 430)
    }

    private var metaLine: String {
        var parts: [String] = []
        if !model.movie.year.isEmpty { parts.append(model.movie.year) }
        if !model.movie.area.isEmpty { parts.append(model.movie.area) }
        if !model.movie.typeName.isEmpty { parts.append(model.movie.typeName) }
        return parts.joined(separator: " · ")
    }

    private var navBar: some View {
        HStack {
            GlassCircleButton(size: 38) { dismiss() } label: {
                Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold))
            }
            Spacer()
            GlassCircleButton(size: 38) {
                toggleFavorite()
            } label: {
                Image(systemName: store.isFavorite(model.movie) ? "heart.fill" : "heart")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(store.isFavorite(model.movie) ? AppTheme.red : AppTheme.glassText)
                    .scaleEffect(favoritePulse ? 1.25 : 1)
            }
            ShareLink(item: shareText) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(.ultraThinMaterial))
                    .overlay(Circle().fill(AppTheme.glassThin))
                    .overlay(Circle().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
                    .foregroundStyle(AppTheme.glassText)
            }
            .pressable(0.9)
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }

    private var shareText: String {
        "\(model.movie.name)\(model.movie.year.isEmpty ? "" : " (\(model.movie.year))") — 来自 RR影视"
    }

    // MARK: 标题区

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 多评分渠道融入头部（与鸿蒙版定稿一致）：
            // 不单独开板块、不加标题，直接 icon + 分数；有就显示、没有不显示，全空整行不渲染。
            if model.ratings.hasAny() || model.meta?.baike != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !model.ratings.douban.isEmpty {
                            RatingBadge(label: "豆瓣", value: model.ratings.douban, tint: AppTheme.green)
                            if let count = model.meta?.douban?.ratingCount, count > 0 {
                                Text("\(count / 10000 > 0 ? "\(count / 10000) 万" : "\(count)")人评分")
                                    .font(.system(size: AppTheme.fsCaption))
                                    .foregroundStyle(AppTheme.tertiary)
                            }
                            if model.meta?.douban?.matchLevel == 1 {
                                Text("可能")
                                    .font(.system(size: AppTheme.fsBadge))
                                    .foregroundStyle(AppTheme.tertiary)
                            }
                        }
                        if !model.ratings.imdb.isEmpty {
                            RatingChip(symbol: "film.fill", value: model.ratings.imdb,
                                       tint: AppTheme.gold, name: "IMDb")
                        }
                        if !model.ratings.rtCritics.isEmpty {
                            RatingChip(symbol: "checkmark.seal.fill", value: model.ratings.rtCritics,
                                       tint: AppTheme.red, name: "烂番茄影评人")
                        }
                        if !model.ratings.rtAudience.isEmpty {
                            RatingChip(symbol: "popcorn.fill", value: model.ratings.rtAudience,
                                       tint: AppTheme.accent, name: "烂番茄观众")
                        }
                        if !model.ratings.trakt.isEmpty {
                            RatingChip(symbol: "chart.bar.fill", value: model.ratings.trakt,
                                       tint: AppTheme.blue, name: "Trakt")
                        }
                        if model.meta?.baike != nil, model.meta?.douban == nil, !model.ratings.hasAny() {
                            RatingBadge(label: "百科", value: "已匹配", tint: AppTheme.blue)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            HStack(spacing: 8) {
                if model.site?.isEmby == true {
                    RatingBadge(label: "Emby", value: model.site?.name ?? "", tint: AppTheme.blue)
                }
                if !model.movie.typeName.isEmpty {
                    infoChip(model.movie.typeName, icon: "tag")
                }
                if !model.movie.area.isEmpty {
                    infoChip(model.movie.area, icon: "globe.asia.australia")
                }
                Spacer()
            }
        }
        .padding(.horizontal, 16)
    }

    private func infoChip(_ text: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9, weight: .medium))
            Text(text).font(.system(size: AppTheme.fsCaption))
        }
        .foregroundStyle(AppTheme.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(AppTheme.surfaceRaised))
    }

    // MARK: 播放入口

    private var actionRow: some View {
        let resume = currentResume
        return HStack(spacing: 10) {
            Button {
                play()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill").font(.system(size: 13, weight: .bold))
                    Text(playButtonTitle(resume: resume))
                        .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(AppTheme.accent))
                .shadow(color: AppTheme.accent.opacity(0.3), radius: 14, y: 5)
            }
            .pressable(0.98)

            Button {
                toggleFavorite()
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: store.isFavorite(model.movie) ? "heart.fill" : "heart")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(store.isFavorite(model.movie) ? AppTheme.red : AppTheme.secondary)
                    Text(store.isFavorite(model.movie) ? "已收藏" : "收藏")
                        .font(.system(size: 9))
                        .foregroundStyle(AppTheme.tertiary)
                }
                .frame(width: 58, height: 46)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(AppTheme.surface))
            }
            .pressable(0.95)

            Button {
                showSources = true
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.secondary)
                    Text("换源")
                        .font(.system(size: 9))
                        .foregroundStyle(AppTheme.tertiary)
                }
                .frame(width: 58, height: 46)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(AppTheme.surface))
            }
            .pressable(0.95)
        }
        .padding(.horizontal, 16)
    }

    private var currentResume: ResumeSpot? {
        store.resume(movie: model.movie, episodeIndex: model.episodeIndex)
    }

    private func playButtonTitle(resume: ResumeSpot?) -> String {
        if let resume, resume.positionMs > 5000 {
            return "续播 \(TitleMeta.durationText(resume.positionMs / 1000))"
        }
        if let episode = model.currentEpisode {
            return "播放 · \(episode.name)"
        }
        return "立即播放"
    }

    private func toggleFavorite() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) {
            store.toggleFavorite(model.movie)
            favoritePulse = true
        }
        dialogs.showToast(store.isFavorite(model.movie) ? "已加入收藏" : "已取消收藏",
                          icon: store.isFavorite(model.movie) ? "heart.fill" : "heart")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { favoritePulse = false }
        }
    }

    private func play() {
        guard let request = model.makeRequest() else {
            dialogs.showAlert(title: "无法播放", message: model.errorText ?? "该片源没有返回可播放的线路")
            return
        }
        store.recordOpen(movie: model.movie, episodeIndex: model.episodeIndex,
                         episodeName: model.currentEpisode?.name ?? "")
        playback.start(request: request)
    }

    // MARK: 线路 / 选集

    /// 季切换（只有从系列卡进来、且确实多季时才出现）。
    ///
    /// 换了季等于换了一部片：走 `model.replace` 重新拉详情，
    /// 不能只改 UI 上的高亮 —— 各季的 vodId 完全不同，只改高亮会播到上一季的地址。
    private var seasonSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("季")
                .font(.system(size: AppTheme.fsBody, weight: .semibold))
                .foregroundStyle(AppTheme.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons) { ref in
                        ChipView(title: ref.label, isSelected: ref.season == currentSeason) {
                            guard ref.season != currentSeason else { return }
                            model.replace(movie: ref.movie,
                                          site: store.site(for: ref.movie.siteKey) ?? store.activeSite)
                            Task { await model.load(store: store) }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 2)
    }

    private var currentSeason: Int {
        max(1, TitleKey.seasonOf(model.movie.name, fallback: TitleKey.seasonOf(movie.name)))
    }

    private var groupSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("线路")
                .font(.system(size: AppTheme.fsBody, weight: .semibold))
                .foregroundStyle(AppTheme.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(model.groups.enumerated()), id: \.offset) { index, group in
                        ChipView(title: group.from, isSelected: model.groupIndex == index) {
                            model.selectGroup(index)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 2)
    }

    private func episodeGrid(_ group: PlayGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("选集")
                    .font(.system(size: AppTheme.fsBody, weight: .semibold))
                    .foregroundStyle(AppTheme.secondary)
                Text("\(group.episodes.count) 集")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                Spacer()
                if group.episodes.count > 30 {
                    Text("当前第 \(model.episodeIndex + 1) 集")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                }
            }
            .padding(.horizontal, 16)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62, maximum: 90), spacing: 8)], spacing: 8) {
                ForEach(Array(group.episodes.enumerated()), id: \.element.id) { index, episode in
                    let selected = index == model.episodeIndex
                    Button {
                        model.episodeIndex = index
                        if store.settings.autoPlayOnDetail { play() }
                    } label: {
                        VStack(spacing: 2) {
                            Text(episode.name)
                                .font(.system(size: AppTheme.fsLabel, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.white : AppTheme.text)
                                .lineLimit(1)
                            if let spot = store.resume(movie: model.movie, episodeIndex: index),
                               spot.positionMs > 5000 {
                                Text(TitleMeta.durationText(spot.positionMs / 1000))
                                    .font(.system(size: 8))
                                    .foregroundStyle(selected ? Color.white.opacity(0.8) : AppTheme.accent)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(selected ? AppTheme.accent : AppTheme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(selected ? Color.clear : AppTheme.divider, lineWidth: 0.5))
                    }
                    .pressable(0.94)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: 简介

    @ViewBuilder
    private var summaryBlock: some View {
        let text = TitleMeta.cleanedSummary(model.displaySummary)
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("简介")
                    .font(.system(size: AppTheme.fsBody, weight: .semibold))
                    .foregroundStyle(AppTheme.secondary)
                Text(text)
                    .font(.system(size: AppTheme.fsBody))
                    .foregroundStyle(AppTheme.secondary)
                    .lineSpacing(4)
                    .lineLimit(summaryExpanded ? nil : 4)
                Button(summaryExpanded ? "收起" : "展开全部") {
                    withAnimation(.easeInOut(duration: 0.22)) { summaryExpanded.toggle() }
                }
                .font(.system(size: AppTheme.fsLabel, weight: .medium))
                .foregroundStyle(AppTheme.accent)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: AppTheme.radius, style: .continuous).fill(AppTheme.surface))
            .padding(.horizontal, 16)
        }
    }

    // MARK: 相似推荐

    @ViewBuilder
    private var similarBlock: some View {
        if !model.similar.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "相似推荐")
                    .padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(model.similar) { item in
                            PosterCard(movie: item, width: 104) {
                                router.push(.detail(item))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private var loadingBlock: some View {
        VStack(spacing: 12) {
            ProgressView().tint(AppTheme.accent)
            Text("正在解析线路…")
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(AppTheme.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

// MARK: - 换源

struct SourceSwitchSheet: View {
    var movie: Movie
    var onPick: (Movie) -> Void

    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var keyword: String = ""
    @State private var results: [Movie] = []
    @State private var loading = false
    @State private var errors: [String] = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.tertiary)
                    TextField("搜索其他片源", text: $keyword)
                        .font(.system(size: AppTheme.fsSubtitle))
                        .submitLabel(.search)
                        .onSubmit { Task { await search() } }
                    if loading { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.surface))
                .padding(16)

                if results.isEmpty && !loading {
                    EmptyStateView(icon: "arrow.triangle.2.circlepath",
                                   title: "没有找到其他来源",
                                   message: errors.first ?? "试试更短的关键词")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { item in
                                Button {
                                    onPick(item)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        PosterImage(urlString: item.pic)
                                            .frame(width: 48, height: 68)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.name)
                                                .font(.system(size: AppTheme.fsBody, weight: .medium))
                                                .foregroundStyle(AppTheme.text)
                                                .lineLimit(1)
                                            Text(store.site(for: item.siteKey)?.displayName ?? item.siteKey)
                                                .font(.system(size: AppTheme.fsCaption))
                                                .foregroundStyle(AppTheme.accent)
                                            Text(item.metaLine)
                                                .font(.system(size: AppTheme.fsBadge))
                                                .foregroundStyle(AppTheme.tertiary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if item.identity == movie.identity {
                                            Text("当前")
                                                .font(.system(size: AppTheme.fsBadge))
                                                .foregroundStyle(AppTheme.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                RowDivider().padding(.leading, 74)
                            }
                        }
                    }
                }
            }
            .background(AppTheme.background)
            .navigationTitle("换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await search() }
        }
        .presentationDetents([.medium, .large])
    }

    private func search() async {
        loading = true
        errors = []
        let query = keyword.trimmingCharacters(in: .whitespaces).isEmpty ? movie.name : keyword
        let sites = store.playableSites.filter { $0.isEmby == false }
        var collected: [Movie] = []
        var failed: [String] = []
        await withTaskGroup(of: Result<[Movie], Error>.self) { group in
            for site in sites {
                group.addTask {
                    do {
                        let page = try await SourceService().search(site: site, keyword: query, page: 1)
                        return .success(page.list)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            for await result in group {
                switch result {
                case .success(let list): collected.append(contentsOf: list)
                case .failure(let error): failed.append(error.localizedDescription)
                }
            }
        }
        results = collected.filter { TitleMeta.normalized($0.name).contains(TitleMeta.normalized(query).prefix(6)) || TitleMeta.normalized(query).contains(TitleMeta.normalized($0.name).prefix(6)) }
        if results.isEmpty { results = collected }
        errors = failed
        loading = false
    }
}
