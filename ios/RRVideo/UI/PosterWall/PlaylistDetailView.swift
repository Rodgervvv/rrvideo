import SwiftUI

/// 片单详情：榜单 / 主题 / 地区 / 当季共用。
///
/// 榜单类显示名次；「只看可播放」只对当前可见范围解析，不阻塞整页。
struct PlaylistDetailView: View {
    var playlist: CatalogPlaylist
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var works: [CatalogWork] = []
    @State private var isLoading = false
    @State private var loadMore = false
    @State private var hasMore = true
    @State private var onlyPlayable = false
    @State private var resolved: [String: Bool] = [:]
    /// 正在解析的条目（避免重复发起）。
    @State private var checking: Set<String> = []

    private let pageSize = 20

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    filterRow
                    grid
                    if isLoading && works.isEmpty {
                        ProgressView().tint(AppTheme.tertiary).padding(.top, 30)
                    } else if works.isEmpty {
                        EmptyStateView(icon: "rectangle.stack", title: "这个片单暂时没有内容",
                                       message: "稍后重试，或换一个数据源。")
                    } else if hasMore {
                        Button {
                            Task { await loadNext() }
                        } label: {
                            Text("加载更多")
                                .font(.system(size: AppTheme.fsBody, weight: .medium))
                                .foregroundStyle(AppTheme.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Capsule().fill(AppTheme.accentSoft))
                        }
                        .buttonStyle(PressScaleButtonStyle(scale: 0.96))
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 12)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle(playlist.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.togglePlaylistBookmark(playlist)
                    dialogs.showToast(store.isBookmarked(playlist) ? "已收藏片单" : "已取消收藏",
                                      icon: "bookmark")
                } label: {
                    Image(systemName: store.isBookmarked(playlist) ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(store.isBookmarked(playlist) ? AppTheme.accent : AppTheme.text)
                }
                .accessibilityLabel("收藏片单")
            }
        }
        .task { await firstLoad() }
        // 标记变化（长按 / 播放完成）后重贴角标。
        .onChange(of: store.watchHistory) { _, _ in
            works = stampWatched(works)
        }
        .sheet(item: $resolveSheet) { work in
            ResolveSheet(work: work)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(playlist.subtitle)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
            Text("数据：\(playlist.source.displayName)")
                .font(.system(size: AppTheme.fsBadge))
                .foregroundStyle(AppTheme.tertiary.opacity(0.8))
        }
        .padding(.horizontal, 16)
    }

    private var filterRow: some View {
        HStack(spacing: 10) {
            ChipView(title: "只看可播放", isSelected: onlyPlayable) {
                onlyPlayable.toggle()
                if onlyPlayable { resolveVisible() }
            }
            Spacer()
            if onlyPlayable && !checking.isEmpty {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini).tint(AppTheme.tertiary)
                    Text("正在检查 \(checking.count) 部")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var grid: some View {
        if onlyPlayableEmpty {
            EmptyStateView(icon: "checkmark.circle", title: "这个片单里暂时没有可播放的条目",
                           message: "关掉「只看可播放」可以浏览全部；或到设置里添加更多片源。")
        } else {
            posterGrid
        }
    }

    private var posterGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)], spacing: 14) {
            ForEach(visibleWorks) { work in
                CatalogPosterCard(work: work, width: nil,
                                  showRank: playlist.group == .chart,
                                  onToggleWatched: { toggleWatched(work) }) {
                    open(work)
                }
                .onAppear {
                    if onlyPlayable { resolveVisible() }
                    if work.id == works.last?.id, hasMore {
                        Task { await loadNext() }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func toggleWatched(_ work: CatalogWork) {
        let watched = store.toggleWatched(work)
        dialogs.showToast(watched ? "已标记看过" : "已取消标记",
                          icon: watched ? "checkmark.circle.fill" : "checkmark.circle")
    }

    private var visibleWorks: [CatalogWork] {
        guard onlyPlayable else { return works }
        return works.filter { resolved[$0.id] == true }
    }

    /// 「只看可播放」开着、已加载条目都查过、却一个都没有时的空态。
    private var onlyPlayableEmpty: Bool {
        onlyPlayable && !works.isEmpty && visibleWorks.isEmpty && checking.isEmpty
    }

    private func open(_ work: CatalogWork) {
        Task {
            if let matches = await CatalogResolver.shared.cachedMatches(for: work),
               let first = matches.first {
                await MainActor.run { router.push(.detail(first.movie)) }
            } else {
                await MainActor.run {
                    resolveSheet = work
                }
            }
        }
    }

    @State private var resolveSheet: CatalogWork?

    private func firstLoad() async {
        guard works.isEmpty else { return }
        isLoading = true
        let page = await CatalogService.shared.page(for: playlist, offset: 0, limit: pageSize)
        works = stampWatched(page.works)
        hasMore = page.hasMore
        isLoading = false
    }

    private func loadNext() async {
        guard hasMore, !loadMore else { return }
        loadMore = true
        let page = await CatalogService.shared.page(for: playlist, offset: works.count, limit: pageSize)
        let known = Set(works.map(\.id))
        works.append(contentsOf: stampWatched(page.works).filter { !known.contains($0.id) })
        hasMore = page.hasMore
        loadMore = false
    }

    /// 贴上「已看过」角标（翻页新拿到的条目也要贴，否则第 2 页永远没有标记）。
    private func stampWatched(_ list: [CatalogWork]) -> [CatalogWork] {
        list.map { work in
            var copy = work
            copy.watched = store.isWatched(work)
            return copy
        }
    }

    /// 「只看可播放」：只对可见的当前页解析；命中结果由 `CatalogResolver` 缓存，重复不请求。
    /// 「只看可播放」：对当前已加载的条目逐条解析（并发 2 条、由 CatalogResolver 缓存），
    /// 而不是只看缓存。`checking` 里的是正在查的；查完的按三态落进 `resolved`。
    private func resolveVisible() {
        guard store.hasSources else { return }
        let pending = works.prefix(60).map(\.id).filter { resolved[$0] == nil && !checking.contains($0) }
        guard !pending.isEmpty else { return }
        checking.formUnion(pending)
        let sites = store.searchableSites
        let snapshot = Array(works.prefix(60)).filter { pending.contains($0.id) }
        Task {
            // 全局最多 2 条在飞，避免下拉整屏时把源站打满。
            var index = 0
            await withTaskGroup(of: (String, Bool).self) { group in
                func addNext() {
                    guard index < snapshot.count else { return }
                    let work = snapshot[index]
                    index += 1
                    group.addTask {
                        let outcome = await CatalogResolver.shared.resolve(work, sites: sites)
                        return (work.id, !outcome.matches.isEmpty)
                    }
                }
                addNext(); addNext()
                for await (id, playable) in group {
                    resolved[id] = playable
                    checking.remove(id)
                    addNext()
                }
            }
        }
    }
}
