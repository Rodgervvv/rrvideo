import SwiftUI

/// 首页 Feed：**单源**推荐流。
///
/// 2026-12-06：首页多源聚合（`aggregateEnabled`）整块移除，回到「当前片源」的推荐流。
/// 跨源浏览由搜索页的按片聚合承担；详情页的跨源找季由 `discoverSeasons` 承担。
@MainActor
final class HomeFeedModel: ObservableObject {
    @Published private(set) var classes: [TypeClass] = []
    @Published private(set) var movies: [Movie] = []
    @Published private(set) var heroMovies: [Movie] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorText: String?
    @Published private(set) var page = 1
    @Published private(set) var pageCount = 1
    @Published private(set) var didLoadOnce = false

    private let service = SourceService()
    private var site: Site?
    private var generation = 0
    private var feedKey = ""
    /// 豆瓣本地缓存快照（只读、零网络），用于横幅选片的「热度/评分」信号。
    private var heroRatings: [String: HeroRating] = [:]
    /// 横幅片单代次：异步补到评分后，只允许最新一代改写 `heroMovies`。
    private var heroRevision = 0
    /// 首屏选片与评分补全都会重算 Hero；用 token 防止慢的那次覆盖新结果。
    private var heroPickToken = 0
    /// 用户偏好类型（由 HomeView 从设置传进来），用于横幅个性化加权。
    private var preferredGenres: Set<String> = []

    var hasMore: Bool { page < pageCount }

    func start(site: Site, preferredGenres: [String] = []) async {
        self.preferredGenres = Set(preferredGenres)
        guard feedKey != site.key || !didLoadOnce else { return }
        feedKey = site.key
        self.site = site
        generation += 1
        let token = generation

        isLoading = true
        errorText = nil
        movies = []
        heroMovies = []
        heroRatings = [:]
        heroRevision += 1
        classes = []

        await loadClasses(token: token)
        guard token == generation else { return }

        let result = await fetchPage(page: 1, fresh: false)
        guard token == generation else { return }
        apply(movies: result.movies, page: 1, pageCount: result.pageCount, append: false)
        if result.movies.isEmpty {
            errorText = "首页加载失败，请检查网络或更换片源"
        }
        isLoading = false
        didLoadOnce = true
    }

    func refresh(site: Site) async {
        self.site = site
        generation += 1
        let token = generation
        isLoading = movies.isEmpty
        errorText = nil
        if classes.isEmpty { await loadClasses(token: token) }
        let result = await fetchPage(page: 1, fresh: true)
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
        let result = await fetchPage(page: page + 1, fresh: false)
        guard token == generation else { isLoadingMore = false; return }
        apply(movies: result.movies, page: page + 1, pageCount: result.pageCount, append: true)
        isLoadingMore = false
    }

    // MARK: - 分类

    private func loadClasses(token: Int) async {
        guard let site else { return }
        let list = (try? await service.fetchClasses(site: site, fresh: false)) ?? []
        guard token == generation else { return }
        classes = list
    }

    // MARK: - 列表

    private struct FetchResult {
        var movies: [Movie]
        var pageCount: Int
    }

    private func fetchPage(page: Int, fresh: Bool) async -> FetchResult {
        guard let site else { return FetchResult(movies: [], pageCount: 1) }
        let targetPage = max(1, page)
        // 首页恒为「推荐流」：不带 t、不带筛选。按类型浏览走 CategoryView（独立二级页）。
        guard let result = try? await service.list(site: site, typeID: "", page: targetPage,
                                                   filters: [:], fresh: fresh) else {
            return FetchResult(movies: [], pageCount: 1)
        }
        var seen = Set<String>()
        let list = result.list.filter { !$0.name.isEmpty && seen.insert($0.id).inserted }
        return FetchResult(movies: list, pageCount: max(1, result.pageCount))
    }

    private func apply(movies list: [Movie], page newPage: Int, pageCount: Int, append: Bool) {
        if append {
            var seen = Set(movies.map(\.id))
            var merged = movies
            for item in list where seen.insert(item.id).inserted {
                merged.append(item)
            }
            movies = merged
        } else {
            movies = list
            // Hero 是编辑推荐位，不是"列表前 8 个"：按新鲜度/年份/豆瓣缓存/连载状态打分，
            // 再按系列去重、按类型限量混排（与鸿蒙 `buildHeroPicks` 同一套规则）。
            // 刷新/翻页不重置 Hero（`append == true` 走上面的分支），避免划到底部时首屏大图被换掉。
            heroRevision += 1
            heroPickToken += 1
            let revision = heroRevision
            let pickToken = heroPickToken
            let ratings = heroRatings
            let genres = preferredGenres
            // 120 条候选的系列归一/打分放到后台，别占首屏主线程。
            Task.detached(priority: .userInitiated) { [weak self] in
                let picks = HomeHeroPicker.pick(from: list, limit: 12, ratings: ratings,
                                                preferredGenres: genres)
                await MainActor.run { [weak self] in
                    guard let self, pickToken == self.heroPickToken,
                          revision == self.heroRevision else { return }
                    self.heroMovies = picks
                }
            }
            loadHeroRatings(for: list, revision: revision)
        }
        page = newPage
        self.pageCount = max(1, pageCount)
    }

    /// 读豆瓣**本地缓存**补齐横幅选片的评分/热度信号，再重算一次片单。
    /// 只查缓存（`MetaService.cached`），不会在首页发起豆瓣匹配 —— 与鸿蒙分工一致，
    /// 否则十几张轮播每 5 秒一次查询会把匿名配额打满，详情页的评分跟着消失。
    private func loadHeroRatings(for list: [Movie], revision: Int) {
        let candidates = Array(list.prefix(120))
        let snapshot = movies
        let genres = preferredGenres
        Task.detached(priority: .utility) { [weak self] in
            var ratings: [String: HeroRating] = [:]
            for movie in candidates where !movie.pic.isEmpty {
                guard !Task.isCancelled else { return }
                guard let bundle = await MetaService.shared.cached(movie),
                      let douban = bundle.douban,
                      douban.rating > 0 || douban.ratingCount > 0 else { continue }
                ratings[movie.identity] = HeroRating(rating: douban.rating,
                                                     ratingCount: douban.ratingCount)
            }
            guard !Task.isCancelled else { return }
            let picks = HomeHeroPicker.pick(from: snapshot, limit: 12, ratings: ratings,
                                            preferredGenres: genres)
            await MainActor.run { [weak self, ratings] in
                guard let self, revision == self.heroRevision else { return }
                self.heroPickToken += 1
                self.heroRatings = ratings
                if picks.map(\.id) != self.heroMovies.map(\.id) {
                    self.heroMovies = picks
                }
            }
        }
    }
}
