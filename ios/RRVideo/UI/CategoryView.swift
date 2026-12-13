import SwiftUI

// MARK: - 分类页（媒体类型二级页）

/// 点首页「媒体类型」进来的二级页：上方是**按源数据装配的二级筛选器**，
/// 下方是该分类的节目网格。
///
/// 与旧版的区别（2026-11-26 用户定稿）：
///   - 旧版点圆钮是「弹 sheet 选子分类 → 回首页替换 Feed」，既没有独立页面，
///     也拿不到年代/地区这类维度；
///   - 现在一律进入本页，筛选维度 = 源分类表的子分类（类型）+ 源站 filters（年代/地区/语言…）
///     + 源没给时的平台兜底维度（排序/年份/地区）。
///
/// 父类「空壳」问题在这里兜底：很多 CMS 源的「电影」父类 total=0，内容全在子分类里
/// （鸿蒙版实测确认）。父类第一页少于 `thinThreshold` 条时，并发聚合子分类并交错合并，
/// 避免用户点进来只看到 1-2 部或一片空白。
@MainActor
final class CategoryModel: ObservableObject {
    @Published private(set) var movies: [Movie] = []
    @Published private(set) var groups: [FilterGroup] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorText: String?
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1
    @Published private(set) var total = 0
    @Published private(set) var selected: [String: String] = [:]

    /// 父类少于这个条数就认为「薄」，改走子类聚合
    private static let thinThreshold = 4
    /// 子类聚合上限（与鸿蒙 `CHILD_MERGE_MAX` 一致）
    private static let childMergeMax = 60
    private static let childFetchMax = 10
    /// 已确认「父类薄」的分类，翻页时直接走子类，省掉一次注定为空的请求
    private static var thinParents = Set<String>()

    private let service = SourceService()
    private var classes: [TypeClass] = []
    private var generation = 0
    /// 当前已加载的「源 + 类型」；返回上一页时避免 `.task` 重跑把列表清空重拉。
    private var loadedKey: String?

    var hasMore: Bool { page < pageCount }
    var hasActiveFilter: Bool { selected.contains { !$0.value.isEmpty } }

    func start(site: Site, typeID: String) async {
        let key = "\(site.key)|\(typeID)"
        if loadedKey == key, !movies.isEmpty { return }
        loadedKey = key
        generation += 1
        let token = generation
        selected = [:]
        movies = []
        groups = []
        errorText = nil
        page = 1
        pageCount = 1
        total = 0
        isLoading = true

        // ★分类表必须先到位再取列表：父类「薄」时要靠 children 判断走子类聚合，
        //   否则第一次请求拿到 3 条就收工（实测：点「电影」只显示 3 部，子分类里十几部全没了）。
        //   分类表跟首页共用 TextCache，通常是一次本地命中，不增加网络往返。
        let rawClasses = (try? await service.fetchClasses(site: site, fresh: false)) ?? []
        guard token == generation else { return }
        classes = ClassTree.normalized(rawClasses)

        // 源筛选器仍在后台补，不挡列表
        let filterTask = Task<[FilterGroup], Never> {
            await self.service.filters(site: site, typeID: typeID)
        }

        await fetch(site: site, typeID: typeID, page: 1, fresh: false, token: token, append: false)

        let sourceFilters = await filterTask.value
        guard token == generation else { return }
        groups = CategoryFilters.build(typeID: typeID, classes: classes,
                                       source: sourceFilters)
    }

    func pick(_ key: String, value: String, site: Site, typeID: String) async {
        let current = selected[key] ?? ""
        guard current != value else { return }   // 重复点同一个胶囊不再发请求
        if value.isEmpty {
            selected.removeValue(forKey: key)
        } else {
            selected[key] = value
        }
        generation += 1
        let token = generation
        isLoading = true
        errorText = nil
        movies = []
        page = 1
        await fetch(site: site, typeID: typeID, page: 1, fresh: true, token: token, append: false)
    }

    /// 一次性清空所有维度（别按键逐个 pick：那样会连发 N 次列表请求）
    func resetFilters(site: Site, typeID: String) async {
        guard !selected.isEmpty else { return }
        selected = [:]
        generation += 1
        let token = generation
        isLoading = true
        errorText = nil
        movies = []
        page = 1
        await fetch(site: site, typeID: typeID, page: 1, fresh: true, token: token, append: false)
    }

    func loadMore(site: Site, typeID: String) async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        let token = generation
        await fetch(site: site, typeID: typeID, page: page + 1, fresh: false, token: token, append: true)
        isLoadingMore = false
    }

    func refresh(site: Site, typeID: String) async {
        generation += 1
        let token = generation
        isLoading = movies.isEmpty
        errorText = nil
        await fetch(site: site, typeID: typeID, page: 1, fresh: true, token: token, append: false)
    }

    // MARK: - 取数

    private func fetch(site: Site, typeID: String, page targetPage: Int, fresh: Bool,
                       token: Int, append: Bool) async {
        // 「类型」筛选走 t 键，但它不是列表参数 —— 它替换当前 typeId（与鸿蒙 curTid 同义）
        let effectiveType = selected["t"].flatMap { $0.isEmpty ? nil : $0 } ?? typeID
        let params = selected.filter { $0.key != "t" && !$0.value.isEmpty }
        let children = ClassTree.children(of: typeID, in: classes)
        let parentKey = "\(site.key)#\(typeID)"
        var result: VideoPage?

        let subtypesActive = !(selected["t"] ?? "").isEmpty
        if !subtypesActive, children.count >= 1, Self.thinParents.contains(parentKey) {
            result = await aggregateChildren(site: site, children: children,
                                             page: targetPage, filters: params)
        } else if let single = try? await service.list(site: site, typeID: effectiveType,
                                                       page: targetPage, filters: params, fresh: fresh) {
            result = single
            // 父类薄 → 子类聚合补齐（只在第一页判定，翻页沿用结论）
            if !subtypesActive, children.count >= 1,
               single.list.count < Self.thinThreshold, targetPage == 1 {
                Self.thinParents.insert(parentKey)
                if let merged = await aggregateChildren(site: site, children: children,
                                                        page: 1, filters: params),
                   !merged.list.isEmpty {
                    result = merged
                }
            }
        }

        guard token == generation else { return }

        if let result {
            let cleaned = result.list.filter { !$0.name.isEmpty }
            if append {
                let existing = Set(movies.map(\.id))
                movies.append(contentsOf: cleaned.filter { !existing.contains($0.id) })
                page = max(page, max(1, targetPage))
            } else {
                movies = cleaned
                page = max(1, targetPage)
                pageCount = max(1, result.pageCount)
                total = result.total > 0 ? result.total : cleaned.count
            }
        } else if !append {
            movies = []
            errorText = "分类加载失败，请检查网络或更换片源"
        }
        isLoading = false
    }

    /// 并发拉各子分类同一页，轮转交错合并（保持各子类自己的新旧顺序）。
    private func aggregateChildren(site: Site, children: [TypeClass], page: Int,
                                   filters: [String: String]) async -> VideoPage? {
        let kids = Array(children.prefix(Self.childFetchMax))
        var results: [VideoPage?] = []
        await withTaskGroup(of: (Int, VideoPage?).self) { group in
            for (index, child) in kids.enumerated() {
                group.addTask { [service] in
                    let pageResult = try? await service.list(site: site, typeID: child.typeId,
                                                             page: page, filters: filters, fresh: false)
                    return (index, pageResult)
                }
            }
            var slots = Array<VideoPage?>(repeating: nil, count: kids.count)
            for await (index, value) in group { slots[index] = value }
            results = slots
        }

        let lists = results.compactMap { $0 }.map(\.list).filter { !$0.isEmpty }
        guard !lists.isEmpty else { return nil }

        var merged: [Movie] = []
        var seen = Set<String>()
        var cursor = 0
        while merged.count < Self.childMergeMax && cursor < Self.childMergeMax {
            var added = false
            for list in lists where cursor < list.count {
                let movie = list[cursor]
                if seen.insert(movie.id).inserted { merged.append(movie) }
                added = true
            }
            if !added { break }
            cursor += 1
        }

        let pages = results.compactMap { $0?.pageCount }.filter { $0 > 0 }
        var output = VideoPage()
        output.list = merged
        output.page = page
        output.pageCount = pages.min() ?? 1
        output.total = merged.count
        return output
    }
}

// MARK: - 页面

struct CategoryView: View {
    var route: CategoryRoute
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @StateObject private var model = CategoryModel()

    private var site: Site? { store.site(for: route.siteKey) ?? store.activeSite }

    var body: some View {
        GeometryReader { geo in
            let top = geo.safeAreaInsets.top
            ZStack(alignment: .top) {
                AppTheme.background.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        filterPanel

                        if model.isLoading && model.movies.isEmpty {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(0..<9, id: \.self) { _ in SkeletonPoster(width: 112) }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 2)
                        } else if let error = model.errorText, model.movies.isEmpty {
                            ErrorStateView(title: "加载失败", message: error) {
                                guard let site else { return }
                                Task { await model.refresh(site: site, typeID: route.typeId) }
                            }
                            .padding(.top, 20)
                        } else if model.movies.isEmpty {
                            EmptyStateView(icon: "popcorn", title: "暂无内容", message: "换个筛选条件试试")
                                .padding(.top, 20)
                        } else {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(model.movies) { movie in
                                    PosterCard(movie: movie, width: 112) {
                                        router.push(.detail(movie))
                                    }
                                    .onAppear {
                                        if movie.id == model.movies.last?.id, let site {
                                            Task { await model.loadMore(site: site, typeID: route.typeId) }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)

                            if model.isLoadingMore {
                                ProgressView().tint(AppTheme.tertiary).padding(.vertical, 14)
                            } else if !model.hasMore {
                                Text("已经到底了")
                                    .font(.system(size: AppTheme.fsCaption))
                                    .foregroundStyle(AppTheme.tertiary)
                                    .padding(.vertical, 16)
                            }
                        }
                    }
                    .padding(.top, top + 12)
                    .padding(.bottom, 40)
                }
                .ignoresSafeArea(edges: .top)
                .immersiveScrollEdge()
                .refreshable {
                    guard let site else { return }
                    await model.refresh(site: site, typeID: route.typeId)
                }
            }
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let site else { return }
            await model.start(site: site, typeID: route.typeId)
        }
    }

    /// 二级筛选器（2026-11-26 用户二次定稿）：
    /// **所有维度排在同一行**，每个维度是一个 iOS 原生 `Menu` 下拉；
    /// 平时只显示维度名，选中后显示「维度 · 当前值」，不再把所有选项铺在页面上。
    /// 维度多时整行横向滚动，避免挤成两行或把标签压扁。
    @ViewBuilder
    private var filterPanel: some View {
        if !model.groups.isEmpty {
            VStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    filterButtonRow
                        .padding(.horizontal, 2)
                        .padding(.vertical, 1)
                }
                .scrollBounceBehavior(.basedOnSize)

                HStack(spacing: 8) {
                    Text(model.total > 0 ? "共 \(model.total) 部" : " ")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                    Spacer()
                    if model.hasActiveFilter {
                        Button {
                            guard let site else { return }
                            Task { await model.resetFilters(site: site, typeID: route.typeId) }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("重置")
                            }
                            .font(.system(size: AppTheme.fsCaption, weight: .medium))
                            .foregroundStyle(AppTheme.accent)
                        }
                        .buttonStyle(.plain)
                        .pressable(0.9)
                        .accessibilityLabel("重置筛选")
                    }
                }
                .padding(.top, -2)
                .padding(.horizontal, 2)
            }
            // ★2026-11-26 用户定稿：筛选按钮独立浮在页面上，不再套一层卡片底色。
            .padding(.horizontal, 14)
        }
    }

    /// iOS 26 起用 `GlassEffectContainer` 让相邻玻璃按钮能自然融合；
    /// 低版本直接排 HStack（按钮内部各有兜底胶囊底色）。
    @ViewBuilder
    private var filterButtonRow: some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                filterButtons
            }
        } else {
            filterButtons
        }
        #else
        filterButtons
        #endif
    }

    private var filterButtons: some View {
        HStack(spacing: 8) {
            ForEach(model.groups) { group in
                CategoryFilterMenu(
                    group: group,
                    selected: model.selected[group.key] ?? ""
                ) { value in
                    guard let site else { return }
                    Task {
                        await model.pick(group.key, value: value, site: site, typeID: route.typeId)
                    }
                }
            }
        }
    }

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }
}

/// 一个筛选维度 = 一颗原生下拉按钮。
///
/// 用 `Menu` + 内联 `Picker` 而不是自绘弹层：菜单的展开/收起、选中勾、动态字体、
/// 深色外观与无障碍都由 UIKit 负责，和系统其它筛选入口是同一套交互。
/// ⚠️ 展开后的选项由系统 UIMenu 接管，**不会继承 SwiftUI 的 accessibilityIdentifier**
/// （实测 AX 树里选项只有 label）。UI 测试要按 label / 打开前后的新增项定位，
/// 不要再给 Picker 里的 `Text` 挂 `filter-键-值` 标识然后指望能查到。
private struct CategoryFilterMenu: View {
    var group: FilterGroup
    var selected: String
    var onPick: (String) -> Void

    private var selectedName: String {
        group.values.first { $0.v == selected }?.n ?? ""
    }

    private var title: String {
        selectedName.isEmpty ? group.name : "\(group.name) · \(selectedName)"
    }

    private var selection: Binding<String> {
        Binding(get: { selected }, set: { value in
            guard value != selected else { return }
            onPick(value)
        })
    }

    var body: some View {
        Menu {
            Picker(group.name, selection: selection) {
                Text("全部")
                    .tag("")
                ForEach(group.values) { item in
                    Text(item.n)
                        .tag(item.v)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(AppTheme.tertiary)
            }
            .font(.system(size: AppTheme.fsLabel, weight: selected.isEmpty ? .medium : .semibold))
            .foregroundStyle(selected.isEmpty ? AppTheme.secondary : AppTheme.text)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .modifier(FilterGlassCapsule(isActive: !selected.isEmpty))
            .contentShape(Capsule())
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("filter-menu-\(group.key)")
        .accessibilityLabel("\(group.name)，\(selectedName.isEmpty ? "全部" : selectedName)")
        .accessibilityHint("双击展开筛选")
    }
}

/// 筛选按钮的胶囊外观。
///
/// iOS 26 起用系统 **Liquid Glass**（`glassEffect`）：材质、折射、按下互动与深浅色都由系统给，
/// 这是「原生流体玻璃」而不是自绘半透明。低版本保留原来的实色胶囊兜底。
/// 选中态给玻璃加一点 accent 染色 + 描边，保证在纯黑页面上也分得清当前筛选。
private struct FilterGlassCapsule: ViewModifier {
    var isActive: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    isActive ? .regular.tint(AppTheme.accent.opacity(0.30)).interactive()
                             : .regular.interactive(),
                    in: Capsule()
                )
                .overlay {
                    if isActive {
                        Capsule().strokeBorder(AppTheme.accent.opacity(0.55), lineWidth: 0.8)
                    }
                }
        } else {
            content
                .background(
                    Capsule().fill(isActive ? AppTheme.accent.opacity(0.16) : AppTheme.surfaceRaised)
                )
                .overlay(
                    Capsule().strokeBorder(isActive ? AppTheme.accent.opacity(0.45) : AppTheme.divider,
                                           lineWidth: 0.6)
                )
        }
        #else
        content
            .background(
                Capsule().fill(isActive ? AppTheme.accent.opacity(0.16) : AppTheme.surfaceRaised)
            )
            .overlay(
                Capsule().strokeBorder(isActive ? AppTheme.accent.opacity(0.45) : AppTheme.divider,
                                       lineWidth: 0.6)
            )
        #endif
    }
}
