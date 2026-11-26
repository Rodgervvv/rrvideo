import SwiftUI
import UIKit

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
                let key = TitleMeta.normalized(movie.name).isEmpty ? movie.id : TitleMeta.normalized(movie.name)
                buckets[key, default: []].append(movie)
            }
        }
        var list = buckets.map { key, movies in
            SearchGroup(key: key, title: movies.first?.name ?? key, movies: movies)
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

struct SearchView: View {
    /// 作为 Tab 根页时不显示返回箭头（没有上一页可回）。
    var isRoot: Bool = false

    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SearchModel()

    @State private var query = ""
    @State private var mode: Mode = .grouped
    @State private var sort: SearchSort = .relevance
    /// 只在**首次进入**时自动聚焦。从详情页返回、切回 tab 都不再把键盘顶出来。
    @State private var didAutoFocus = false
    @FocusState private var focused: Bool

    private enum Mode: String, CaseIterable {
        case grouped = "按片"
        case source = "按源"
    }

    var body: some View {
        Group {
            if isRoot {
                // ★一级 tab 的搜索页没有「上一页」：不挂左滑返回，否则边缘一划就误触发反馈。
                page
            } else {
                page.edgeSwipeBack(haptic: store.settings.swipeBackHaptic) { dismiss() }
            }
        }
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
        .onAppear {
            // 只自动聚焦一次；`query` 非空（从详情页回来）时也不弹，避免挡住结果。
            guard !didAutoFocus else { return }
            didAutoFocus = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard query.isEmpty else { return }
                focused = true
            }
        }
        // ★键盘严格跟随搜索框焦点（用户 2026-11-26：「不是聚焦在搜索框就该收起键盘」）。
        //   换展示方式 / 换排序 / 离开页面都算「不再聚焦」，一律 resign。
        .onChange(of: mode) { _, _ in focused = false }
        .onChange(of: sort) { _, _ in focused = false }
        // FocusState 已置 false 但键盘偶发不跟随时，显式 resign 兜底。
        .onChange(of: focused) { _, isFocused in
            guard !isFocused else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
        }
        .onDisappear { focused = false }
    }

    private var page: some View {
        VStack(spacing: 0) {
            searchBar
            resultsHeader
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        // 页面空白区（尤其 0 结果的空态）没有 ScrollView，光靠
        // `.scrollDismissesKeyboard` 不会触发；整页拖动都视为离开搜索框。
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { _ in
                    if focused { focused = false }
                }
        )
        .background(AppTheme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            if !isRoot {
                Button {
                    focused = false
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .frame(width: 34, height: 34)
                }
                .pressable(0.9)
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(AppTheme.tertiary)
                TextField("搜索影片、演员或导演", text: $query)
                    .font(.system(size: AppTheme.fsSubtitle))
                    .foregroundStyle(AppTheme.text)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    // 按下键盘上的「搜索」= 搜完了，收键盘看结果。
                    .onSubmit { focused = false }
                if !query.isEmpty {
                    Button {
                        query = ""
                        // 只清内容，不强行夺回焦点：键盘收起状态点叉不该再弹出来。
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(AppTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AppTheme.divider, lineWidth: 0.5))
        }
        .padding(.horizontal, 14)
        .padding(.top, isRoot ? 6 : 4)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var resultsHeader: some View {
        if model.didSearch {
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
                //   原来它是一条独立的 segmented 控件，占一整行，还把结果区往下推。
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
            .padding(.bottom, 10)
            // 点标题条（含两个胶囊菜单）也算离开搜索框：收键盘，但不拦菜单的点击。
            .simultaneousGesture(TapGesture().onEnded { focused = false })
        }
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
            ScrollView {
                LazyVStack(spacing: 0) {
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
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
        } else if model.totalCount == 0 {
            EmptyStateView(icon: "magnifyingglass", title: "没有找到",
                           message: "换个关键词，或在「片源与配置」里增加更多源")
                .padding(.top, 30)
        } else {
            ScrollView(showsIndicators: false) {
                if mode == .grouped {
                    groupedList
                } else {
                    sourceList
                }
                if model.isLoadingMore {
                    ProgressView().tint(AppTheme.tertiary).padding(.vertical, 16)
                } else if model.page < model.pageCount {
                    Button {
                        focused = false
                        Task { await model.search(keyword: query, sites: store.searchableSites, append: true) }
                    } label: {
                        Text("加载更多")
                            .font(.system(size: AppTheme.fsBody, weight: .medium))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(AppTheme.accentSoft))
                    }
                    .pressable(0.95)
                    .padding(.vertical, 18)
                }
                // 底部坞是浮层，列表末尾留出它的高度
                Color.clear.frame(height: 28)
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                await model.search(keyword: query, sites: store.searchableSites)
            }
        }
    }

    private var groupedList: some View {
        LazyVStack(spacing: 0) {
            ForEach(model.groups(sort: sort)) { group in
                Button {
                    focused = false
                    router.push(.detail(group.representative))
                } label: {
                    SearchRow(movie: group.representative, title: group.title,
                              badge: group.siteCount > 1 ? "\(group.siteCount) 个片源" : nil,
                              siteName: group.siteCount == 1 ? store.site(for: group.representative.siteKey)?.name : nil,
                              sourceTags: sourceTags(for: group.movies))
                }
                .buttonStyle(.plain)
                RowDivider().padding(.leading, 92)
            }
        }
    }

    private var sourceList: some View {
        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(store.searchableSites) { site in
                let movies = model.siteResults[site.key] ?? []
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
                    } else if movies.isEmpty {
                        Text(model.isSearching ? "搜索中…" : "无结果")
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(AppTheme.tertiary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(movies) { movie in
                            Button {
                                focused = false
                                router.push(.detail(movie))
                            } label: {
                                SearchRow(movie: movie, title: movie.name, badge: nil,
                                          siteName: nil, sourceTags: [])
                            }
                            .buttonStyle(.plain)
                            RowDivider().padding(.leading, 92)
                        }
                    }
                } header: {
                    HStack {
                        Text(site.displayName)
                            .font(.system(size: AppTheme.fsCaption, weight: .semibold))
                            .foregroundStyle(AppTheme.secondary)
                        Text("\(movies.count)")
                            .font(.system(size: AppTheme.fsBadge, weight: .bold))
                            .foregroundStyle(AppTheme.tertiary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(AppTheme.background)
                }
            }
        }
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

    private var searchLanding: some View {
        VStack(spacing: 18) {
            Spacer().frame(height: 30)
            Image(systemName: "sparkle.magnifyingglass")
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
        // 空页没有可点的东西，点哪儿都算离开搜索框。
        .onTapGesture { focused = false }
    }
}

private struct SearchRow: View {
    var movie: Movie
    var title: String
    var badge: String?
    var siteName: String?
    var sourceTags: [String]

    var body: some View {
        HStack(spacing: 12) {
            PosterImage(urlString: movie.pic)
                .frame(width: 64, height: 90)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    if let badge {
                        Text(badge)
                            .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.accentSoft))
                    }
                }
                if !movie.metaLine.isEmpty {
                    Text(movie.metaLine)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
                if let siteName {
                    Text(siteName)
                        .font(.system(size: AppTheme.fsBadge))
                        .foregroundStyle(AppTheme.blue)
                }
                if !sourceTags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(sourceTags, id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: AppTheme.fsBadge))
                                .foregroundStyle(AppTheme.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AppTheme.surfaceRaised))
                        }
                    }
                }
                if !movie.remarks.isEmpty {
                    Text(movie.remarks)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
