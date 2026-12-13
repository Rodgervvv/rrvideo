import SwiftUI

struct SearchGroup: Identifiable {
    let key: String
    let title: String
    let movies: [Movie]

    var id: String { key }
    var representative: Movie {
        movies.max { lhs, rhs in
            let l = (lhs.pic.isEmpty ? 0 : 2) + (TitleMeta.year(lhs) > 0 ? 1 : 0)
            let r = (rhs.pic.isEmpty ? 0 : 2) + (TitleMeta.year(rhs) > 0 ? 1 : 0)
            if l != r { return l < r }
            return TitleMeta.year(lhs) < TitleMeta.year(rhs)
        } ?? movies[0]
    }
    var siteCount: Int { Set(movies.map(\.siteKey)).count }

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

    private let service = SourceService()
    private var cache: [String: [String: [Movie]]] = [:]
    private var generation = 0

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
            if let cached = cache[trimmed] {
                siteResults = cached
                siteErrors = [:]
                didSearch = true
                isSearching = false
                page = 1
                // 命中缓存仍后台刷新一次，保持结果新鲜。
                Task { await refreshInBackground(keyword: trimmed, sites: sites, token: token) }
                return
            }
            isSearching = true
            siteResults = [:]
            siteErrors = [:]
            page = 1
            pageCount = 1
            didSearch = true
            await fetch(keyword: trimmed, sites: sites, pageToLoad: 1, append: false)
            guard token == generation else { return }
            isSearching = false
        } else {
            guard !isLoadingMore, page < pageCount else { return }
            isLoadingMore = true
            await fetch(keyword: trimmed, sites: sites, pageToLoad: page + 1, append: true)
            isLoadingMore = false
        }
    }

    func reset() {
        generation += 1
        siteResults = [:]
        siteErrors = [:]
        isSearching = false
        didSearch = false
        page = 1
        pageCount = 1
    }

    private func fetch(keyword: String, sites: [Site], pageToLoad: Int, append: Bool) async {
        // ★流式上屏（用户 2026-11-26：「搜多少动态显示多少」）：
        //   旧实现把所有片源的返回都攒进局部 `merged`，等 withTaskGroup 全部结束才一次性赋值 ——
        //   18 个源里有 1 个慢，整页就得干等它。现在每拿到一个源就直接写 `siteResults[key]`，
        //   @Published 会把增量推给 UI。千万别改回「先攒后赋值」。
        if !append {
            siteResults = [:]
            siteErrors = [:]
        }
        var maxPage = append ? pageCount : 1

        // 探活让路现在由调度器的**两个队列**保证（搜索队列清空后才放行探活），
        // 不需要再调用计数式 API（那样还要配对，容易漏）。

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
                switch result {
                case .success(let pageResult):
                    let incoming = pageResult.list.filter { !$0.name.isEmpty }
                    if append {
                        var existing = siteResults[key] ?? []
                        let ids = Set(existing.map(\.id))
                        existing.append(contentsOf: incoming.filter { !ids.contains($0.id) })
                        siteResults[key] = existing
                    } else {
                        siteResults[key] = incoming
                    }
                    if pageResult.pageCount > maxPage { maxPage = pageResult.pageCount }
                case .failure(let error):
                    siteErrors[key] = error.localizedDescription
                }
            }
        }

        page = pageToLoad
        pageCount = max(1, maxPage)
        if !append { cache[keyword] = siteResults }
    }

    private func refreshInBackground(keyword: String, sites: [Site], token: Int) async {
        var merged: [String: [Movie]] = [:]
        // 后台刷新与前台搜索同属搜索队列，天然优先于探活。
        await withTaskGroup(of: (String, [Movie]).self) { group in
            for site in sites {
                group.addTask { [service] in
                    let result = try? await service.search(site: site, keyword: keyword, page: 1)
                    return (site.key, result?.list.filter { !$0.name.isEmpty } ?? [])
                }
            }
            for await (key, movies) in group {
                if !movies.isEmpty { merged[key] = movies }
            }
        }
        guard token == generation, !merged.isEmpty else { return }
        siteResults = merged
        cache[keyword] = merged
    }

    func groups(sort: SearchSort) -> [SearchGroup] {
        var buckets: [String: [Movie]] = [:]
        for (_, movies) in siteResults {
            for movie in movies {
                // 2026-11-27 十改：搜索页**不合并多季**。
                // 基名相同但季号不同的条目各占一行；同季跨源仍合并。
                let base = TitleKey.seriesKey(movie.name)
                let season = max(0, TitleKey.seasonOf(movie.name))
                let key = base.isEmpty ? movie.id : "\(base)#\(season)"
                buckets[key, default: []].append(movie)
            }
        }
        var list = buckets.map { key, movies in
            SearchGroup(key: key,
                        title: movies.first?.name ?? key,
                        movies: movies)
        }
        switch sort {
        case .relevance:
            list.sort { $0.movies.count > $1.movies.count }
        case .latest:
            list.sort { lhs, rhs in
                let l = lhs.movies.map(TitleMeta.year).max() ?? 0
                let r = rhs.movies.map(TitleMeta.year).max() ?? 0
                return l > r
            }
        case .name:
            list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return list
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
            Text(model.isSearching
                 ? "\(model.totalCount) 个结果 · 搜索中…"
                 : "\(model.totalCount) 个结果 · \(model.groups(sort: sort).count) 部影片")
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
            await model.search(keyword: query, sites: store.searchableSites)
        }
    }

    @ViewBuilder
    private var groupedList: some View {
        ForEach(model.groups(sort: sort)) { group in
            Button {
                openDetail(group.representative)
            } label: {
                VStack(spacing: 0) {
                    SearchRow(movie: group.representative, title: group.title,
                              sourceCount: group.siteCount,
                              sourceNames: sourceTags(for: group.movies))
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
        ForEach(store.searchableSites) { site in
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
                Task { await model.search(keyword: query, sites: store.searchableSites, append: true) }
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

    private func sourceTags(for movies: [Movie]) -> [String] {
        var seen = Set<String>()
        var tags: [String] = []
        for movie in movies {
            guard !seen.contains(movie.siteKey) else { continue }
            seen.insert(movie.siteKey)
            if let name = store.site(for: movie.siteKey)?.name {
                tags.append(name)
            }
            if tags.count >= 3 { break }
        }
        return tags
    }

    /// 选中一条结果：先收起搜索页，再把详情压到首页栈上（用户 2026-11-29：
    /// 「搜索完直接选择」）。搜索页没有自己的导航栈，所以不能直接 push 到 sheet 里。
    private func openDetail(_ movie: Movie) {
        fieldFocused = false
        router.showSearch = false
        router.push(.detail(movie))
    }

    /// 关闭搜索页。同时把「是否正在展示搜索」复位，下次点首页按钮能重新弹出。
    private func close() {
        fieldFocused = false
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
            PosterImage(urlString: movie.pic, movie: movie)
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
