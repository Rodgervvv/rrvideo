import SwiftUI

struct SearchGroup: Identifiable, Sendable {
    let key: String
    let title: String
    let movies: [Movie]
    /// 下面四个字段在分组时一次算好，避免每行 body 重算（尤其是 TitleMeta.year）。
    let representative: Movie
    let siteCount: Int
    let sourceTags: [String]
    let maxYear: Int

    var id: String { key }

    init(key: String, title: String, movies: [Movie], siteNames: [String: String]) {
        self.key = key
        self.title = title
        self.movies = movies

        var best = movies.first ?? Movie()
        var bestScore = Int.min
        var bestYear = 0
        var highestYear = 0
        var seenSites = Set<String>()
        var tags: [String] = []

        for movie in movies {
            let year = TitleMeta.year(movie)
            if year > highestYear { highestYear = year }
            let score = (movie.pic.isEmpty ? 0 : 2) + (year > 0 ? 1 : 0)
            if score > bestScore || (score == bestScore && year > bestYear) {
                best = movie
                bestScore = score
                bestYear = year
            }
            if !movie.siteKey.isEmpty, seenSites.insert(movie.siteKey).inserted, tags.count < 3 {
                tags.append(siteNames[movie.siteKey] ?? movie.siteKey)
            }
        }

        representative = best
        siteCount = Set(movies.map(\.siteKey)).count
        sourceTags = tags
        maxYear = highestYear
    }

}

enum SearchSort: String, CaseIterable {
    case relevance = "默认"
    case latest = "最新"
    case name = "名称"
}

@MainActor
final class SearchModel: ObservableObject {
    @Published private(set) var siteResults: [String: [Movie]] = [:]
    @Published private(set) var siteErrors: [String: String] = [:]
    @Published private(set) var isSearching = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1
    @Published private(set) var didSearch = false
    /// 本次搜索实际使用的源快照：视图不要在 body 里重复跑 SourcePlanner。
    @Published private(set) var queriedSites: [Site] = []
    /// 分组结果在后台构建，视图只读缓存，不在 body 里重算。
    @Published private(set) var grouped: [SearchGroup] = []

    private let service = SourceService()
    private var cache: [String: [String: [Movie]]] = [:]
    private var generation = 0

    /// 流式结果先写这里，再按 ~80ms 合并推给 UI，避免每个源都触发整页重建。
    private var workingResults: [String: [Movie]] = [:]
    private var siteNames: [String: String] = [:]
    private var publishTask: Task<Void, Never>?
    private var groupTask: Task<Void, Never>?
    private var backgroundTask: Task<Void, Never>?
    private var groupRevision = 0
    private var sortedCache: [SearchSort: (revision: Int, groups: [SearchGroup])] = [:]

    var totalCount: Int { siteResults.values.reduce(0) { $0 + $1.count } }

    func search(keyword: String, sites: [Site], append: Bool = false) async {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            reset()
            return
        }
        if !append {
            generation += 1
            let token = generation
            cancelPendingWork()
            queriedSites = sites
            siteNames = Dictionary(sites.map { ($0.key, $0.name) },
                                   uniquingKeysWith: { first, _ in first })
            if let cached = cache[trimmed] {
                workingResults = cached
                siteResults = cached
                siteErrors = [:]
                didSearch = true
                isSearching = false
                page = 1
                scheduleGroupRebuild()
                // 命中缓存仍后台刷新一次，保持结果新鲜；但转场/关闭时要能取消。
                backgroundTask = Task { [weak self] in
                    guard let self else { return }
                    await self.refreshInBackground(keyword: trimmed, sites: sites, token: token)
                }
                return
            }
            isSearching = true
            workingResults = [:]
            siteResults = [:]
            siteErrors = [:]
            page = 1
            pageCount = 1
            didSearch = true
            grouped = []
            groupRevision += 1
            sortedCache.removeAll()
            await fetch(keyword: trimmed, sites: sites, pageToLoad: 1,
                        append: false, token: token)
            guard token == generation else { return }
            isSearching = false
            scheduleGroupRebuild()
        } else {
            guard !isLoadingMore, page < pageCount else { return }
            isLoadingMore = true
            await fetch(keyword: trimmed, sites: sites, pageToLoad: page + 1,
                        append: true, token: generation)
            isLoadingMore = false
        }
    }

    /// 关闭搜索页 / 进入详情前调用：让在途结果不再回写，并取消后台刷新。
    func cancelAll() {
        generation += 1
        cancelPendingWork()
        isSearching = false
        isLoadingMore = false
    }

    func reset() {
        generation += 1
        cancelPendingWork()
        workingResults = [:]
        siteResults = [:]
        siteErrors = [:]
        isSearching = false
        isLoadingMore = false
        didSearch = false
        page = 1
        pageCount = 1
        queriedSites = []
        siteNames = [:]
        grouped = []
        groupRevision += 1
        sortedCache.removeAll()
    }

    private func cancelPendingWork() {
        publishTask?.cancel()
        publishTask = nil
        groupTask?.cancel()
        groupTask = nil
        backgroundTask?.cancel()
        backgroundTask = nil
    }

    private func fetch(keyword: String, sites: [Site], pageToLoad: Int,
                       append: Bool, token: Int) async {
        // ★流式上屏（用户 2026-11-26：「搜多少动态显示多少」）：
        //   每拿到一个源就先写 workingResults，再由 scheduleResultPublish()
        //   以 ~80ms 合并上屏；不要退回「全部攒完再赋值」。
        if !append {
            workingResults = [:]
            siteResults = [:]
            siteErrors = [:]
        }
        var maxPage = append ? pageCount : 1

        await withTaskGroup(of: (String, Result<VideoPage, Error>).self) { group in
            for site in sites {
                group.addTask { [service] in
                    do {
                        let result = try await service.search(site: site, keyword: keyword, page: pageToLoad)
                        return (site.key, .success(result))
                    } catch {
                        return (site.key, .failure(error))
                    }
                }
            }
            for await (key, result) in group {
                guard token == generation, !Task.isCancelled else { return }
                switch result {
                case .success(let pageResult):
                    let incoming = pageResult.list.filter { !$0.name.isEmpty }
                    if append {
                        var existing = workingResults[key] ?? []
                        let ids = Set(existing.map(\.id))
                        existing.append(contentsOf: incoming.filter { !ids.contains($0.id) })
                        workingResults[key] = existing
                    } else {
                        workingResults[key] = incoming
                    }
                    if pageResult.pageCount > maxPage { maxPage = pageResult.pageCount }
                case .failure(let error):
                    siteErrors[key] = error.localizedDescription
                }
                scheduleResultPublish()
            }
        }

        guard token == generation, !Task.isCancelled else { return }
        page = pageToLoad
        pageCount = max(1, maxPage)
        if !append { cache[keyword] = workingResults }
    }

    private func scheduleResultPublish() {
        guard publishTask == nil else { return }
        publishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, !Task.isCancelled else { return }
            self.publishTask = nil
            self.siteResults = self.workingResults
            self.scheduleGroupRebuild()
        }
    }

    private func scheduleGroupRebuild() {
        groupTask?.cancel()
        let snapshot = workingResults
        let names = siteNames
        let token = generation
        groupTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            let groups = await Task.detached(priority: .userInitiated) {
                Self.buildGroups(from: snapshot, siteNames: names)
            }.value
            guard let self, !Task.isCancelled, token == self.generation else { return }
            self.groupTask = nil
            self.grouped = groups
            self.groupRevision += 1
            self.sortedCache.removeAll()
        }
    }

    nonisolated private static func buildGroups(from results: [String: [Movie]],
                                                siteNames: [String: String]) -> [SearchGroup] {
        var buckets: [String: [Movie]] = [:]
        for (_, movies) in results {
            for movie in movies {
                // 2026-11-27 十改：搜索页**不合并多季**。
                // 基名相同但季号不同的条目各占一行；同季跨源仍合并。
                let base = TitleKey.seriesKey(movie.name)
                let season = max(0, TitleKey.seasonOf(movie.name))
                let key = base.isEmpty ? movie.id : "\(base)#\(season)"
                buckets[key, default: []].append(movie)
            }
        }
        return buckets.map { key, movies in
            SearchGroup(key: key,
                        title: movies.first?.name ?? key,
                        movies: movies,
                        siteNames: siteNames)
        }
    }

    func groups(for sort: SearchSort) -> [SearchGroup] {
        if let cached = sortedCache[sort], cached.revision == groupRevision {
            return cached.groups
        }
        var list = grouped
        switch sort {
        case .relevance:
            list.sort { $0.movies.count > $1.movies.count }
        case .latest:
            list.sort { $0.maxYear > $1.maxYear }
        case .name:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        sortedCache[sort] = (groupRevision, list)
        return list
    }

    private func refreshInBackground(keyword: String, sites: [Site], token: Int) async {
        var merged: [String: [Movie]] = [:]
        // 后台刷新让路：走后端（探活）队列，详情/前台搜索优先。
        await withTaskGroup(of: (String, [Movie]).self) { group in
            for site in sites {
                group.addTask { [service] in
                    let result = try? await service.search(site: site, keyword: keyword,
                                                           page: 1, background: true)
                    return (site.key, result?.list.filter { !$0.name.isEmpty } ?? [])
                }
            }
            for await (key, movies) in group {
                guard token == generation, !Task.isCancelled else { return }
                if !movies.isEmpty { merged[key] = movies }
            }
        }
        guard token == generation, !Task.isCancelled, !merged.isEmpty else { return }
        workingResults = merged
        siteResults = merged
        cache[keyword] = merged
        scheduleGroupRebuild()
    }
}

/// 搜索行玻璃底：iOS 26+ 交给系统 Liquid Glass（与 Theme/Category 的既有用法一致），
/// iOS 17–25 退回 `.ultraThinMaterial` + 细描边。两者都不写死背景色，
/// 让搜索框与取消钮在同一 sheet 材质上呈现一致的原生通透感。
private struct SearchGlassCapsule: ViewModifier {
    var interactive: Bool = true

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content.glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: Capsule()
            )
        } else {
            content
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().fill(AppTheme.glassThin))
                .overlay(Capsule().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
        }
        #else
        content
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().fill(AppTheme.glassThin))
            .overlay(Capsule().strokeBorder(AppTheme.glassLine, lineWidth: 0.5))
        #endif
    }
}

/// 搜索页（2026-11-29 重构定稿）。
///
/// 用户路径不变：首页右上角「搜索」→ sheet 弹出 → 输入即搜（流式上屏）→
/// 点结果 = 收起搜索页 + 详情压到首页栈。
///
/// ★本轮重构（用户反馈「关闭按钮、上下滑、布局间隙的响应都有问题」，同日三改：
///   关闭钮与搜索框同行常驻、取消=关整个弹窗）：
///   - 搜索行手搭原生组件（放大镜 + TextField + 常驻「取消」）——`.searchable` 在
///     iOS 26.x 会把 toolbar 关闭钮拆到搜索框上方单独一行，且无法跨版本保证
///     「右侧常驻关闭」与搜索框同行。
///   - 关闭职责分离：系统「取消」只收键盘；导航栏常驻「关闭」按钮关页；下拉手势兜底。
///   - 上下滑全部交给原生：删掉整页 `simultaneousGesture(DragGesture)`（抢手势、迟滞的根源），
///     结果区换 **`List`**（原生滚动物理 + `scrollDismissesKeyboard`）。
///   - 布局间隙：搜索栏归导航栏，行高归 List，不再手工补高度。
///   - `SearchModel`（流式上屏 / 缓存 / 分页）是刚修好的，不动。
struct SearchView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SearchModel()

    @State private var query = ""
    @State private var mode: Mode = .grouped
    @State private var sort: SearchSort = .relevance
    /// 搜索框焦点（原生 FocusState）：键盘弹出/收起、自动聚焦都由它驱动。
    @FocusState private var fieldFocused: Bool
    /// macOS：侧栏点「搜索」或按 ⌘2 时递增，用来把焦点抢到搜索框。
    var focusRequest: Int = 0

    private enum Mode: String, CaseIterable {
        case grouped = "按片"
        case source = "按源"
    }

    var body: some View {
        page
            .navigationBarTitleDisplayMode(.inline)
            // 顶行就是搜索行，系统导航栏（空行）整个隐藏，不留白。
            .toolbarHiddenMacSafe(.navigationBar)
            .task(id: query) {
                let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !keyword.isEmpty else {
                    model.reset()
                    return
                }
                try? await Task.sleep(nanoseconds: 360_000_000)
                guard !Task.isCancelled else { return }
                await model.search(keyword: keyword, sites: store.searchableSites)
            }
            .onChange(of: mode) { _, _ in fieldFocused = false }
            .onChange(of: sort) { _, _ in fieldFocused = false }
            .onAppear {
                // sheet 上屏后自动聚焦。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    fieldFocused = true
                }
            }
            // macOS：侧栏「搜索」/ ⌘2 每次都重新抢焦点（页面已经停在搜索时也要生效）。
            .onChange(of: focusRequest) { _, _ in
                fieldFocused = true
            }
            .onDisappear {
                // sheet 关闭/被转场时，别让后台刷新和分组构建继续跑。
                model.cancelAll()
            }
    }

    private var page: some View {
        VStack(spacing: 0) {
            searchHeader
            if model.didSearch {
                resultsHeader
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppTheme.background.ignoresSafeArea())
    }

    // MARK: 搜索行（2026-11-29 三改定稿）

    // ★不再用 `.searchable`：系统搜索抽屉在 iOS 26.x 会把 toolbar 关闭钮拆到
    //   搜索框**上方单独一行**（用户看到的「搜索栏顶部的关闭按钮」），且
    //   「右侧常驻关闭」无法跨版本稳定落在搜索框同一行。
    //   这里手搭一行**原生组件**：放大镜 + TextField + 常驻「取消」——
    //   聚焦/非聚焦布局一致；「取消」= 关掉整个搜索弹窗；下滑手势同样可关。
    private var searchHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppTheme.tertiary)
                TextField("搜索影片、演员或导演", text: $query)
                    .font(.system(size: AppTheme.fsBody))
                    .foregroundStyle(AppTheme.text)
                    .focused($fieldFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { fieldFocused = false }
                    .accessibilityIdentifier("search-field")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .modifier(SearchGlassCapsule())

            Button {
                close()
            } label: {
                Text("取消")
                    .font(.system(size: AppTheme.fsBody))
                    .foregroundStyle(AppTheme.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(SearchGlassCapsule())
            .accessibilityIdentifier("search-close")
            .accessibilityLabel("关闭搜索页")
        }
        // sheet 顶部的系统 drag indicator 浮在 safe area 上沿之上、并不占布局，
        // 所以从 safe area 起再留 24pt（实测 12pt 时指示条会压在搜索框上沿），
        // 整行才不会和它/上方横条叠在一起。导航栏已隐藏，不再叠加工具栏高度。
        .padding(.horizontal, 16)
        .padding(.top, 24)
    }

    @ViewBuilder
    private var resultsHeader: some View {
        HStack(spacing: 8) {
            if model.isSearching {
                ProgressView().controlSize(.small).tint(AppTheme.tertiary)
            }
            // 搜索中也要显示已经回来的条数 —— 否则「边搜边显示」看起来像没生效。
            Text(resultSummary)
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(AppTheme.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 4)

            // ★「按片/按源」与「排序」并排、同款胶囊菜单（用户 2026-11-26 要求）。
            chipMenu(title: mode.rawValue, icon: "rectangle.split.2x1") {
                Picker("展示", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }
            }
            chipMenu(title: sort.rawValue, icon: "arrow.up.arrow.down") {
                Picker("排序", selection: $sort) {
                    ForEach(SearchSort.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var resultSummary: String {
        if model.isSearching {
            return "\(model.totalCount) 个结果 · 搜索中…"
        }
        if mode == .grouped {
            return "\(model.totalCount) 个结果 · \(model.groups(for: sort).count) 部影片"
        }
        return "\(model.totalCount) 个结果 · \(model.queriedSites.count) 个源"
    }

    /// 结果区右上角的筛选胶囊：点开是系统菜单，展开后是带勾选的选项列表。
    private func chipMenu<Content: View>(title: String, icon: String,
                                         @ViewBuilder items: () -> Content) -> some View {
        Menu {
            items()
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: icon)
            }
            .font(.system(size: AppTheme.fsLabel, weight: .medium))
            .foregroundStyle(AppTheme.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(AppTheme.surfaceRaised))
        }
    }

    @ViewBuilder
    private var content: some View {
        if !model.didSearch {
            searchLanding
        } else if model.isSearching && model.totalCount == 0 {
            skeletonList
        } else if model.totalCount == 0 {
            EmptyStateView(icon: "magnifyingglass", title: "没有找到",
                           message: "换个关键词，或在「片源与配置」里增加更多源")
                .padding(.top, 30)
        } else {
            resultList
        }
    }

    // MARK: 结果列表（原生 List）

    private var resultList: some View {
        List {
            if mode == .grouped {
                groupedList
            } else {
                sourceList
            }
            footerRows
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(AppTheme.background.ignoresSafeArea())
        .refreshable {
            let sites = model.queriedSites.isEmpty ? store.searchableSites : model.queriedSites
            await model.search(keyword: query, sites: sites)
        }
    }

    @ViewBuilder
    private var groupedList: some View {
        ForEach(model.groups(for: sort)) { group in
            Button {
                openDetail(group.representative)
            } label: {
                VStack(spacing: 0) {
                    SearchRow(movie: group.representative, title: group.title,
                              sourceCount: group.siteCount,
                              sourceNames: group.sourceTags)
                    RowDivider().padding(.leading, 92)
                }
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    /// 按源分组：原生 Section 头（.plain 样式自动吸顶）。
    @ViewBuilder
    private var sourceList: some View {
        ForEach(model.queriedSites) { site in
            Section {
                if let error = model.siteErrors[site.key] {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 12))
                        Text(error)
                            .font(.system(size: AppTheme.fsCaption))
                            .lineLimit(2)
                        Spacer()
                    }
                    .foregroundStyle(AppTheme.tertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                } else if (model.siteResults[site.key] ?? []).isEmpty {
                    Text(model.isSearching ? "搜索中…" : "无结果")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(model.siteResults[site.key] ?? []) { movie in
                        Button {
                            openDetail(movie)
                        } label: {
                            VStack(spacing: 0) {
                                SearchRow(movie: movie, title: movie.name,
                                          sourceCount: 1,
                                          sourceNames: [site.presentableName])
                                RowDivider().padding(.leading, 92)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
            } header: {
                HStack {
                    Text(site.presentableName)
                        .font(.system(size: AppTheme.fsCaption, weight: .semibold))
                        .foregroundStyle(AppTheme.secondary)
                    Text("\(model.siteResults[site.key]?.count ?? 0)")
                        .font(.system(size: AppTheme.fsBadge, weight: .bold))
                        .foregroundStyle(AppTheme.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
            }
        }
    }

    /// 分页：加载中的 spinner / 「加载更多」按钮，与末尾留白。
    @ViewBuilder
    private var footerRows: some View {
        if model.isLoadingMore {
            ProgressView()
                .tint(AppTheme.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else if model.page < model.pageCount {
            Button {
                let sites = model.queriedSites.isEmpty ? store.searchableSites : model.queriedSites
                Task { await model.search(keyword: query, sites: sites, append: true) }
            } label: {
                Text("加载更多")
                    .font(.system(size: AppTheme.fsBody, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(AppTheme.accentSoft))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        Color.clear
            .frame(height: 28)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// 首帧骨架：搜索已发出、结果还没回来。
    private var skeletonList: some View {
        List {
            ForEach(0..<6, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8).fill(AppTheme.skeleton).frame(width: 64, height: 90)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(AppTheme.skeleton).frame(width: 160, height: 13)
                        RoundedRectangle(cornerRadius: 3).fill(AppTheme.skeleton).frame(width: 100, height: 10)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .background(AppTheme.background.ignoresSafeArea())
    }

    /// 选中一条结果：先收起搜索页，等 sheet 完全消失后再把详情压到首页栈上。
    /// 同时取消在途搜索/后台刷新，避免它们和详情页请求抢调度。
    private func openDetail(_ movie: Movie) {
        fieldFocused = false
        model.cancelAll()
        router.pendingDetailAfterSearch = movie
        router.showSearch = false
    }

    /// 关闭搜索页。同时把「是否正在展示搜索」复位，下次点首页按钮能重新弹出。
    private func close() {
        fieldFocused = false
        router.pendingDetailAfterSearch = nil
        model.cancelAll()
        router.showSearch = false
        dismiss()
    }

    private var searchLanding: some View {
        VStack(spacing: 18) {
            Spacer().frame(height: 30)
            Image(systemName: "magnifyingglass")
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(AppTheme.tertiary)
            Text("搜索全部片源")
                .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                .foregroundStyle(AppTheme.text)
            Text("同时检索 \(store.searchableSites.count) 个可搜索片源，按影片聚合，避免重复")
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(AppTheme.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        // 空页没有可点的东西，点哪儿都算离开搜索框（收键盘，不关页）。
        .onTapGesture { fieldFocused = false }
    }
}

private struct SearchRow: View {
    var movie: Movie
    var title: String
    var sourceCount: Int
    var sourceNames: [String]

    var body: some View {
        HStack(spacing: 12) {
            // 左侧只放节目本身：海报 / 名称 / 年份地区类型 / 备注
            PosterImage(urlString: movie.pic, movie: movie, thumbnail: true)
                .frame(width: 64, height: 90)
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                if !movie.metaLine.isEmpty {
                    Text(movie.metaLine)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
                if !movie.remarks.isEmpty {
                    Text(movie.remarks)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            // 右侧只放片源信息：数量 + 名称列表，不再挤在标题下面
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(sourceCount) 个片源")
                    .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(AppTheme.accentSoft))
                ForEach(Array(sourceNames.prefix(3)), id: \.self) { name in
                    Text(name)
                        .font(.system(size: AppTheme.fsBadge))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 96, alignment: .trailing)

            // 箭头仍固定在行尾垂直居中，源信息不占用它原来的位置。
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.tertiary)
                .frame(width: 12)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
