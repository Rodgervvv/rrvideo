import SwiftUI
import UIKit

@MainActor
final class DetailModel: ObservableObject {
    @Published var movie: Movie
    @Published private(set) var groups: [PlayGroup] = []
    @Published private(set) var similar: [Movie] = []
    @Published private(set) var isLoading = false
    /// 详情主体（播放串/线路）已经上屏；多季发现要等这个信号之后再启动，
    /// 避免整源搜索抢在详情请求前面。
    @Published private(set) var didLoadCore = false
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
        didLoadCore = false
        loadToken += 1
    }

    /// 页面退场/取消：让在途 load 的结果不再回写。
    func cancel() {
        loadToken += 1
        isLoading = false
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
        didLoadCore = false

        // ★详情请求先发：async let 会立即启动子任务，后面的入口播放串解析
        //   不会把它挤到多季搜索/后台刷新后面。
        async let detailRequest = service.detail(site: site, id: movie.vodId, fresh: fresh)

        // ★搜索页带来的 Movie 往往已经带 playUrl：先解析上屏，不等详情网络。
        //   即使 fresh 也保留这个快速路径；详情返回后再覆盖为最新线路。
        if !movie.playUrl.isEmpty {
            let snapshot = movie
            let parsed = await Self.parseGroupsOffMain(snapshot)
            guard token == loadToken, !Task.isCancelled else { return }
            if groups.isEmpty { apply(groups: parsed, store: store) }
        }

        do {
            if let detail = try await detailRequest {
                guard token == loadToken, !Task.isCancelled else { return }
                var merged = detail
                merged.siteKey = movie.siteKey
                if merged.pic.isEmpty { merged.pic = movie.pic }
                if merged.content.isEmpty { merged.content = movie.content }
                if merged.actor.isEmpty { merged.actor = movie.actor }
                if merged.director.isEmpty { merged.director = movie.director }
                movie = merged
                let parsed = await Self.parseGroupsOffMain(merged)
                guard token == loadToken, !Task.isCancelled else { return }
                apply(groups: parsed, store: store)
            } else if groups.isEmpty {
                errorText = "详情为空，可能是片源接口异常"
            }
        } catch {
            guard token == loadToken, !Task.isCancelled else { return }
            if groups.isEmpty { errorText = error.localizedDescription }
        }

        // 有些源的 `ids/detail` 端点会 403/超时，但 `search` 仍可用（红牛《掩耳盗邻 第二季》实测）。
        // 详情没拿到播放串时，用片名回到同源搜索里找同 vodId/同名条目，避免「能搜到却一集都没有」。
        if groups.isEmpty, let fallback = try? await service.search(site: site, keyword: movie.name, page: 1) {
            guard token == loadToken, !Task.isCancelled else { return }
            let target = fallback.list.first { $0.vodId == movie.vodId && !$0.playUrl.isEmpty }
                ?? fallback.list.first { TitleMeta.normalized($0.name) == TitleMeta.normalized(movie.name) && !$0.playUrl.isEmpty }
                ?? fallback.list.first { !$0.playUrl.isEmpty }
            if let target {
                var merged = target
                merged.siteKey = movie.siteKey
                if merged.pic.isEmpty { merged.pic = movie.pic }
                if merged.content.isEmpty { merged.content = movie.content }
                if merged.actor.isEmpty { merged.actor = movie.actor }
                if merged.director.isEmpty { merged.director = movie.director }
                movie = merged
                let parsed = await Self.parseGroupsOffMain(merged)
                guard token == loadToken, !Task.isCancelled else { return }
                apply(groups: parsed, store: store)
                if !groups.isEmpty { errorText = nil }
            }
        }
        guard token == loadToken, !Task.isCancelled else { return }
        isLoading = false
        didLoadCore = true

        await loadSimilar(site: site, token: token)
        guard token == loadToken, !Task.isCancelled else { return }
        let bundle = await MetaService.shared.enrich(movie)
        guard token == loadToken, !Task.isCancelled else { return }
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
        // 多平台评分放在最后：豆瓣/简介已经上屏，IMDb/烂番茄慢慢补，慢也不挡内容。
        // Trakt 是可选凭据：设置页没填 client_id 就传空串，链路直接不请求、不显示该 chip。
        let resolved = await RatingsApi.lookup(movie, douban: bundle.douban,
                                               traktClientId: store.settings.traktClientId)
        guard token == loadToken, !Task.isCancelled else { return }
        ratings = resolved
    }

    /// 播放串解析可能涉及上千集：放到后台，避免在详情首屏主线程上做字符串切分。
    nonisolated private static func parseGroupsOffMain(_ movie: Movie) async -> [PlayGroup] {
        await Task.detached(priority: .userInitiated) {
            PlayListParser.parseGroups(from: movie.playFrom, playURL: movie.playUrl)
        }.value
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
            // 历史里只存了集号，没有线路号；默认在首页/当前线路里定位到同一集。
            groupIndex = min(groupIndex, newGroups.count - 1)
            let episodes = newGroups[groupIndex].episodes
            episodeIndex = min(max(0, history.episodeIndex), max(0, episodes.count - 1))
        } else {
            groupIndex = min(groupIndex, newGroups.count - 1)
            episodeIndex = min(episodeIndex, max(0, (newGroups[groupIndex].episodes.count - 1)))
        }
    }

    private func loadSimilar(site: Site, token: Int) async {
        guard !movie.typeId.isEmpty else { return }
        guard let page = try? await service.list(site: site, typeID: movie.typeId, page: 1) else { return }
        guard token == loadToken, !Task.isCancelled else { return }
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

/// 多季发现结果缓存：同一系列在会话内只查一轮，空结果也缓存（避免反复整源搜索）。
enum SeasonDiscoveryCache {
    private static let lock = NSLock()
    private static var entries: [String: (refs: [SeasonRef], at: Date)] = [:]
    private static let ttl: TimeInterval = 30 * 60
    /// 没有多季的结论只缓存 5 分钟：离线/源抖动时不要 30 分钟都不再尝试。
    private static let emptyTTL: TimeInterval = 5 * 60

    static func refs(for key: String) -> [SeasonRef]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        let lifetime = entry.refs.count > 1 ? ttl : emptyTTL
        guard Date().timeIntervalSince(entry.at) < lifetime else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.refs
    }

    static func store(_ key: String, _ refs: [SeasonRef]) {
        lock.lock()
        if entries.count > 200 { entries.removeAll(keepingCapacity: true) }
        entries[key] = (refs, Date())
        lock.unlock()
    }
}

/// 目录详情页内的找源状态：先展示目录元信息，再原地报告每个源的搜索结果。
@MainActor
final class CatalogDetailSearchModel: ObservableObject {
    let work: CatalogWork?
    @Published private(set) var matches: [CatalogResolver.Match] = []
    @Published private(set) var tried = 0
    @Published private(set) var total = 0
    @Published private(set) var batch = 1
    @Published private(set) var batches = 1
    @Published private(set) var running: [String] = []
    @Published private(set) var isSearching = false
    @Published private(set) var didFinish = false
    @Published private(set) var failed = 0

    private var generation = 0

    init(work: CatalogWork?) {
        self.work = work
    }

    var progressValue: Double? {
        guard total > 0 else { return nil }
        return min(1, Double(tried) / Double(total))
    }

    func resolve(sites: [Site], batchSize: Int) async {
        guard let work else { return }
        generation += 1
        let token = generation
        matches = []
        tried = 0
        total = sites.count
        batch = 1
        batches = 1
        running = []
        failed = 0
        didFinish = false
        isSearching = true

        let outcome = await CatalogResolver.shared.resolve(work, sites: sites,
                                                           batchSize: batchSize) { progress in
            Task { @MainActor [weak self] in
                guard let self, token == self.generation else { return }
                self.matches = progress.matches
                self.tried = progress.tried
                self.total = progress.total
                self.batch = progress.batch
                self.batches = progress.batches
                self.running = progress.running
                if progress.finished {
                    self.didFinish = true
                    self.isSearching = false
                }
            }
        }
        guard token == generation else { return }
        matches = outcome.matches
        tried = outcome.tried
        failed = outcome.failed
        didFinish = true
        isSearching = false
    }

    func reset() {
        generation += 1
        matches = []
        tried = 0
        total = 0
        batch = 1
        batches = 1
        running = []
        isSearching = false
        didFinish = false
        failed = 0
    }
}

struct DetailView: View {
    var movie: Movie
    /// 非空 = 从目录页进入：先用目录元信息展示，再在页内找源。
    var catalogWork: CatalogWork?

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var playback: PlaybackHost
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @StateObject private var model: DetailModel
    @StateObject private var catalog: CatalogDetailSearchModel
    /// 多季列表：由页面自动跨源识别补齐。
    @State private var seasonRefs: [SeasonRef] = []
    @State private var didDiscoverSeasons = false
    @State private var summaryExpanded = false
    @State private var summaryWidth: CGFloat = 0
    @State private var backdropLoaded = false
    @State private var favoritePulse = false
    @State private var showSources = false
    @State private var showManualResolve = false
    @State private var catalogTitle: String?
    @State private var catalogIntro: String?
    @State private var adoptedMatchID: String?
    @State private var catalogTask: Task<Void, Never>?
    /// 详情头部海报的高清地址（CoverApi 逐张解析）；空 = 还没升级。
    @State private var hdCoverURL = ""
    @State private var coverTask: Task<Void, Never>?
    /// 多季发现任务：页面退场时取消，避免整源搜索继续跑。
    @State private var seasonTask: Task<Void, Never>?
    /// 页面是否还在屏幕上。用于兜住「加载完元数据时用户已经左滑返回」的自动起播竞态：
    /// 详情加载包含豆瓣/IMDb/烂番茄，几秒后才结束；若此时页面已退，绝不能把播放器盖上来。
    @State private var isOnScreen = true

    init(movie: Movie) {
        self.movie = movie
        self.catalogWork = nil
        _model = StateObject(wrappedValue: DetailModel(movie: movie))
        _catalog = StateObject(wrappedValue: CatalogDetailSearchModel(work: nil))
    }

    init(work: CatalogWork) {
        let placeholder = Movie()
        self.movie = placeholder
        self.catalogWork = work
        _model = StateObject(wrappedValue: DetailModel(movie: placeholder))
        _catalog = StateObject(wrappedValue: CatalogDetailSearchModel(work: work))
    }

    var body: some View {
        ZStack(alignment: .top) {
            AppTheme.background.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if showsDetailLoading {
                        DetailLoadingPlaceholder(
                            heroHeight: heroHeight,
                            canManualResolve: catalogWork != nil,
                            onManualResolve: { showManualResolve = true }
                        )
                    } else {
                        header
                        if catalogWork != nil && model.site == nil && model.groups.isEmpty {
                            catalogSearchBlock
                            summaryBlock
                            if catalog.isSearching || (model.site != nil && !catalog.matches.isEmpty) {
                                catalogEpisodeSkeleton
                            }
                        } else if model.groups.isEmpty && (model.didLoadCore || model.errorText != nil) {
                            noSourceState
                        } else {
                            // 2026-11-26 八改：简介放选集上方；季/线路用系统 Menu 行，
                            // 与 iOS 设置页一致，不再铺一排自绘胶囊。
                            summaryBlock
                            if let group = model.currentGroup { episodeGrid(group) }
                            similarBlock
                        }
                    }
                }
                .padding(.bottom, 120)
            }
            .ignoresSafeArea(edges: .top)
            // 系统导航栏（透明背景）现在负责顶栏：滚动边缘交给系统的 .soft 效果。
            .immersiveScrollEdge()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                let favorited = model.site != nil && store.isFavorite(model.movie)
                let canFavorite = model.site != nil && !model.movie.vodId.isEmpty
                Button {
                    toggleFavorite()
                } label: {
                    Image(systemName: favorited ? "heart.fill" : "heart")
                        .scaleEffect(favoritePulse ? 1.25 : 1)
                        .foregroundStyle(favorited ? AppTheme.red : AppTheme.glassText)
                }
                .disabled(!canFavorite)
                .opacity(canFavorite ? 1 : 0.35)
                .accessibilityLabel(favorited ? "取消收藏" : "收藏")
                .accessibilityHint(canFavorite ? "" : "找到可播放源后即可收藏")

                Menu {
                    moreMenuItems
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(AppTheme.glassText)
                }
                .accessibilityLabel("更多")
                .accessibilityIdentifier("detail-more")
            }
        }
        .onAppear {
            isOnScreen = true
            seedHDCover()
        }
        .onDisappear {
            isOnScreen = false
            coverTask?.cancel()
            coverTask = nil
            // 只有真正离开导航栈（返回上一页）才取消详情加载；
            // 被播放器 fullScreenCover 盖住时保留，回来还能继续补元数据。
            if !isStillInNavigationStack {
                seasonTask?.cancel()
                seasonTask = nil
                catalogTask?.cancel()
                catalogTask = nil
                model.cancel()
            }
        }
        .onChangeCompat(of: model.movie.id) { _ in
            coverTask?.cancel()
            coverTask = nil
            hdCoverURL = ""
            seedHDCover()
        }
        .onChangeCompat(of: model.didLoadCore) { ready in
            if ready { startSeasonDiscoveryIfNeeded() }
        }
        .sheet(isPresented: $showSources) {
            SourceSwitchSheet(movie: model.movie) { replacement in
                showSources = false
                let site = store.site(for: replacement.siteKey)
                model.replace(movie: replacement, site: site)
                Task { await model.load(store: store) }
            }
        }
        .sheet(isPresented: $showManualResolve) {
            if let work = catalogWork {
                ResolveSheet(work: work) { match in
                    showManualResolve = false
                    selectMatch(match)
                }
            }
        }
        .onChangeCompat(of: catalog.matches.map(\.id)) { ids in
            guard catalogWork != nil, model.site == nil,
                  !ids.isEmpty, let first = catalog.matches.first,
                  adoptedMatchID != first.id else { return }
            selectMatch(first)
        }
        .task {
            // 目录模式：先把目录元信息铺出来，再在页内找可播放源。
            if catalogWork != nil, model.site == nil {
                await resolveCatalog()
                return
            }
            model.configure(site: store.site(for: movie.siteKey) ?? store.activeSite)
            // ★多季发现不在这里启动：等详情主体（didLoadCore）上屏后再搜，
            //   否则整源找季会先占满调度槽，详情请求反而排队。
            if !model.didAutoPlay {
                await model.load(store: store)
                // ★关键：`model.load` 末尾还要拉豆瓣/IMDb/烂番茄，耗时以秒计；
                //   用户在这期间左滑返回时 `.task` 已被取消，但 await 之后的代码仍会继续跑。
                //   不拦这一下，就会「返回手势 → 几秒后播放器突然盖上来」。
                guard !Task.isCancelled, isOnScreen else { return }
                seedHDCover()
                guard !Task.isCancelled, isOnScreen else { return }
                if store.settings.autoPlayOnDetail, !model.didAutoPlay {
                    model.didAutoPlay = true
                    play()
                }
            }
            if model.didLoadCore {
                startSeasonDiscoveryIfNeeded()
            }
        }
    }

    /// 目录找源、命中后读取真实详情、直接 Movie 详情首轮加载都走同一套中性占位；
    /// 绝不在过渡阶段把目录标题、海报或上一部节目的状态当作已加载内容展示。
    private var showsDetailLoading: Bool {
        if catalogWork != nil, model.site == nil {
            return !catalog.didFinish || !catalog.matches.isEmpty
        }
        return model.groups.isEmpty && !model.didLoadCore && model.errorText == nil
    }

    private var heroHeight: CGFloat {
        // 没有封面时不要继续保留整屏空黑区；标题区收紧到能容纳导航与
        // 影片信息的高度，把无播放源状态提前到首屏可操作范围。
        if heroPosterURL.isEmpty {
            let hasAction = model.currentGroup != nil || catalog.isSearching
            let compactHeight: CGFloat = hasAction ? 360 : 280
            return dynamicTypeSize.isAccessibilitySize ? compactHeight + 80 : compactHeight
        }
        let base = min(560, max(430, UIScreen.main.bounds.height * 0.60))
        return dynamicTypeSize.isAccessibilitySize ? min(600, base + 36) : base
    }

    private var noSourceState: some View {
        DetailNoSourceView(
            message: noSourceMessage,
            watchlistTitle: catalogWork.map {
                store.isInWatchlist($0) ? "已加入想看" : "加入想看"
            },
            canRetry: model.site != nil,
            canManualResolve: catalogWork != nil,
            onRetry: refreshDetail,
            onManualResolve: { showManualResolve = true },
            onWatchlist: {
                guard let work = catalogWork else { return }
                store.toggleWatchlist(work)
                dialogs.showToast(store.isInWatchlist(work) ? "已加入想看" : "已从想看移除",
                                  icon: "bookmark")
            }
        )
        .padding(.horizontal, 16)
    }

    private var noSourceMessage: String {
        if catalogWork != nil {
            return catalog.failed > 0
                ? "已找到一个来源，但暂时读不到播放线路。可以重新搜索，或手动选择其他来源。"
                : "已找到来源，但这部影片暂时没有可播放线路。可以重新搜索或手动选源。"
        }
        return "暂时读不到这部影片的播放线路。请检查网络或片源，稍后再试。"
    }

    /// 顶部「更多」菜单：把原来占位的换源、季切换、看过等动作收进二级菜单。
    @ViewBuilder
    private var moreMenuItems: some View {
        Button {
            toggleWatched()
        } label: {
            Label(isWatched ? "取消已看过" : "标记为已看过",
                  systemImage: isWatched ? "checkmark.circle.fill" : "checkmark.circle")
        }

        Divider()

        if model.site != nil {
            Button {
                showSources = true
            } label: {
                Label("换源", systemImage: "arrow.triangle.2.circlepath")
            }
        } else {
            Button {
                restartCatalogSearch()
            } label: {
                Label("重新搜索片源", systemImage: "magnifyingglass")
            }
            Button {
                showManualResolve = true
            } label: {
                Label("手动选源", systemImage: "list.bullet")
            }
        }

        if seasonRefs.count > 1 {
            Menu {
                ForEach(seasonRefs) { ref in
                    Button {
                        switchSeason(ref)
                    } label: {
                        if ref.season == currentSeason {
                            Label(ref.label, systemImage: "checkmark")
                        } else {
                            Text(ref.label)
                        }
                    }
                }
            } label: {
                Label("选择季", systemImage: "rectangle.stack")
            }
        }

        Divider()

        Button {
            refreshDetail()
        } label: {
            Label("刷新详情", systemImage: "arrow.clockwise")
        }

        Button {
            UIPasteboard.general.string = displayTitle
            dialogs.showToast("已复制片名", icon: "doc.on.doc")
        } label: {
            Label("复制片名", systemImage: "doc.on.doc")
        }

        if let work = catalogWork {
            Button {
                store.toggleWatchlist(work)
                dialogs.showToast(store.isInWatchlist(work) ? "已加入想看" : "已从想看移除",
                                  icon: "bookmark")
            } label: {
                Label(store.isInWatchlist(work) ? "取消想看" : "收藏到想看",
                      systemImage: store.isInWatchlist(work) ? "bookmark.fill" : "bookmark")
            }
        }
    }

    private var isWatched: Bool {
        if let catalogWork { return store.isWatched(catalogWork) }
        return store.isWatched(model.movie)
    }

    private var displayTitle: String {
        if let catalogTitle, !catalogTitle.isEmpty { return catalogTitle }
        if let catalogWork, !catalogWork.title.isEmpty { return catalogWork.title }
        return model.movie.name
    }

    private var displayMetaLine: String {
        if let work = catalogWork {
            var parts: [String] = []
            if let year = work.year { parts.append(String(year)) }
            if let region = work.regions.first, !region.isEmpty { parts.append(region) }
            if let genre = work.genres.first, !genre.isEmpty { parts.append(genre) }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        return metaLine
    }

    private var heroPosterURL: String {
        if !hdCoverURL.isEmpty { return hdCoverURL }
        if let work = catalogWork, !work.poster.isEmpty { return work.poster }
        return model.movie.pic
    }

    private func toggleWatched() {
        let watched: Bool
        if let catalogWork {
            watched = store.toggleWatched(catalogWork)
        } else {
            watched = store.toggleWatched(model.movie)
        }
        dialogs.showToast(watched ? "已标记看过" : "已取消标记",
                          icon: watched ? "checkmark.circle.fill" : "checkmark.circle")
    }

    private func refreshDetail() {
        if model.site == nil {
            restartCatalogSearch()
        } else {
            Task { await model.load(store: store) }
        }
    }


    /// 是否仍在这条导航栈里：用于区分「返回上一页」和「被播放器盖住」。
    private var isStillInNavigationStack: Bool {
        router.path.contains { route in
            if case .detail(let item) = route { return item.id == movie.id }
            if case .catalogDetail(let item) = route, let catalogWork {
                return item.id == catalogWork.id
            }
            return false
        }
    }

    private func startSeasonDiscoveryIfNeeded() {
        guard isOnScreen, !didDiscoverSeasons, seasonRefs.count <= 1 else { return }
        didDiscoverSeasons = true
        seasonTask?.cancel()
        seasonTask = Task { await discoverSeasons() }
    }

    // MARK: 头部

    /// 参考海报式详情头：整张海报铺满顶部，标题/评分/播放按钮压在底部渐变上，
    /// 不再用「模糊背景 + 左侧小海报」的老布局。
    private var header: some View {
        return ZStack(alignment: .bottom) {
            if heroPosterURL.isEmpty {
                LinearGradient(
                    colors: [
                        Color(red: 0.11, green: 0.11, blue: 0.13),
                        AppTheme.surface,
                        AppTheme.background
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .overlay {
                    Image(systemName: "film")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(AppTheme.tertiary.opacity(0.7))
                        .padding(.bottom, 36)
                }
                .accessibilityHidden(true)
            } else {
                PosterImage(urlString: heroPosterURL,
                            movie: model.site == nil ? nil : model.movie,
                            cornerRadius: 0, hd: true, heroMode: true,
                            reportLowRes: true, onLowRes: { _ in promoteCover() })
            }

            LinearGradient(stops: [
                .init(color: .black.opacity(0.25), location: 0),
                .init(color: .clear, location: 0.28),
                .init(color: .clear, location: 0.42),
                .init(color: .black.opacity(0.38), location: 0.64),
                .init(color: .black.opacity(0.82), location: 0.84),
                .init(color: AppTheme.background, location: 1)
            ], startPoint: .top, endPoint: .bottom)

            VStack(spacing: 10) {
                Text(displayTitle)
                    .font(.system(size: 27, weight: .heavy))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 2)

                HStack(spacing: 6) {
                    if let score = headerScore {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(AppTheme.gold)
                        Text(score)
                            .font(.system(size: AppTheme.fsLabel, weight: .bold))
                            .foregroundStyle(.white)
                        Text("|").foregroundStyle(.white.opacity(0.35))
                    }
                    Text(displayMetaLine)
                        .font(.system(size: AppTheme.fsLabel, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }

                if !heroFacts.isEmpty {
                    Text(heroFacts)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                if hasOtherRatings {
                    HStack(spacing: 5) {
                        if !model.ratings.imdb.isEmpty {
                            RatingChip(brand: .imdb, value: model.ratings.imdb)
                        }
                        if !model.ratings.rtCritics.isEmpty {
                            RatingChip(brand: .rtCritics, value: model.ratings.rtCritics)
                        }
                        if !model.ratings.rtAudience.isEmpty {
                            RatingChip(brand: .rtAudience, value: model.ratings.rtAudience)
                        }
                        if !model.ratings.trakt.isEmpty {
                            RatingChip(brand: .trakt, value: model.ratings.trakt)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }

                if model.currentGroup != nil {
                    Button {
                        play(resumeExplicitly: (currentResume?.positionMs ?? 0) > 5000)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill").font(.system(size: 13, weight: .bold))
                            Text(playButtonTitle(resume: currentResume))
                                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(AppTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(AppTheme.accent))
                        .shadow(color: AppTheme.accent.opacity(0.34), radius: 16, y: 6)
                        .contentShape(Capsule())
                    }
                    .pressable(0.97)
                    .accessibilityLabel(playButtonTitle(resume: currentResume))
                } else if catalog.isSearching {
                    HStack(spacing: 7) {
                        if catalog.isSearching {
                            ProgressView()
                                .controlSize(.small)
                                .tint(AppTheme.tertiary)
                        } else {
                            Image(systemName: catalog.matches.isEmpty ? "magnifyingglass" : "checkmark.circle")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(pendingPlayText)
                            .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(AppTheme.surface.opacity(0.9)))
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity)
        }
        .frame(height: heroHeight)
        .clipped()
    }

    private var headerScore: String? {
        if !model.ratings.douban.isEmpty { return model.ratings.douban }
        if model.doubanRating > 0 {
            return String(format: "%.1f", model.doubanRating)
        }
        if let work = catalogWork, let rating = work.rating, rating > 0 {
            return String(format: "%.1f", rating)
        }
        return nil
    }

    private var hasOtherRatings: Bool {
        !model.ratings.imdb.isEmpty || !model.ratings.rtCritics.isEmpty
            || !model.ratings.rtAudience.isEmpty || !model.ratings.trakt.isEmpty
    }

    private var heroFacts: String {
        var parts: [String] = []
        if seasonRefs.count > 1 { parts.append("共\(seasonRefs.count)季") }
        if let group = model.currentGroup {
            parts.append("\(group.episodes.count)集")
        } else if let episodes = catalogWork?.episodes, episodes > 0 {
            parts.append("\(episodes)集")
        }
        if !model.movie.remarks.isEmpty { parts.append(model.movie.remarks) }
        return parts.joined(separator: " · ")
    }

    /// 详情头图的高清：先读 `CoverApi.cached`，没有才走封面链（源站升清 → 豆瓣 → 百科 → TVmaze）。
    /// 只跑一轮；`PosterImage` 的低清上报作为触发，和首页 Hero 共用同一套源链。
    private func seedHDCover() {
        let movie = model.movie
        guard hdCoverURL.isEmpty,
              let hit = CoverApi.cached(siteKey: movie.siteKey, vodId: movie.vodId) else { return }
        hdCoverURL = hit.url
    }

    private func promoteCover() {
        let movie = model.movie
        guard hdCoverURL.isEmpty, coverTask == nil else { return }
        coverTask = Task {
            defer { coverTask = nil }
            if let hit = CoverApi.cached(siteKey: movie.siteKey, vodId: movie.vodId) {
                if !Task.isCancelled, model.movie.id == movie.id { hdCoverURL = hit.url }
                return
            }
            var tried = Set<String>()
            for _ in 0..<5 {
                guard !Task.isCancelled else { return }
                guard let candidate = await CoverApi.next(movie, tried: &tried) else { return }
                let resolved = await CoverApi.materialize(movie, candidate, requirePortrait: true, minWidth: 700)
                guard !Task.isCancelled, model.movie.id == movie.id else { return }
                if !resolved.isEmpty {
                    hdCoverURL = resolved
                    return
                }
            }
        }
    }

    /// 单季入口（首页/分类/详情）自动跨源找同系列其它季。
    ///
    /// 2026-11-27 十一改：不再等 `model.load`（含豆瓣/IMDb/RT，可能十几秒），也不要等所有源
    /// 搜索完才更新按钮 —— 先搜当前源，拿到 ≥2 季立刻出按钮；其余源边搜边补。
    private func discoverSeasons() async {
        guard isOnScreen, !Task.isCancelled, seasonRefs.count <= 1 else { return }
        let current = model.movie
        let key = TitleKey.seriesKey(current.name)
        guard key.count >= 2, isLikelySeries(current) else { return }

        // 同一系列在会话内只查一轮；没有多季的结论也缓存，避免每次打开详情都重搜。
        if let cached = SeasonDiscoveryCache.refs(for: key) {
            if cached.count > 1 { seasonRefs = cached }
            return
        }

        let query = TitleKey.displayBase(current.name)
        var found: [Movie] = [current]
        let service = SourceService()

        func publish() {
            guard isOnScreen, !Task.isCancelled else { return }
            let refs = SeriesSeasons.refs(from: found,
                                          seriesKey: key,
                                          preferredSiteKey: current.siteKey)
            if refs.count > 1, refs.count > seasonRefs.count || seasonRefs.isEmpty {
                seasonRefs = refs
            }
        }

        // ① 当前源优先：同一源的搜索通常最快，且最可能包含全部季。
        var searchedKeys = Set<String>()
        if let site = store.site(for: current.siteKey) ?? store.activeSite {
            searchedKeys.insert(site.key)
            if isOnScreen,
               let page = try? await service.search(site: site, keyword: query, page: 1) {
                guard !Task.isCancelled, isOnScreen else { return }
                found.append(contentsOf: page.list)
                publish()
            }
        }

        // ② 其余源并发补，但走**后台队列**：详情/前台搜索优先，
        //    不再让找季把详情页刚发出去的请求挤到后面。
        var sites = store.searchableSites.filter { !searchedKeys.contains($0.key) }
        if sites.isEmpty {
            SeasonDiscoveryCache.store(key, seasonRefs)
            return
        }
        await withTaskGroup(of: [Movie].self) { group in
            for site in sites {
                group.addTask {
                    (try? await service.search(site: site, keyword: query,
                                               page: 1, background: true).list) ?? []
                }
            }
            for await list in group {
                guard !Task.isCancelled, isOnScreen else { return }
                found.append(contentsOf: list)
                publish()
            }
        }
        guard !Task.isCancelled, isOnScreen else { return }
        SeasonDiscoveryCache.store(key, seasonRefs)
    }

    private func isLikelySeries(_ movie: Movie) -> Bool {
        if TitleKey.seasonOf(movie.name) > 0 { return true }
        let type = movie.typeName
        return ["剧", "动漫", "番", "综艺", "真人秀", "脱口秀", "纪录"].contains { type.contains($0) }
    }

    private var currentSeason: Int {
        max(1, TitleKey.seasonOf(model.movie.name, fallback: TitleKey.seasonOf(movie.name)))
    }

    private var seasonMenuButton: some View {
        Menu {
            ForEach(seasonRefs) { ref in
                Button {
                    switchSeason(ref)
                } label: {
                    // 原生 Menu 列表；不用 leading checkmark，避免选中项文字被顶开。
                    // 当前季用品牌色 + 半粗体标识，所有选项左对齐。
                    Text(ref.label)
                        .font(.system(size: AppTheme.fsBody,
                                      weight: ref.season == currentSeason ? .semibold : .regular))
                        .foregroundStyle(ref.season == currentSeason ? AppTheme.accent : AppTheme.text)
                }
                .accessibilityAddTraits(ref.season == currentSeason ? .isSelected : [])
            }
        } label: {
            Image(systemName: "rectangle.stack.fill")
                .foregroundStyle(AppTheme.glassText)
        }
        .compatMenuOrderFixed()
        .accessibilityIdentifier("detail-seasons")
        .accessibilityLabel("切换季，当前第\(currentSeason)季")
    }

    private func switchSeason(_ ref: SeasonRef) {
        guard ref.season != currentSeason else { return }
        model.replace(movie: ref.movie,
                      site: store.site(for: ref.movie.siteKey) ?? store.activeSite)
        Task { await model.load(store: store) }
    }

    private var metaLine: String {
        var parts: [String] = []
        if !model.movie.year.isEmpty { parts.append(model.movie.year) }
        if !model.movie.area.isEmpty { parts.append(model.movie.area) }
        if !model.movie.typeName.isEmpty { parts.append(model.movie.typeName) }
        return parts.joined(separator: " · ")
    }

    private var currentResume: ResumeSpot? {
        store.resume(movie: model.movie, episodeIndex: model.episodeIndex)
    }

    /// 手动标记「已看过」：只影响推荐池，不影响播放/续播。
    private func playButtonTitle(resume: ResumeSpot?) -> String {
        if let resume, resume.positionMs > 5000 {
            return "继续播放 · 上次看到 \(TitleMeta.durationText(resume.positionMs / 1000))"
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

    private func play(resumeExplicitly: Bool = false) {
        // 页面已经退场（典型的：左滑返回/系统返回的同一帧里，某个延迟回调才走到这里）：
        // 绝不能再起播，否则播放器会盖在上一页上。
        guard isOnScreen else { return }
        guard let request = model.makeRequest() else {
            dialogs.showAlert(title: "无法播放", message: model.errorText ?? "该片源没有返回可播放的线路")
            return
        }
        // 用户手动点播也算「已经播过」：从播放器返回详情页时，`.task` 会重跑，
        // 没有这个标记且开着「详情页自动起播」的话会立刻再次弹出播放器。
        model.didAutoPlay = true
        let explicitResume = resumeExplicitly ? currentResume?.positionMs ?? 0 : 0
        store.recordOpen(movie: model.movie, episodeIndex: model.episodeIndex,
                         episodeName: model.currentEpisode?.name ?? "")
        playback.start(request: request,
                       resumeAt: explicitResume > 5000 ? explicitResume / 1000 : nil)
    }

    // MARK: 线路 / 选集

    /// 线路切换：放在「选集」标题同一行右侧，纯文字 + 下拉，无底色。
    private var lineMenu: some View {
        Menu {
            ForEach(Array(model.groups.enumerated()), id: \.offset) { index, group in
                Button {
                    model.selectGroup(index)
                } label: {
                    if index == model.groupIndex {
                        Label(group.from, systemImage: "checkmark")
                    } else {
                        Text(group.from)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("来源 · \(model.currentGroup?.from ?? "线路")")
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppTheme.accent)
            .contentShape(Rectangle())
        }
        .compatMenuOrderFixed()
        .accessibilityLabel("切换线路")
    }

    private func episodeGrid(_ group: PlayGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("选集")
                    .font(.system(size: AppTheme.fsTitle, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                Text("\(group.episodes.count) 集")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                Spacer()
                if group.episodes.count > 30 {
                    Text("当前第 \(model.episodeIndex + 1) 集")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                }
                if let group = model.currentGroup {
                    if model.groups.count > 1 {
                        lineMenu
                    } else {
                        Text("来源 · \(group.from)")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.secondary)
                            .lineLimit(1)
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64, maximum: 92), spacing: 8)], spacing: 8) {
                ForEach(Array(group.episodes.enumerated()), id: \.element.id) { index, episode in
                    let selected = index == model.episodeIndex
                    let watched = isEpisodeWatched(index)
                    Button {
                        model.episodeIndex = index
                        if store.settings.autoPlayOnDetail { play() }
                    } label: {
                        Text(episode.name)
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? AppTheme.onAccent : AppTheme.text)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                                    .fill(selected ? AppTheme.accent : AppTheme.surfaceRaised)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                                    .strokeBorder(selected ? Color.clear : AppTheme.divider, lineWidth: 0.5)
                            )
                            .overlay(alignment: .topTrailing) {
                                // 已看过（有进度）的集数只打一个小圆点，不再显示时间；
                                // 「上次看到几分几秒」只在选中后显示在上方播放按钮里。
                                if watched {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(selected ? AppTheme.onAccent : AppTheme.accent)
                                        .padding(5)
                                }
                            }
                    }
                    .pressable(0.94)
                    .accessibilityLabel("第\(index + 1)集 \(episode.name)")
                    .accessibilityValue(watched ? "已看过" : "")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 16)
    }

    /// 这一集是否看过（历史最后观看的一集，或该集有续播点）。
    private func isEpisodeWatched(_ index: Int) -> Bool {
        if let history = store.history.first(where: { $0.movie.identity == model.movie.identity }),
           history.episodeIndex == index, history.positionMs > 0 {
            return true
        }
        if let spot = store.resume(movie: model.movie, episodeIndex: index), spot.positionMs > 0 {
            return true
        }
        return false
    }

    // MARK: 简介

    /// 只在 4 行装不下时才显示「展开全部」；用实际卡片宽度测量，不看字数猜。
    private func summaryNeedsExpansion(_ text: String) -> Bool {
        guard summaryWidth > 1 else { return false }
        let font = UIFont.systemFont(ofSize: AppTheme.fsBody)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let width = max(1, summaryWidth - 28) // 卡片左右各 14pt padding
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: style],
            context: nil
        )
        let collapsed = ceil(font.lineHeight * 4 + 4 * 3)
        return rect.height > collapsed + 1
    }

    @ViewBuilder
    private var summaryBlock: some View {
        let text = TitleMeta.cleanedSummary(catalogIntro ?? model.displaySummary)
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "简介")
                VStack(alignment: .leading, spacing: 8) {
                    Text(text)
                        .font(.system(size: AppTheme.fsBody))
                        .foregroundStyle(AppTheme.secondary)
                        .lineSpacing(4)
                        .lineLimit(summaryExpanded ? nil : 4)
                    if summaryNeedsExpansion(text) {
                        Button(summaryExpanded ? "收起" : "展开全部") {
                            withAnimation(.easeInOut(duration: 0.22)) { summaryExpanded.toggle() }
                        }
                        .font(.system(size: AppTheme.fsLabel, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { summaryWidth = proxy.size.width }
                            .onChangeCompat(of: proxy.size.width) { width in summaryWidth = width }
                    }
                )
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous).fill(AppTheme.surfaceRaised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
                        .strokeBorder(AppTheme.divider, lineWidth: 0.5)
                )
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: 页内找源

    /// 目录详情页的中间态：搜索进度、已找到的来源、无结果时的重试/手动选源。
    private var catalogSearchBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if catalog.isSearching {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AppTheme.accent)
                } else if catalog.matches.isEmpty {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiary)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.green)
                }
                Text(catalogStatusTitle)
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                Spacer(minLength: 6)
                if catalog.total > 0 {
                    Text("\(catalog.tried)/\(catalog.total)")
                        .font(.system(size: AppTheme.fsLabel))
                        .foregroundStyle(AppTheme.tertiary)
                        .monospacedDigit()
                }
            }

            if let value = catalog.progressValue {
                ProgressView(value: value)
                    .tint(AppTheme.accent)
                    .accessibilityLabel("片源搜索进度")
            } else if catalog.isSearching {
                ProgressView()
                    .tint(AppTheme.accent)
            }

            Text(catalogDetailText)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.secondary)
                .lineLimit(2)

            if !catalog.matches.isEmpty {
                VStack(spacing: 7) {
                    ForEach(catalog.matches) { match in
                        Button {
                            selectMatch(match)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(AppTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(catalogSiteName(match))
                                        .font(.system(size: AppTheme.fsBody, weight: .medium))
                                        .foregroundStyle(AppTheme.text)
                                        .lineLimit(1)
                                    Text(match.movie.name)
                                        .font(.system(size: AppTheme.fsCaption))
                                        .foregroundStyle(AppTheme.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Text("\(Int(match.score * 100))%")
                                    .font(.system(size: AppTheme.fsCaption, weight: .semibold))
                                    .foregroundStyle(match.score >= 0.75 ? AppTheme.green : AppTheme.yellow)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                                    .fill(AppTheme.surface)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if catalog.didFinish && catalog.matches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if let work = catalogWork {
                        Button {
                            store.toggleWatchlist(work)
                            dialogs.showToast(store.isInWatchlist(work) ? "已加入想看" : "已从想看移除",
                                              icon: "bookmark")
                        } label: {
                            Text(store.isInWatchlist(work) ? "已加入想看" : "加入想看")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.onAccent)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 44)
                                .background(AppTheme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Text("也可以重新搜索，或手动选择一个片源。")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.secondary)
                    HStack(spacing: 8) {
                        Button("重新搜索") {
                            restartCatalogSearch()
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.secondary)

                        Button("手动选源") {
                            showManualResolve = true
                        }
                        .buttonStyle(.bordered)
                        .tint(AppTheme.secondary)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
                .fill(AppTheme.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
                .strokeBorder(AppTheme.divider, lineWidth: 0.5)
        )
        .padding(.horizontal, 16)
    }

    private var catalogStatusTitle: String {
        if !catalog.matches.isEmpty { return "已找到可播放源" }
        if catalog.didFinish { return "没有找到可播放源" }
        return "正在查找可播放源"
    }

    private var pendingPlayText: String {
        if !catalog.matches.isEmpty { return "正在读取播放线路…" }
        if catalog.didFinish { return "没有找到可播放源" }
        return "正在查找可播放源…"
    }

    private var catalogDetailText: String {
        if !catalog.matches.isEmpty {
            if model.site != nil && model.groups.isEmpty {
                return "正在读取播放线路，稍等片刻…"
            }
            return "已找到 \(catalog.matches.count) 个来源，点击可切换。"
        }
        if catalog.didFinish {
            if catalog.failed > 0 {
                return "已检查 \(catalog.tried) 个来源，其中 \(catalog.failed) 个暂时无法连接。"
            }
            return "已检查 \(catalog.tried) 个源，暂时没有匹配。"
        }
        if let running = catalog.running.first {
            return "正在查 \(running) · 已检查 \(catalog.tried)/\(catalog.total)"
        }
        return "正在准备片源列表…"
    }

    private var catalogEpisodeSkeleton: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionTitle(title: "选集")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                ForEach(0..<8, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(AppTheme.skeleton)
                        .frame(height: 34)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func catalogSiteName(_ match: CatalogResolver.Match) -> String {
        store.site(for: match.siteKey)?.presentableName ?? match.siteKey
    }

    private func resolveCatalog() async {
        guard let work = catalogWork else { return }
        await loadCatalogTranslation(work)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-slowDetailResolution") {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        #endif
        let sites = store.resolveSites
        let batchSize = max(2, min(16, store.settings.searchConcurrency))
        await catalog.resolve(sites: sites, batchSize: batchSize)
    }

    private func restartCatalogSearch() {
        catalog.reset()
        adoptedMatchID = nil
        model.cancel()
        catalogTask?.cancel()
        catalogTask = Task { await resolveCatalog() }
    }

    private func selectMatch(_ match: CatalogResolver.Match) {
        guard model.site == nil || model.movie.id != match.movie.id else { return }
        adoptedMatchID = match.id
        var selected = match.movie
        if let work = catalogWork {
            if selected.pic.isEmpty { selected.pic = work.poster }
            if selected.content.isEmpty { selected.content = catalogIntro ?? work.intro }
            if selected.year.isEmpty, let year = work.year { selected.year = String(year) }
            if selected.area.isEmpty { selected.area = work.regions.first ?? "" }
            if selected.typeName.isEmpty { selected.typeName = work.kind.displayName }
        }
        let site = store.site(for: match.siteKey) ?? store.activeSite
        model.replace(movie: selected, site: site)
        seedHDCover()
        Task { await loadAdoptedDetail() }
    }

    private func loadAdoptedDetail() async {
        await model.load(store: store)
        guard !Task.isCancelled, isOnScreen else { return }
        if store.settings.autoPlayOnDetail, !model.didAutoPlay {
            model.didAutoPlay = true
            play()
        }
        if model.didLoadCore {
            startSeasonDiscoveryIfNeeded()
        }
    }

    private func loadCatalogTranslation(_ work: CatalogWork) async {
        if work.titleIsTranslated,
           let cached = await TranslationService.shared.cached(work.title, kind: "title") {
            catalogTitle = cached
        }
        if work.introIsTranslated, !work.intro.isEmpty,
           let cached = await TranslationService.shared.cached(work.intro, kind: "intro") {
            catalogIntro = cached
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

}

private struct DetailNoSourceView: View {
    var message: String
    var watchlistTitle: String?
    var canRetry: Bool
    var canManualResolve: Bool
    var onRetry: () -> Void
    var onManualResolve: () -> Void
    var onWatchlist: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.slash")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(AppTheme.tertiary)
            Text("暂时无法播放")
                .font(.headline)
                .foregroundStyle(AppTheme.text)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)

            if let watchlistTitle {
                Button(watchlistTitle, action: onWatchlist)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(AppTheme.accent, in: Capsule())
                    .buttonStyle(.plain)
                    .padding(.top, 2)
            } else if canRetry {
                Button("重新搜索", action: onRetry)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(AppTheme.accent, in: Capsule())
                    .buttonStyle(.plain)
                    .padding(.top, 2)
            }

            if watchlistTitle != nil {
                HStack(spacing: 10) {
                    if canRetry {
                        secondaryButton("重新搜索", action: onRetry)
                    }
                    if canManualResolve {
                        secondaryButton("手动选源", action: onManualResolve)
                    }
                }
            } else if canManualResolve {
                secondaryButton("手动选源", action: onManualResolve)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
                .fill(AppTheme.surface)
        )
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.body.weight(.medium))
            .foregroundStyle(AppTheme.text)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
            .background(AppTheme.controlBackground, in: Capsule())
            .buttonStyle(.plain)
    }
}

private struct DetailLoadingPlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var heroHeight: CGFloat
    var canManualResolve: Bool
    var onManualResolve: () -> Void
    @State private var slowStage = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let phase: CGFloat? = reduceMotion ? nil : sweepPhase(at: timeline.date)
            VStack(alignment: .leading, spacing: 18) {
                ZStack(alignment: .bottom) {
                    DetailPlaceholderArtwork()
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.52),
                        .init(color: .black.opacity(0.34), location: 0.72),
                        .init(color: .black.opacity(0.76), location: 0.88),
                        .init(color: AppTheme.background, location: 1)
                    ], startPoint: .top, endPoint: .bottom)

                    VStack(spacing: 10) {
                        DetailShimmerBar(width: 210, height: 26, phase: phase)
                        HStack(spacing: 8) {
                            DetailShimmerBar(width: 48, height: 12, phase: phase)
                            DetailShimmerBar(width: 78, height: 12, phase: phase)
                            DetailShimmerBar(width: 54, height: 12, phase: phase)
                        }
                        DetailShimmerBar(width: 146, height: 10, phase: phase)
                        DetailShimmerBar(height: 48, phase: phase)
                            .padding(.top, 4)
                        if slowStage >= 1 {
                            Text("正在查找播放来源")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        if slowStage >= 2, canManualResolve {
                            Button("手动选源", action: onManualResolve)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
                .frame(height: heroHeight)
                .clipped()

                VStack(alignment: .leading, spacing: 10) {
                    DetailShimmerBar(width: 88, height: 17, phase: phase)
                    DetailShimmerBar(height: 12, phase: phase)
                    DetailShimmerBar(width: 264, height: 12, phase: phase)
                    DetailShimmerBar(width: 188, height: 12, phase: phase)
                }
                .padding(.horizontal, 16)

                VStack(alignment: .leading, spacing: 10) {
                    DetailShimmerBar(width: 56, height: 17, phase: phase)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                        ForEach(0..<6, id: \.self) { _ in
                            DetailShimmerBar(height: 34, phase: phase)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(slowStage >= 1 ? "正在查找播放来源" : "正在加载节目信息")
        .accessibilityIdentifier("detail-loading")
        .task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            slowStage = 1
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            slowStage = 2
        }
    }

    private func sweepPhase(at date: Date) -> CGFloat {
        let cycle = 1.45
        return CGFloat(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle)
    }
}

private struct DetailPlaceholderArtwork: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glow = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [
                Color(red: 0.11, green: 0.12, blue: 0.16),
                Color(red: 0.065, green: 0.07, blue: 0.09),
                AppTheme.background
            ], startPoint: .top, endPoint: .bottom)

            RadialGradient(colors: [
                AppTheme.accent.opacity(glow ? 0.16 : 0.08),
                .clear
            ], center: UnitPoint(x: 0.5, y: 0.38), startRadius: 8, endRadius: 280)

            ZStack {
                RoundedRectangle(cornerRadius: 27, style: .continuous)
                    .fill(LinearGradient(colors: [
                        Color.white.opacity(0.11),
                        Color.white.opacity(0.035)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 158, height: 224)
                    .overlay {
                        RoundedRectangle(cornerRadius: 27, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.36), radius: 24, y: 12)

                Image(systemName: "film")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Color.white.opacity(0.22))
            }
            .offset(y: -56)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                glow = true
            }
        }
    }
}

private struct DetailShimmerBar: View {
    var width: CGFloat?
    var height: CGFloat
    var phase: CGFloat?

    var body: some View {
        Capsule(style: .continuous)
            .fill(AppTheme.surfaceRaised)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .overlay {
                if let phase {
                    GeometryReader { proxy in
                        let highlightWidth = max(46, proxy.size.width * 0.48)
                        let travel = proxy.size.width + highlightWidth
                        LinearGradient(colors: [
                            Color.white.opacity(0),
                            Color.white.opacity(0.20),
                            Color.white.opacity(0)
                        ], startPoint: .leading, endPoint: .trailing)
                        .frame(width: highlightWidth)
                        .offset(x: -highlightWidth + phase * travel)
                    }
                    .clipShape(Capsule(style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - 换源

private struct SourceSwitchRow: Identifiable {
    var site: Site
    var movies: [Movie] = []
    var loading = true
    var error: String?
    /// 本次搜索实测的延迟 / 历史抽样吞吐（来自健康库）。
    /// ★2026-12-01 用户要求：换源列表要能看到延迟与速率，方便判断选哪个。
    var latencyMs: Int?
    var throughputKBps: Double?

    var id: String { site.key }

    /// 行副标题里的测速摘要（「1.2 MB/s · 320ms」），与「切换片源」面板同一套格式。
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

struct SourceSwitchSheet: View {
    var movie: Movie
    var onPick: (Movie) -> Void

    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var siteFilter = ""
    @State private var rows: [SourceSwitchRow] = []
    @State private var loading = false
    @State private var generation = 0

    var body: some View {
        CompatNavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.tertiary)
                    // 这里只筛选**片源名称**；节目搜索始终用当前节目的名字在后台进行。
                    TextField("搜索片源名称", text: $siteFilter)
                        .font(.system(size: AppTheme.fsSubtitle))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if loading { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous).fill(AppTheme.controlBackground))
                .padding(16)

                if visibleRows.isEmpty {
                    if loading {
                        VStack(spacing: 10) {
                            ProgressView().tint(AppTheme.accent)
                            Text("正在搜索可用片源…")
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        EmptyStateView(icon: "arrow.triangle.2.circlepath",
                                       title: siteFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? "没有找到其他来源" : "没有匹配的片源名称",
                                       message: siteFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? "换一段更短的关键词试试" : "换个片源名称关键词试试")
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visibleRows) { row in
                                sourceHeader(row)
                                ForEach(row.movies) { item in
                                    movieRow(item)
                                }
                                RowDivider().padding(.leading, 16)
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
        .compatPresentationDetents([.medium, .large])
    }

    /// 只显示真正搜到内容、且片源名称命中筛选的源；无结果/失败的源不占列表。
    private var visibleRows: [SourceSwitchRow] {
        let query = siteFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter {
            guard !$0.movies.isEmpty else { return false }
            guard !query.isEmpty else { return true }
            return $0.site.presentableName.localizedStandardContains(query)
        }
    }

    private func sourceHeader(_ row: SourceSwitchRow) -> some View {
        HStack(spacing: 8) {
            Text(row.site.presentableName)
                .font(.system(size: AppTheme.fsBody, weight: .semibold))
                .foregroundStyle(AppTheme.text)
            Text("\(row.movies.count) 个结果")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
            Spacer()
            // 延迟 / 速率：数值来自本次搜索的实测延迟 + 健康库里最近一次抽样吞吐。
            if let speed = row.speedText {
                Text(speed)
                    .font(.system(size: AppTheme.fsBadge).monospacedDigit())
                    .foregroundStyle(AppTheme.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private func movieRow(_ item: Movie) -> some View {
        VStack(spacing: 0) {
        Button {
            onPick(item)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                PosterImage(urlString: item.pic, movie: item, thumbnail: true)
                    .frame(width: 48, height: 68)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.system(size: AppTheme.fsBody, weight: .medium))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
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
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        RowDivider().padding(.leading, 74)
        }
    }

    private func search() async {
        generation += 1
        let token = generation
        // 换源永远是按**当前节目名**去各源检索；输入框只做片源名称筛选，不参与检索词。
        let query = movie.name
        let sites = store.playableSites.filter { !$0.isEmby }
        // 先把源列表本身铺出来，再逐个填结果；不再等所有源搜完才显示。
        // 测速列先用健康库里的历史值垫底（搜索返回后会刷新成实测值）。
        rows = sites.map { site in
            let record = SourceHealthStore.shared.record(for: site.key)
            return SourceSwitchRow(site: site,
                                   latencyMs: record?.latencyMs,
                                   throughputKBps: record?.throughputKBps)
        }
        loading = true
        await withTaskGroup(of: (String, Result<[Movie], Error>).self) { group in
            for site in sites {
                group.addTask {
                    do {
                        let page = try await SourceService().search(site: site, keyword: query, page: 1)
                        return (site.key, .success(page.list))
                    } catch {
                        return (site.key, .failure(error))
                    }
                }
            }
            for await (key, result) in group {
                guard token == generation else { return }
                guard let index = rows.firstIndex(where: { $0.site.key == key }) else { continue }
                rows[index].loading = false
                // 每次搜索成功都会经 `SourceService.scheduled` 把实测延迟写进健康库，
                // 这里直接回读，保证显示的就是「刚才这一搜」的真实耗时。
                let record = SourceHealthStore.shared.record(for: key)
                rows[index].latencyMs = record?.latencyMs
                rows[index].throughputKBps = record?.throughputKBps
                switch result {
                case .success(let list):
                    rows[index].movies = list
                case .failure(let error):
                    rows[index].error = error.localizedDescription
                }
            }
        }
        if token == generation { loading = false }
    }
}
