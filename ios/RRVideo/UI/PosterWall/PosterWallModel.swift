import SwiftUI

/// 新版首页的数据模型（2026-12-12 起：只剩「精选」一条长页，20+ 个栏目）。
///
/// 取数是**渐进式**的：每一行在自己的任务里取，谁先回来谁先上屏，
/// 不再等所有行都取完才一次性渲染 —— 精选有 20 多行、豆瓣请求又要串行排队，
/// 一次性渲染会让首屏空等十秒以上。
///
/// 去重（2026-12-13）：首页同时挂豆瓣 / TMDB / IMDb / AniList，同一部片会以
/// 中文名、英文名、日文名各出现一次。这里在**行内**与**跨行**两级都做去重，
/// 规则见 `CatalogIdentity`：外部 ID 相同，或归一标题相同 + 年份 ±1 + 形态兼容。
/// 跨行去重保留**先到的栏目**（栏目顺序 = 编辑优先级），所以「一周口碑榜」里的
/// 《肖申克的救赎》不会在「剧情片」「九十年代」里再出现一次。
@MainActor
final class PosterWallModel: ObservableObject {
    /// ★全局唯一实例：首页与「为你推荐」详情页共用同一份数据与同一套排序，
    ///   否则两边会各算一遍推荐池，出现「首页一组、点进去另一组」。
    static let shared = PosterWallModel()


    @Published private(set) var featuredRows: [CatalogPlaylist] = []
    @Published private(set) var rows: [String: [CatalogWork]] = [:]
    /// 「为你推荐」行：全部已到行的合集按口味重排（在模型里算，避免每次渲染都排序一遍）。
    @Published private(set) var recommendWorks: [CatalogWork] = []
    /// 「为你推荐 → 全部」页的额外候选（刷新时从这里换一批）。
    @Published private(set) var recommendPool: [CatalogWork] = []
    /// 推荐轮换偏移：每次刷新把候选池整体旋转一段，换一批片子。
    private var recommendRotation = 0
    @Published private(set) var isLoading = false
    @Published private(set) var didLoadOnce = false
    /// 「为你推荐」页刷新状态：独立的转圈/进度，不和首页初次加载混用。
    @Published private(set) var isRerolling = false
    @Published private(set) var rerollFinished = 0
    @Published private(set) var rerollTotal = 0
    @Published private(set) var heroWork: CatalogWork?
    /// 已翻译文本（原文 → 译文）。标题译文回写到 `rows` / `heroWork`，卡片显示「译」。
    @Published private(set) var translations: [String: String] = [:]
    private var queuedTexts: Set<String> = []
    /// 归一化标题的缓存（原文 → `Title`）：首页一次加载要重建十几遍推荐池，
    /// 不复用的话每遍都会跑一遍正则归一化（几百条 × 十几个标题）。
    private var titleCache: [String: CatalogIdentity.Title] = [:]
    /// 每行抓取上限。首页仍只展示前 20 条，候选池使用全部 50 条。
    private static let rowFetchLimit = 50
    /// 行内展示上限。
    private static let rowDisplayLimit = 20

    /// 给翻译宿主取下一批待翻文本（无中文标题；每批 ≤12，避免一次请求过多）。
    func nextTranslationBatch() -> [String] {
        var output: [String] = []
        for list in rows.values {
            for work in list where !TextCJK.contains(work.title) {
                if translations[work.title] != nil || queuedTexts.contains(work.title) { continue }
                if !output.contains(work.title) { output.append(work.title) }
                if output.count >= 12 { return output }
            }
        }
        return output
    }

    /// 宿主提交一批译文后回写：标题替换为中文，保留「译」标记；简介同类处理。
    func applyTranslations(_ batch: [String: String]) {
        guard !batch.isEmpty else { return }
        translations.merge(batch) { _, new in new }
        let rewrite = { (works: [CatalogWork]) -> [CatalogWork] in
            works.map { work in
                var copy = work
                if let text = batch[work.title] {
                    copy.title = text
                    copy.titleIsTranslated = true
                    // 原文保留在别名里，翻译后的标题也能参与后续身份比对。
                    if !copy.aliases.contains(work.title) { copy.aliases.append(work.title) }
                }
                if !work.intro.isEmpty, let text = batch[work.intro] {
                    copy.intro = text
                    copy.introIsTranslated = true
                }
                return copy
            }
        }
        rows = rows.mapValues(rewrite)
        poolRows = poolRows.mapValues(rewrite)
        recommendWorks = rewrite(recommendWorks)
        recommendPool = rewrite(recommendPool)
        if let hero = heroWork {
            heroWork = rewrite([hero]).first
        }
        // 译文让「英文名 / 罗马音」变成中文名，归一化结果随之改变（去重与排序都按新标题重算）。
        titleCache = [:]
        rebuildRecommendations(profile: currentProfile, watched: currentWatched)
    }

    /// 最近一次 `loadFeatured` 用的偏好（译文回写后重算推荐池要用）。
    private var currentProfile = TasteProfile()
    /// 最近一次重建推荐用的「已看过」快照（译文回写后重算推荐池要用）。
    private var currentWatched = WatchHistoryStore()
    /// 已看过的只读索引：`publish` 每行到达都要重扫一次全部卡片，
    /// 直接用 300 条记录线性比对会卡主线程（20 行 × 400 卡 × 300 条）。
    private var watchIndex = WatchIndex(WatchHistoryStore())

    func markQueued(_ texts: [String]) {
        for text in texts { queuedTexts.insert(text) }
    }

    private let service = CatalogService.shared
    private var generation = 0
    /// 最近一次完成加载所用的设置/凭据 key；返回首页时据此跳过重拉。
    private var loadedKey: String?
    /// 刷新期间保留的旧行：某个栏目新数据还没到就先继续显示旧内容。
    private var fallbackRows: [String: [CatalogWork]] = [:]
    /// 候选池专用的深行数据（每行最多 50 条）；首页展示仍只用 `rows` 的前 20 条。
    private var poolRows: [String: [CatalogWork]] = [:]
    private var fallbackPoolRows: [String: [CatalogWork]] = [:]
    /// 推荐池刷新偏移：每次「换一批」向下取更深一页，避免只在同一批里旋转。
    private var poolRefreshOffset = 0

    // MARK: - 精选

    func loadFeatured(settings: AppSettings, forceRefresh: Bool = false) async {
        await loadFeatured(settings: settings, watched: WatchHistoryStore(),
                           forceRefresh: forceRefresh)
    }

    func loadFeatured(settings: AppSettings, watched: WatchHistoryStore,
                      key: String? = nil, forceRefresh: Bool = false) async {
        // 返回首页时 SwiftUI 会重新触发 `.task`：设置没变且已经加载过就直接复用，
        // 不要把整页清空重拉（这是返回首页卡顿/闪白的主因）。
        if !forceRefresh, let key, key == loadedKey, didLoadOnce { return }

        generation += 1
        let token = generation
        isLoading = true
        let keyChanged = key != loadedKey
        if keyChanged { heroWork = nil }
        titleCache = [:]
        let lists = enabledHomeRows(settings)
        featuredRows = lists
        // 刷新期间保留旧行；新数据到达后逐行替换，没到达的栏目继续显示旧内容。
        fallbackRows = rows
        fallbackPoolRows = poolRows
        poolRows = [:]
        poolRefreshOffset = 0
        recommendRotation = 0
        let profile = settings.tasteProfile
        currentProfile = profile
        currentWatched = watched
        watchIndex = WatchIndex(watched)
        let service = self.service

        // ★行的顺序要保留：取数是并发的，但跨行去重必须按栏目优先级决定「谁留下」，
        //   所以先收集每行的原始结果，等全部到齐后按 `lists` 顺序一次性去重。
        //   每一行到达时仍先单独上屏（行内已去重），用户不用等最后一行。
        var arrived: [String: [CatalogWork]] = [:]
        var lastPublish = Date.distantPast
        await withTaskGroup(of: (CatalogPlaylist, [CatalogWork]).self) { group in
            for list in lists {
                group.addTask {
                    let page = await service.playlist(list, offset: 0,
                                                      limit: Self.rowFetchLimit,
                                                      forceRefresh: forceRefresh)
                    return (list, page.works)
                }
            }
            for await (list, works) in group {
                guard token == generation else { return }
                arrived[list.id] = works
                // 20 个栏目全部到达时逐行重建整页代价很高；按 120ms 合并，
                // 首行仍然立即上屏，其余行随批次出现。
                if Date().timeIntervalSince(lastPublish) > 0.12 {
                    publish(arrived: arrived, lists: lists, profile: profile,
                            fallback: fallbackRows, fallbackPool: fallbackPoolRows)
                    lastPublish = Date()
                }
            }
        }
        guard token == generation else { return }
        publish(arrived: arrived, lists: lists, profile: profile,
                fallback: fallbackRows, fallbackPool: fallbackPoolRows)
        fallbackRows = [:]
        fallbackPoolRows = [:]
        isLoading = false
        didLoadOnce = true
        loadedKey = key
    }

    /// 按栏目顺序重算整页：行内去重 → 跨行去重 → 落进 `rows` / `poolRows`，再算主推卡与推荐池。
    private func publish(arrived: [String: [CatalogWork]],
                         lists: [CatalogPlaylist], profile: TasteProfile,
                         fallback: [String: [CatalogWork]] = [:],
                         fallbackPool: [String: [CatalogWork]] = [:]) {
        var cross = CatalogIdentity.DedupeIndex()
        var published: [String: [CatalogWork]] = [:]
        var publishedPool: [String: [CatalogWork]] = [:]
        for list in lists {
            guard let works = arrived[list.id] ?? fallback[list.id] ?? fallbackPool[list.id] else { continue }
            // ① 行内去重：同一行的条目可能只是重复抓取（分页叠了）或不同语言同一部。
            var rowIndex = CatalogIdentity.DedupeIndex()
            var unique: [CatalogWork] = []
            for work in works {
                let titles = titles(for: work)
                guard rowIndex.insert(work, titles: titles) else { continue }
                // ② 跨行去重：前面栏目已经出现过的不再进本行。
                guard cross.insert(work, titles: titles) else { continue }
                unique.append(work)
            }
            let tuned = applyTaste(unique, profile: profile)
            // ③ 回填「已看过」标记（`watched` 不参与目录缓存，只在展示层贴标签）。
            let stamped = tuned.map { work -> CatalogWork in
                var copy = work
                copy.watched = watchIndex.contains(work)
                return copy
            }
            published[list.id] = Array(stamped.prefix(Self.rowDisplayLimit))
            // 候选池使用同一行的更深处（最多 50 条），首页展示仍是前 20 条。
            publishedPool[list.id] = Array(stamped.prefix(Self.rowFetchLimit))
        }
        rows = published
        poolRows = publishedPool
        refreshDerived(profile: profile)
    }

    /// 「已看过」标记变化后调用：重贴每行卡片的标记，并重建推荐池。
    ///
    /// 不重新取数 —— 标记只影响展示与推荐筛选，不需要再打一遍豆瓣。
    func applyWatched(_ watched: WatchHistoryStore, profile: TasteProfile) {
        currentWatched = watched
        currentProfile = profile
        watchIndex = WatchIndex(watched)
        rows = rows.mapValues { list in
            list.map { work in
                var copy = work
                copy.watched = watched.contains(work)
                return copy
            }
        }
        poolRows = poolRows.mapValues { list in
            list.map { work in
                var copy = work
                copy.watched = watched.contains(work)
                return copy
            }
        }
        if let hero = heroWork {
            heroWork = rows.values.flatMap { $0 }.first { $0.id == hero.id } ?? hero
        }
        rebuildRecommendations(profile: profile, watched: watched)
    }

    /// 归一化标题（带缓存）。翻译回写后标题会变，所以缓存以**当前字符串**为键。
    private func titles(for work: CatalogWork) -> [CatalogIdentity.Title] {
        var strings = CatalogIdentity.titleStrings(work)
        strings.append(contentsOf: work.aliases)
        var output: [CatalogIdentity.Title] = []
        var seen: Set<CatalogIdentity.Title> = []
        for raw in strings {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.hasPrefix("MyAnimeList#") else { continue }
            let title: CatalogIdentity.Title
            if let cached = titleCache[text] {
                title = cached
            } else {
                title = CatalogIdentity.title(text)
                titleCache[text] = title
            }
            guard title.isValid, seen.insert(title).inserted else { continue }
            output.append(title)
        }
        return output
    }

    /// 主推卡 + 为你推荐：都从当前已到的行里算。
    ///
    /// 「为你推荐」的候选池上限。首页与「全部」页共用同一份池与同一套排序。
    private static let recommendPoolSize = 160
    /// 「为你推荐」首页展示条数。
    static let recommendHomeLimit = 20
    /// 每次「换一批」向下翻的条数。取 50 与每页抓取上限一致，
    /// 保证 Douban（offset 分页）与 IMDb/TMDB（页码分页）都能真正翻到下一页。
    private static let poolRefreshStride = 50

    /// 主推卡 + 为你推荐：都从当前已到的行里算。
    ///
    /// 候选池按**行列轮流取**（每行第 1 张、第 2 张……）：
    ///   - 多个角度混排，不会让某一行的片子霸屏；
    ///   - 同 id 去重（豆瓣 Top 250 与题材行常有同一部片）；
    ///   - 不依赖 `Dictionary` 的遍历顺序，结果每次一致。
    private func refreshDerived(profile: TasteProfile) {
        if heroWork == nil { heroWork = heroPriorityWork() }
        rebuildRecommendations(profile: profile, watched: currentWatched)
    }

    /// 重建推荐：候选池（已按口味排序）+ 首页前 20 条。
    ///
    /// 首页与详情页都读同一份 `recommendPool`，所以**顺序天然一致**；
    /// 轮换偏移只在用户点「刷新」时推进（见 `rotateRecommendations`）。
    /// `watched` 里的条目会被剔除（「已看过的不再推荐」）。
    func rebuildRecommendations(profile: TasteProfile, watched: WatchHistoryStore = WatchHistoryStore()) {
        currentProfile = profile
        currentWatched = watched
        watchIndex = WatchIndex(watched)
        recommendPool = recommendedPool(profile: profile, excludingWatched: watched)
        recommendWorks = Array(recommendPool.prefix(Self.recommendHomeLimit))
    }

    /// 「为你推荐」刷新：向每个近期栏目取**更深一页**，再从新候选里重排。
    ///
    /// 不再重取首页展示行（那会把整页换掉），也不只在原来 20 条里旋转 ——
    /// 用户点「换一批」时应该看到真正的新候选；深页取不到时才回退到旋转。
    func rerollRecommendations(settings: AppSettings, watched: WatchHistoryStore) async {
        let profile = settings.tasteProfile
        currentProfile = profile
        currentWatched = watched
        generation += 1
        let token = generation
        isLoading = true
        isRerolling = true
        rerollFinished = 0
        rerollTotal = 0
        defer { isRerolling = false }
        titleCache = [:]
        await CatalogService.shared.clearBridgeCache()

        if featuredRows.isEmpty {
            await loadFeatured(settings: settings, watched: watched, forceRefresh: true)
            return
        }

        let refreshed = await refreshRecommendationPool(settings: settings,
                                                        watched: watched,
                                                        profile: profile,
                                                        token: token)
        guard token == generation else { return }
        isLoading = false
        didLoadOnce = true
        if !refreshed {
            // 深页取不到新内容（离线 / 源已到底）：退化为旋转，保证按钮有反馈。
            rotateRecommendations(profile: profile)
        }
    }

    /// 只刷新候选池：按 `poolRefreshStride` 向下取更深一页，首页 `rows` 不动。
    private func refreshRecommendationPool(settings: AppSettings, watched: WatchHistoryStore,
                                           profile: TasteProfile, token: Int) async -> Bool {
        let lists = featuredRows.filter { !HomeCatalog.poolExcludedIDs.contains($0.id) }
        guard !lists.isEmpty else { return false }
        rerollTotal = lists.count
        rerollFinished = 0
        let nextOffset = poolRefreshOffset + Self.poolRefreshStride
        let offset = nextOffset > 300 ? 0 : nextOffset
        let service = self.service

        var arrived: [String: [CatalogWork]] = [:]
        await withTaskGroup(of: (CatalogPlaylist, [CatalogWork]).self) { group in
            for list in lists {
                group.addTask {
                    var page = await service.playlist(list, offset: offset,
                                                      limit: Self.rowFetchLimit,
                                                      forceRefresh: true)
                    // 深页为空（榜单只有一页）时回到第一页，至少能换一批。
                    if page.works.isEmpty, offset > 0 {
                        page = await service.playlist(list, offset: 0,
                                                      limit: Self.rowFetchLimit,
                                                      forceRefresh: true)
                    }
                    return (list, page.works)
                }
            }
            for await (list, works) in group {
                guard token == generation else { return }
                arrived[list.id] = works
                rerollFinished = min(rerollTotal, rerollFinished + 1)
            }
        }
        guard token == generation else { return false }
        guard arrived.values.contains(where: { !$0.isEmpty }) else { return false }
        poolRefreshOffset = offset

        var nextPool: [String: [CatalogWork]] = [:]
        for list in lists {
            guard let works = arrived[list.id], !works.isEmpty else { continue }
            var rowIndex = CatalogIdentity.DedupeIndex()
            var unique: [CatalogWork] = []
            for work in works {
                let titles = titles(for: work)
                guard rowIndex.insert(work, titles: titles) else { continue }
                unique.append(work)
            }
            let tuned = applyTaste(unique, profile: profile)
            nextPool[list.id] = Array(tuned.prefix(Self.rowFetchLimit)).map { work in
                var copy = work
                copy.watched = watchIndex.contains(work)
                return copy
            }
        }
        guard token == generation else { return false }
        poolRows = nextPool
        rebuildRecommendations(profile: profile, watched: watched)
        return true
    }

    /// 「为你推荐」刷新：候选池整体旋转一段再取前 N 条，首页同步换。
    ///
    /// 规则和第一遍完全一样（同一个池、同一套打分），只是从池里换个位置开始取，
    /// 所以刷新出来的仍然是「符合口味」的片子，只是不再是同一批。
    func rotateRecommendations(profile: TasteProfile) {
        guard recommendPool.count > Self.recommendHomeLimit else { return }
        let stride = Self.recommendHomeLimit / 2
        recommendRotation = (recommendRotation + stride) % recommendPool.count
        let rotated = Array(recommendPool[recommendRotation...]) + Array(recommendPool[..<recommendRotation])
        recommendPool = rotated
        recommendWorks = Array(rotated.prefix(Self.recommendHomeLimit))
    }

    /// 「为你推荐」详情页的候选池：**已看过的条目直接剔除**（用户明确要求：
    /// 「已看过的节目就不需要再推荐了」）。首页那一行仍然保留已看过的片，
    /// 因为栏目是有编辑意图的榜单/题材，把它们藏掉会让行变短、也会让用户
    /// 找不到自己刚看过的片；只有「为你推荐」这种「猜你想看」才是纯推荐语义。
    func recommendedPool(profile: TasteProfile, excludingWatched watched: WatchHistoryStore) -> [CatalogWork] {
        var index = CatalogIdentity.DedupeIndex()
        var mix: [CatalogWork] = []
        var round = 0
        // 经典影史榜只留在首页展示，不参与「为你推荐」；
        // 候选池优先使用每行的深数据（最多 50 条），避免只看榜首。
        let eligible = featuredRows.filter { !HomeCatalog.poolExcludedIDs.contains($0.id) }
        while mix.count < Self.recommendPoolSize {
            var added = false
            for list in eligible {
                guard let works = poolRows[list.id] ?? rows[list.id], round < works.count else { continue }
                let work = works[round]
                guard !watched.contains(work) else { continue }
                // ★中英文重复防线：只有英文/罗马音、且没有桥接到中文条目的作品
                //   不进推荐池。它们仍保留在 IMDb / AniList 栏目里；
                //   否则 `The Last of Us` 与 `最后生还者` 会被当成两部并排推荐。
                guard CatalogIdentity.hasChineseTitle(work) else { continue }
                if index.insert(work, titles: titles(for: work)) {
                    mix.append(work)
                    added = true
                }
                if mix.count >= Self.recommendPoolSize { break }
            }
            guard added else { break }
            round += 1
        }
        return rankRecommendations(mix, profile: profile)
    }

    /// 推荐池排序：**即使口味为空也按近期优先**，再叠加口味、评分与评价人数。
    /// 旧的 `applyTaste` 在空口味下会原样返回，导致「为你推荐」= 各榜榜首轮播。
    private func rankRecommendations(_ works: [CatalogWork], profile: TasteProfile) -> [CatalogWork] {
        let blocked = Set(profile.blockedGenres)
        let filtered = works.filter { work in
            !work.genres.contains(where: { blocked.contains($0) })
        }
        let scorer = TasteScorer(profile: profile)
        let currentYear = Calendar(identifier: .gregorian).component(.year, from: Date())
        return filtered.sorted { lhs, rhs in
            let l = recommendationScore(lhs, scorer: scorer, currentYear: currentYear)
            let r = recommendationScore(rhs, scorer: scorer, currentYear: currentYear)
            if l != r { return l > r }
            if (lhs.rating ?? 0) != (rhs.rating ?? 0) { return (lhs.rating ?? 0) > (rhs.rating ?? 0) }
            if (lhs.ratingCount ?? 0) != (rhs.ratingCount ?? 0) {
                return (lhs.ratingCount ?? 0) > (rhs.ratingCount ?? 0)
            }
            return lhs.id < rhs.id
        }
    }

    private func recommendationScore(_ work: CatalogWork, scorer: TasteScorer,
                                     currentYear: Int) -> Double {
        var score = scorer.score(work)
        guard let year = work.year else { return score }
        if year >= currentYear {
            score += 3
        } else if year >= currentYear - 1 {
            score += 2
        } else if year >= currentYear - 2 {
            score += 1
        } else if year >= currentYear - 5 {
            score += 0.4
        }
        return score
    }

    /// 主推卡：按 `HomeCatalog.heroPriority` 取第一个有内容的行。
    private func heroPriorityWork() -> CatalogWork? {
        for id in HomeCatalog.heroPriority {
            if let work = rows[id]?.first { return work }
        }
        // 优先级行都没到（或都被口味筛空）时，退到首页顺序里第一行有内容的栏目。
        for list in featuredRows {
            if let work = rows[list.id]?.first { return work }
        }
        return nil
    }

    /// 按数据源开关过滤行：IMDb / AniList 关掉时，对应的行直接不出现。
    /// TMDB 行不在这里过滤 —— 没配凭据时那一行为空，界面自然不画。
    private func enabledHomeRows(_ settings: AppSettings) -> [CatalogPlaylist] {
        HomeCatalog.rows.filter { list in
            switch list.source {
            case .imdb: return settings.imdbChartsEnabled
            case .anilist: return settings.aniListEnabled
            default: return true
            }
        }
    }

    /// 下拉刷新：绕过列表缓存重新取。
    func refreshFeatured(settings: AppSettings, key: String? = nil) async {
        await loadFeatured(settings: settings, watched: currentWatched,
                           key: key, forceRefresh: true)
    }

    // MARK: - 口味排序

    /// 偏好只影响排序与选片；“不想看”是硬过滤。
    ///
    /// 打分维度（2026-12-12 细化后）：
    ///   - **题材命中**：优先看是否命中用户选的题材（+2.2），其次内容形态（+1.6）、地区（+0.9）、年代（+0.7）；
    ///   - **评分 / 热度**：评分按 7 分线归一（+0.6 上限），评价人数 >10 万再 +0.3；
    ///   - **新鲜度**：`fresh` 近三年的片子加成，`hot` 高评价人数加成，`award` 高评分加成；
    ///   - **门槛**：低于 `minRating` 或少于 `minVotes` 的条目**降权 1.5**（不是丢弃，
    ///     候选不足时还能补位），并排在门槛内的片子之后。
    func applyTaste(_ works: [CatalogWork], profile: TasteProfile) -> [CatalogWork] {
        let blocked = Set(profile.blockedGenres)
        let filtered = works.filter { work in
            !work.genres.contains(where: { blocked.contains($0) })
        }
        guard !profile.isEmpty else { return filtered }
        let scorer = TasteScorer(profile: profile)
        return filtered.sorted { lhs, rhs in
            let l = scorer.score(lhs)
            let r = scorer.score(rhs)
            if l != r { return l > r }
            // 同分时按评分、再按 id 稳定排序（同一份数据每次顺序一致）。
            if (lhs.rating ?? 0) != (rhs.rating ?? 0) { return (lhs.rating ?? 0) > (rhs.rating ?? 0) }
            return lhs.id < rhs.id
        }
    }
}

/// 口味打分器：纯值类型，便于在探针里直接断言。
struct TasteScorer {
    let preferredGenres: Set<String>
    let preferredKinds: Set<CatalogKind>
    let preferredRegions: Set<String>
    let preferredEras: ClosedRange<Int>?
    let minRating: Double
    let minVotes: Int
    let freshness: String
    let isPassive: Bool

    init(profile: TasteProfile) {
        preferredGenres = Set(profile.genres)
        preferredKinds = Set(profile.media.compactMap { CatalogTaxonomy.kind(named: $0)?.kind })
        preferredRegions = Set(profile.regions)
        // 年代取第一个入选的区间（多选时合并成最小…最大）。
        let eras = profile.eras.compactMap { name in
            CatalogTaxonomy.eras.first { $0.name == name }
        }
        if let first = eras.first {
            let lows = eras.map(\.from)
            let highs = eras.map(\.to)
            preferredEras = (lows.min() ?? first.from)...(highs.max() ?? first.to)
        } else {
            preferredEras = nil
        }
        minRating = profile.minRating
        minVotes = profile.minVotes
        freshness = profile.freshness
        isPassive = profile.isEmpty
    }

    func score(_ work: CatalogWork) -> Double {
        var score = 0.0
        if !preferredGenres.isEmpty,
           work.genres.contains(where: { preferredGenres.contains($0) }) { score += 2.2 }
        if !preferredKinds.isEmpty, preferredKinds.contains(work.kind) { score += 1.6 }
        if !preferredRegions.isEmpty,
           work.regions.contains(where: { preferredRegions.contains($0) }) { score += 0.9 }
        if let era = preferredEras, let year = work.year, era.contains(year) { score += 0.7 }

        // 评分：7 分以下几乎不给分，9 分以上给满。
        if let rating = work.rating, rating > 0 {
            score += min(0.6, max(0, (rating - 6.5) / 2.5 * 0.6))
            if freshness == "award" { score += rating / 10 * 0.6 }
        }
        if let count = work.ratingCount {
            if count > 100_000 { score += 0.3 }
            if freshness == "hot" { score += min(0.8, Double(count) / 1_000_000) }
        }
        if freshness == "fresh", let year = work.year, year >= 2023 { score += 0.6 }

        // 门槛是降权而不是丢弃：保底页面有内容。
        if minRating > 0, (work.rating ?? 0) < minRating { score -= 1.5 }
        if minVotes > 0, (work.ratingCount ?? 0) < minVotes { score -= 1.5 }
        return score
    }
}
