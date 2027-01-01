import SwiftUI

/// 片单详情：榜单 / 主题 / 地区 / 当季共用。
///
/// 榜单类显示名次；「只看可播放」只对当前可见范围解析，不阻塞整页。
struct PlaylistDetailView: View {
    var playlist: CatalogPlaylist
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var works: [CatalogWork]
    @State private var nextOffset: Int?
    @State private var nextCursor: String?
    @State private var isLoading = false
    @State private var onlyPlayable = false
    @State private var resolved: [String: Bool] = [:]
    /// 正在解析的条目（避免重复发起）。
    @State private var checking: Set<String> = []

    private let pageSize: Int

    init(playlist: CatalogPlaylist, preview: PlaylistPreview?) {
        self.playlist = playlist
        pageSize = preview?.pageSize ?? 20
        _works = State(initialValue: preview?.works ?? [])
        _nextOffset = State(initialValue: preview == nil ? 0 : preview?.nextOffset)
        _nextCursor = State(initialValue: preview?.nextCursor)
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    filterRow
                    grid
                    if isLoading {
                        ProgressView()
                            .tint(AppTheme.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    } else if nextOffset != nil {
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
                    } else if works.isEmpty {
                        EmptyStateView(icon: "rectangle.stack", title: "这个片单暂时没有内容",
                                       message: "稍后重试，或换一个数据源。")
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
        .task {
            if works.isEmpty { await loadNext() }
        }
        // 标记变化（长按 / 播放完成）后重贴角标。
        .onChangeCompat(of: store.watchHistory) { _ in
            works = store.stampWatched(works)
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
                    if work.id == works.last?.id, nextOffset != nil {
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
        router.push(.catalogDetail(work))
    }

    private func loadNext() async {
        guard let offset = nextOffset, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let page = await CatalogService.shared.page(for: playlist, offset: offset, limit: pageSize, cursor: nextCursor)
        guard !Task.isCancelled else { return }
        let source = playlist.source
        var seen = Set(works.map { $0.playlistID(source: source) })
        let newWorks = page.works.filter { seen.insert($0.playlistID(source: source)).inserted }
        works.append(contentsOf: store.stampWatched(newWorks))
        nextOffset = page.nextPlaylistOffset(source: source, after: offset, limit: pageSize)
        nextCursor = page.nextCursor
        if onlyPlayable { resolveVisible() }
    }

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
