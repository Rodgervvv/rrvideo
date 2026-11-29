import SwiftUI

/// 首页 Feed：普通单源与聚合多源共用。
/// 聚合模式并发取所有源第一页，只去同源重复，跨源同名条目交给 SeriesMerge 合并（保留 N 个源）。
@MainActor
final class HomeFeedModel: ObservableObject {
    @Published private(set) var classes: [TypeClass] = []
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

    private let service = SourceService()
    private var sites: [Site] = []
    private var classMap: [String: [TypeClass]] = [:]
    private var generation = 0
    private var feedKey = ""
    /// 豆瓣本地缓存快照（只读、零网络），用于横幅选片的「热度/评分」信号。
    private var heroRatings: [String: HeroRating] = [:]
    /// 横幅片单代次：异步补到评分后，只允许最新一代改写 `heroMovies`。
    private var heroRevision = 0

    var hasMore: Bool { page < pageCount }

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
        heroRatings = [:]
        heroRevision += 1
        classes = []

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

    // MARK: - 列表

    private struct FetchResult {
        var movies: [Movie]
        var pageCount: Int
    }

    private func fetchPages(page: Int, fresh: Bool) async -> FetchResult {
        let targetPage = max(1, page)
        var collected: [(Int, [Movie])] = []
        var maxPages = 1

        // 首页恒为「推荐流」：不带 t、不带筛选。按类型浏览走 CategoryView（独立二级页）。
        await withTaskGroup(of: (Int, [Movie], Int).self) { group in
            for site in sites {
                group.addTask { [service] in
                    do {
                        let result = try await service.list(site: site, typeID: "", page: targetPage,
                                                           filters: [:], fresh: fresh)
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
        // 聚合模式**不能按标题去重**：同一个节目在多个源的条目必须全部保留，
        // 否则后面的 SeriesMerge 看不到其它源，卡片永远显示「1 个源」。
        // 只去掉同源同 vodId 的重复；跨源合并交给 SeriesMerge。
        var seen = Set<String>()
        merged = merged.filter { seen.insert($0.id).inserted }
        return FetchResult(movies: merged, pageCount: max(1, maxPages))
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
            // Hero 是编辑推荐位，不是"列表前 8 个"：按新鲜度/年份/豆瓣缓存/连载状态打分，
            // 再按系列去重、按类型限量混排（与鸿蒙 `buildHeroPicks` 同一套规则）。
            // 刷新/翻页不重置 Hero（`append == true` 走上面的分支），避免划到底部时首屏大图被换掉。
            heroRevision += 1
            let revision = heroRevision
            heroMovies = HomeHeroPicker.pick(from: list, limit: 12, ratings: heroRatings)
            loadHeroRatings(for: list, revision: revision)
        }
        page = newPage
        self.pageCount = max(1, pageCount)
        rebuildSeries()
    }

    /// 读豆瓣**本地缓存**补齐横幅选片的评分/热度信号，再重算一次片单。
    /// 只查缓存（`MetaService.cached`），不会在首页发起豆瓣匹配 —— 与鸿蒙分工一致，
    /// 否则十几张轮播每 5 秒一次查询会把匿名配额打满，详情页的评分跟着消失。
    private func loadHeroRatings(for list: [Movie], revision: Int) {
        Task { [weak self] in
            guard let self else { return }
            var ratings: [String: HeroRating] = [:]
            for movie in list.prefix(120) where !movie.pic.isEmpty {
                guard !Task.isCancelled else { return }
                guard let bundle = await MetaService.shared.cached(movie),
                      let douban = bundle.douban,
                      douban.rating > 0 || douban.ratingCount > 0 else { continue }
                ratings[movie.identity] = HeroRating(rating: douban.rating,
                                                     ratingCount: douban.ratingCount)
            }
            guard !Task.isCancelled, revision == self.heroRevision else { return }
            self.heroRatings = ratings
            let picks = HomeHeroPicker.pick(from: self.movies, limit: 12, ratings: ratings)
            if picks.map(\.id) != self.heroMovies.map(\.id) {
                self.heroMovies = picks
            }
        }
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
