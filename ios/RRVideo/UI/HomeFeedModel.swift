import SwiftUI

/// 首页 Feed：普通单源与聚合多源共用。
/// 聚合模式按分类名跨源映射 typeId，并发取第一页，按片名归一去重。
@MainActor
final class HomeFeedModel: ObservableObject {
    @Published private(set) var classes: [TypeClass] = []
    @Published private(set) var filters: [FilterGroup] = []
    @Published private(set) var movies: [Movie] = []
    /// 聚合模式下的**系列卡**（同一部剧的各季并成一张）。
    /// 单源模式恒为空 —— 单源的每一季本来就是独立条目，合并会少掉入口。
    @Published private(set) var seriesGroups: [SeriesGroup] = []
    @Published private(set) var heroMovies: [Movie] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorText: String?
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1
    @Published private(set) var didLoadOnce = false
    @Published private(set) var aggregate = false
    @Published private(set) var aggregateSiteCount = 0
    @Published var selectedTypeID = ""
    @Published var selectedFilters: [String: String] = [:]

    private let service = SourceService()
    private var sites: [Site] = []
    private var classMap: [String: [TypeClass]] = [:]
    private var generation = 0
    private var feedKey = ""

    var hasMore: Bool { page < pageCount }
    var hasActiveFilter: Bool { !selectedFilters.isEmpty }
    var selectedTypeName: String {
        classes.first { $0.typeId == selectedTypeID }?.typeName ?? "影视"
    }

    func start(site: Site, allSites: [Site], aggregate requested: Bool) async {
        let useAggregate = requested && allSites.count > 1
        let list = useAggregate ? allSites : [site]
        let key = useAggregate ? "aggregate:\(allSites.map(\.key).joined(separator: ","))" : site.key
        guard feedKey != key || !didLoadOnce else { return }
        feedKey = key
        aggregate = useAggregate
        aggregateSiteCount = list.count
        sites = list
        generation += 1
        let token = generation

        isLoading = true
        errorText = nil
        movies = []
        seriesGroups = []
        heroMovies = []
        classes = []
        filters = []
        selectedTypeID = ""
        selectedFilters = [:]

        await loadClasses(token: token)
        guard token == generation else { return }

        let result = await fetchPages(page: 1, fresh: false)
        guard token == generation else { return }
        apply(movies: result.movies, page: 1, pageCount: result.pageCount, append: false)
        if result.movies.isEmpty {
            errorText = "首页加载失败，请检查网络或更换片源"
        }
        isLoading = false
        didLoadOnce = true
    }

    func refresh(site: Site, allSites: [Site]) async {
        generation += 1
        let token = generation
        isLoading = movies.isEmpty
        errorText = nil
        if classes.isEmpty { await loadClasses(token: token) }
        let result = await fetchPages(page: 1, fresh: true)
        guard token == generation else { return }
        if !result.movies.isEmpty {
            apply(movies: result.movies, page: 1, pageCount: result.pageCount, append: false)
        } else if movies.isEmpty {
            errorText = "刷新失败，请稍后重试"
        }
        isLoading = false
        didLoadOnce = true
    }

    func selectType(_ typeID: String) async {
        guard typeID != selectedTypeID || movies.isEmpty else { return }
        generation += 1
        let token = generation
        selectedTypeID = typeID
        selectedFilters = [:]
        isLoading = true
        errorText = nil
        movies = []
        seriesGroups = []
        let result = await fetchPages(page: 1, fresh: false)
        guard token == generation else { return }
        apply(movies: result.movies, page: 1, pageCount: result.pageCount, append: false)
        if result.movies.isEmpty { errorText = "该分类暂无内容，换一个分类试试" }
        isLoading = false
        if !aggregate, let site = sites.first {
            await loadFilters(typeID: typeID, token: token, site: site)
        }
    }

    func applyFilters(_ values: [String: String], site: Site) async {
        selectedFilters = values
        generation += 1
        let token = generation
        isLoading = true
        errorText = nil
        let result = await fetchPages(page: 1, fresh: true)
        guard token == generation else { return }
        apply(movies: result.movies, page: 1, pageCount: result.pageCount, append: false)
        if result.movies.isEmpty { errorText = "筛选结果为空" }
        isLoading = false
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        let token = generation
        let result = await fetchPages(page: page + 1, fresh: false)
        guard token == generation else { isLoadingMore = false; return }
        apply(movies: result.movies, page: page + 1, pageCount: result.pageCount, append: true)
        isLoadingMore = false
    }

    // MARK: - 分类

    private func loadClasses(token: Int) async {
        var map: [String: [TypeClass]] = [:]
        await withTaskGroup(of: (String, [TypeClass]).self) { group in
            for site in sites {
                group.addTask { [service] in
                    let list = (try? await service.fetchClasses(site: site, fresh: false)) ?? []
                    return (site.key, list)
                }
            }
            for await (key, list) in group {
                map[key] = list
            }
        }
        guard token == generation else { return }
        classMap = map

        if aggregate {
            var ordered: [TypeClass] = []
            var seen = Set<String>()
            for site in sites {
                for item in map[site.key] ?? [] where !item.typeName.isEmpty && !seen.contains(item.typeName) {
                    seen.insert(item.typeName)
                    ordered.append(TypeClass(typeId: "name:\(item.typeName)", typeName: item.typeName, typePid: "0"))
                }
            }
            classes = ordered
        } else if let site = sites.first {
            classes = map[site.key] ?? []
        }
    }

    private func loadFilters(typeID: String, token: Int, site: Site? = nil) async {
        guard let target = site ?? sites.first else { return }
        let groups = await service.filters(site: target, typeID: typeID)
        guard token == generation else { return }
        filters = groups
    }

    // MARK: - 列表

    private struct FetchResult {
        var movies: [Movie]
        var pageCount: Int
    }

    private func fetchPages(page: Int, fresh: Bool) async -> FetchResult {
        let targetPage = max(1, page)
        var collected: [(Int, [Movie])] = []
        var maxPages = 1
        let selection = selectedTypeID
        let filterValues = selectedFilters

        await withTaskGroup(of: (Int, [Movie], Int).self) { group in
            for site in sites {
                guard let typeID = resolveTypeID(for: site, selection: selection) else { continue }
                group.addTask { [service] in
                    do {
                        let result = try await service.list(site: site, typeID: typeID, page: targetPage,
                                                           filters: filterValues, fresh: fresh)
                        return (targetPage, result.list, result.pageCount)
                    } catch {
                        return (targetPage, [], 1)
                    }
                }
            }
            for await (_, list, pages) in group {
                collected.append((pages, list))
                maxPages = max(maxPages, pages)
            }
        }

        var merged: [Movie] = []
        for (_, list) in collected {
            merged.append(contentsOf: list.filter { !$0.name.isEmpty })
        }
        if aggregate {
            merged = dedupeByTitle(merged)
        } else {
            var seen = Set<String>()
            merged = merged.filter { seen.insert($0.id).inserted }
        }
        return FetchResult(movies: merged, pageCount: max(1, maxPages))
    }

    private func resolveTypeID(for site: Site, selection: String) -> String? {
        if selection.isEmpty { return "" }
        if selection.hasPrefix("name:") {
            let name = String(selection.dropFirst(5))
            return classMap[site.key]?.first(where: { $0.typeName == name })?.typeId
        }
        return selection
    }

    private func dedupeByTitle(_ list: [Movie]) -> [Movie] {
        var best: [String: Movie] = [:]
        var order: [String] = []
        for movie in list {
            let key = TitleMeta.normalized(movie.name).isEmpty ? movie.id : TitleMeta.normalized(movie.name)
            guard let existing = best[key] else {
                best[key] = movie
                order.append(key)
                continue
            }
            best[key] = richer(existing, movie)
        }
        return order.compactMap { best[$0] }
    }

    private func richer(_ lhs: Movie, _ rhs: Movie) -> Movie {
        let lScore = (lhs.pic.isEmpty ? 0 : 2) + (lhs.remarks.isEmpty ? 0 : 1) + (TitleMeta.year(lhs) > 0 ? 1 : 0)
        let rScore = (rhs.pic.isEmpty ? 0 : 2) + (rhs.remarks.isEmpty ? 0 : 1) + (TitleMeta.year(rhs) > 0 ? 1 : 0)
        if rScore != lScore { return rScore > lScore ? rhs : lhs }
        return TitleMeta.year(rhs) > TitleMeta.year(lhs) ? rhs : lhs
    }

    private func apply(movies list: [Movie], page newPage: Int, pageCount: Int, append: Bool) {
        if append {
            var seen = Set(movies.map { aggregate ? TitleMeta.normalized($0.name) : $0.id })
            var merged = movies
            for item in list {
                let key = aggregate ? TitleMeta.normalized(item.name) : item.id
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                merged.append(item)
            }
            movies = merged
        } else {
            movies = list
            // Hero 是编辑推荐位，只在「全部」时更新；切到某个类型时保留原来那几张，
            // 否则点一下「电影」整个首屏大图都换掉，人会以为选错了源。
            // 例外：原来就空（冷启动直接点类型）时，用当前列表补上，否则首屏会留一大块"暂无推荐内容"。
            if selectedTypeID.isEmpty {
                heroMovies = Array(list.filter { !$0.pic.isEmpty }.prefix(8))
                if heroMovies.isEmpty { heroMovies = Array(list.prefix(5)) }
            } else if heroMovies.isEmpty {
                heroMovies = Array(list.filter { !$0.pic.isEmpty }.prefix(8))
                if heroMovies.isEmpty { heroMovies = Array(list.prefix(5)) }
            }
        }
        page = newPage
        self.pageCount = max(1, pageCount)
        rebuildSeries()
    }

    /// 聚合模式下重建系列卡。单源模式清空。
    /// ★必须放在 apply 的末尾统一调用：`movies` 有 4 个赋值点（首屏/刷新/切类型/翻页），
    ///   漏任何一处都会出现「切了类型还留着上个类型的系列卡」。
    private func rebuildSeries() {
        guard aggregate else {
            seriesGroups = []
            return
        }
        seriesGroups = SeriesMerge.merge(movies, currentSiteKey: nil)
    }
}
