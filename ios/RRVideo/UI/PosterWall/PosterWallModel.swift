import SwiftUI

/// 新版首页的数据模型（2026-12-12 起：只剩「精选」一条长页，20+ 个栏目）。
///
/// 取数是**渐进式**的：每一行在自己的任务里取，谁先回来谁先上屏，
/// 不再等所有行都取完才一次性渲染 —— 精选有 20 多行、豆瓣请求又要串行排队，
/// 一次性渲染会让首屏空等十秒以上。
@MainActor
final class PosterWallModel: ObservableObject {

    @Published private(set) var featuredRows: [CatalogPlaylist] = []
    @Published private(set) var rows: [String: [CatalogWork]] = [:]
    /// 「为你推荐」行：全部已到行的合集按口味重排（在模型里算，避免每次渲染都排序一遍）。
    @Published private(set) var recommendWorks: [CatalogWork] = []
    @Published private(set) var isLoading = false
    @Published private(set) var didLoadOnce = false
    @Published private(set) var heroWork: CatalogWork?
    /// 已翻译文本（原文 → 译文）。标题译文回写到 `rows` / `heroWork`，卡片显示「译」。
    @Published private(set) var translations: [String: String] = [:]
    private var queuedTexts: Set<String> = []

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
        func rewrite(_ works: [CatalogWork]) -> [CatalogWork] {
            works.map { work in
                var copy = work
                if let text = batch[work.title] {
                    copy.title = text
                    copy.titleIsTranslated = true
                }
                if !work.intro.isEmpty, let text = batch[work.intro] {
                    copy.intro = text
                    copy.introIsTranslated = true
                }
                return copy
            }
        }
        rows = rows.mapValues(rewrite)
        recommendWorks = rewrite(recommendWorks)
        if let hero = heroWork {
            heroWork = rewrite([hero]).first
        }
    }

    func markQueued(_ texts: [String]) {
        for text in texts { queuedTexts.insert(text) }
    }

    private let service = CatalogService.shared
    private var generation = 0

    // MARK: - 精选

    func loadFeatured(settings: AppSettings, forceRefresh: Bool = false) async {
        generation += 1
        let token = generation
        isLoading = true
        let lists = enabledHomeRows(settings)
        featuredRows = lists
        rows = [:]
        recommendWorks = []
        heroWork = nil
        let profile = settings.tasteProfile
        let service = self.service

        // ★逐行返回：每扫到一页就写进 `rows`，主推卡也跟着优先级落位。
        await withTaskGroup(of: (CatalogPlaylist, [CatalogWork]).self) { group in
            for list in lists {
                group.addTask {
                    let page = await service.playlist(list, offset: 0, limit: 20,
                                                      forceRefresh: forceRefresh)
                    return (list, page.works)
                }
            }
            for await (list, works) in group {
                guard token == generation else { return }
                rows[list.id] = Array(applyTaste(works, profile: profile).prefix(20))
                refreshDerived(profile: profile)
            }
        }
        guard token == generation else { return }
        isLoading = false
        didLoadOnce = true
    }

    /// 主推卡 + 为你推荐：都从当前已到的行里算。
    ///
    /// 「为你推荐」按**行列轮流取**（每行第 1 张、第 2 张……），再按口味重排：
    ///   - 多个角度混排，不会让某一行的片子霸屏；
    ///   - 同 id 去重（豆瓣 Top 250 与题材行常有同一部片）；
    ///   - 不依赖 `Dictionary` 的遍历顺序，结果每次一致。
    private func refreshDerived(profile: TasteProfile) {
        if heroWork == nil { heroWork = heroPriorityWork() }
        var seen = Set<String>()
        var mix: [CatalogWork] = []
        var round = 0
        while mix.count < 60 {
            var added = false
            for list in featuredRows {
                guard let works = rows[list.id], round < works.count else { continue }
                let work = works[round]
                if seen.insert(work.id).inserted {
                    mix.append(work)
                    added = true
                }
                if mix.count >= 60 { break }
            }
            guard added else { break }
            round += 1
        }
        recommendWorks = Array(applyTaste(mix, profile: profile).prefix(20))
    }

    /// 主推卡：按 `HomeCatalog.heroPriority` 取第一个有内容的行。
    private func heroPriorityWork() -> CatalogWork? {
        for id in HomeCatalog.heroPriority {
            if let work = rows[id]?.first { return work }
        }
        // 优先级行都没到（或都被口味筛空）时，退到任意一行。
        return HomeCatalog.rows.compactMap { rows[$0.id]?.first }.first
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
    func refreshFeatured(settings: AppSettings) async {
        await loadFeatured(settings: settings, forceRefresh: true)
    }

    // MARK: - 口味排序

    /// 偏好只影响排序与选片；“不想看”是硬过滤。
    func applyTaste(_ works: [CatalogWork], profile: TasteProfile) -> [CatalogWork] {
        let blocked = Set(profile.blockedGenres)
        let filtered = works.filter { work in
            !work.genres.contains(where: { blocked.contains($0) })
        }
        guard !profile.isEmpty else { return filtered }
        let preferredGenres = Set(profile.genres)
        let preferredKinds = Set(profile.media.compactMap { CatalogTaxonomy.kind(named: $0)?.kind })
        let preferredRegions = Set(profile.regions)
        return filtered.sorted { lhs, rhs in
            tasteScore(lhs, genres: preferredGenres, kinds: preferredKinds, regions: preferredRegions)
                > tasteScore(rhs, genres: preferredGenres, kinds: preferredKinds, regions: preferredRegions)
        }
    }

    private func tasteScore(_ work: CatalogWork, genres: Set<String>, kinds: Set<CatalogKind>,
                            regions: Set<String>) -> Double {
        var score = 0.0
        if !genres.isEmpty, work.genres.contains(where: { genres.contains($0) }) { score += 2 }
        if !kinds.isEmpty, kinds.contains(work.kind) { score += 1.5 }
        if !regions.isEmpty, work.regions.contains(where: { regions.contains($0) }) { score += 0.8 }
        if let rating = work.rating { score += rating / 10 }
        return score
    }
}
