import SwiftUI

@MainActor
final class CategoryModel: ObservableObject {
    @Published private(set) var movies: [Movie] = []
    @Published private(set) var filters: [FilterGroup] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorText: String?
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1
    @Published var selectedFilters: [String: String] = [:]

    private let service = SourceService()
    private var generation = 0

    var hasMore: Bool { page < pageCount }
    var hasActiveFilter: Bool { !selectedFilters.isEmpty }

    func load(site: Site, typeID: String, fresh: Bool = false) async {
        generation += 1
        let token = generation
        isLoading = true
        errorText = nil
        async let filtersTask = service.filters(site: site, typeID: typeID)
        if let result = try? await service.list(site: site, typeID: typeID, page: 1,
                                               filters: selectedFilters, fresh: fresh) {
            guard token == generation else { return }
            movies = result.list.filter { !$0.name.isEmpty }
            page = max(1, result.page)
            pageCount = max(1, result.pageCount)
        } else {
            guard token == generation else { return }
            errorText = "分类加载失败，请检查网络或更换片源"
        }
        isLoading = false
        let groups = await filtersTask
        guard token == generation else { return }
        filters = groups
    }

    func applyFilters(_ values: [String: String], site: Site, typeID: String) async {
        selectedFilters = values
        await load(site: site, typeID: typeID, fresh: true)
    }

    func loadMore(site: Site, typeID: String) async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        let token = generation
        let next = page + 1
        if let result = try? await service.list(site: site, typeID: typeID, page: next,
                                               filters: selectedFilters, fresh: false) {
            guard token == generation else { isLoadingMore = false; return }
            let existing = Set(movies.map(\.id))
            movies.append(contentsOf: result.list.filter { !existing.contains($0.id) })
            page = max(page, result.page)
            pageCount = max(pageCount, result.pageCount)
        }
        isLoadingMore = false
    }
}

struct CategoryView: View {
    var route: CategoryRoute
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @StateObject private var model = CategoryModel()
    @State private var showFilter = false

    private var site: Site? { store.site(for: route.siteKey) ?? store.activeSite }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    headerRow

                    if model.isLoading && model.movies.isEmpty {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(0..<9, id: \.self) { _ in SkeletonPoster(width: 112) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                    } else if let error = model.errorText, model.movies.isEmpty {
                        ErrorStateView(title: "加载失败", message: error) {
                            guard let site else { return }
                            Task { await model.load(site: site, typeID: route.typeId) }
                        }
                    } else if model.movies.isEmpty {
                        EmptyStateView(icon: "popcorn", title: "暂无内容", message: "换个分类或筛选条件试试")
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
                        } else if !model.hasMore && model.movies.count > 12 {
                            Text("已经到底了")
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.tertiary)
                                .padding(.vertical, 16)
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            .refreshable {
                guard let site else { return }
                await model.load(site: site, typeID: route.typeId, fresh: true)
            }
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.background, for: .navigationBar)
        .task {
            guard let site else { return }
            await model.load(site: site, typeID: route.typeId)
        }
        .sheet(isPresented: $showFilter) {
            FilterSheet(groups: model.filters, selected: model.selectedFilters) { values in
                guard let site else { return }
                Task { await model.applyFilters(values, site: site, typeID: route.typeId) }
            }
        }
    }

    private var headerRow: some View {
        HStack {
            Text("\(model.movies.count) 部影片")
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(AppTheme.tertiary)
            Spacer()
            if !model.filters.isEmpty {
                Button {
                    showFilter = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "line.3.horizontal.decrease")
                        Text(model.hasActiveFilter ? "已筛选" : "筛选")
                    }
                    .font(.system(size: AppTheme.fsLabel, weight: .medium))
                    .foregroundStyle(model.hasActiveFilter ? .white : AppTheme.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(model.hasActiveFilter ? AppTheme.accent : AppTheme.surfaceRaised))
                }
                .pressable(0.92)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }
}
