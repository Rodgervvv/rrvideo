import SwiftUI

/// 海报墙「全部」网格：类型 / 年代 / 地区的完整列表，滚动加载。
struct PosterGridView: View {
    var route: PosterGridRoute
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter

    @State private var works: [CatalogWork] = []
    @State private var isLoading = false
    @State private var loadMore = false
    @State private var hasMore = true
    @State private var resolveSheet: CatalogWork?

    private let pageSize = 20

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12),
                                    GridItem(.flexible(), spacing: 12)], spacing: 14) {
                    ForEach(works) { work in
                        CatalogPosterCard(work: work, width: nil) { open(work) }
                            // 用下标触发翻页：同一部片在详情页/收藏里被改写后 id 可能重复，
                            // `id == last?.id` 会在中段提前触发翻页。
                            .onAppear {
                                guard hasMore, let index = works.firstIndex(where: { $0.id == work.id }),
                                      index >= works.count - 3 else { return }
                                Task { await loadNext() }
                            }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                if isLoading && works.isEmpty {
                    ProgressView().tint(AppTheme.tertiary).padding(.top, 30)
                } else if works.isEmpty && !isLoading {
                    EmptyStateView(icon: "square.grid.2x2", title: "没有找到内容",
                                   message: "换一个题材或年代试试。")
                }
            }
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await firstLoad() }
        .sheet(item: $resolveSheet) { work in
            ResolveSheet(work: work)
        }
    }

    private func open(_ work: CatalogWork) {
        Task {
            if let matches = await CatalogResolver.shared.cachedMatches(for: work),
               let first = matches.first {
                await MainActor.run { router.push(.detail(first.movie)) }
            } else {
                await MainActor.run { resolveSheet = work }
            }
        }
    }

    private func firstLoad() async {
        guard works.isEmpty else { return }
        isLoading = true
        let page = await CatalogService.shared.discover(kind: route.kind,
                                                        genres: route.genres,
                                                        regions: route.regions,
                                                        yearFrom: route.yearFrom,
                                                        yearTo: route.yearTo,
                                                        offset: 0, limit: pageSize)
        works = page.works
        hasMore = page.hasMore
        isLoading = false
    }

    private func loadNext() async {
        guard hasMore, !loadMore else { return }
        loadMore = true
        let page = await CatalogService.shared.discover(kind: route.kind,
                                                        genres: route.genres,
                                                        regions: route.regions,
                                                        yearFrom: route.yearFrom,
                                                        yearTo: route.yearTo,
                                                        offset: works.count, limit: pageSize)
        // 去重：豆瓣/ TMDB 翻页偶有重复条目，重复会撑大 id 集合、让「滚动到底」提前触发。
        let known = Set(works.map(\.id))
        works.append(contentsOf: page.works.filter { !known.contains($0.id) })
        hasMore = page.hasMore
        loadMore = false
    }
}
