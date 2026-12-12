import SwiftUI

/// 新版首页的数据模型。
@MainActor
final class PosterWallModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case featured, genre, era, playlist
        var id: String { rawValue }
        var title: String {
            switch self {
            case .featured: return "精选"
            case .genre: return "类型"
            case .era: return "年代"
            case .playlist: return "片单"
            }
        }
    }

    @Published var mode: Mode = .featured
    @Published var selectedKind: CatalogKind = .movie
    @Published var selectedGenre: String?
    @Published var selectedEra: String = "2020s"
    @Published var sort: String = "S"

    @Published private(set) var featuredRows: [CatalogPlaylist] = []
    @Published private(set) var rows: [String: [CatalogWork]] = [:]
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
        if let hero = heroWork {
            heroWork = rewrite([hero]).first
        }
    }

    func markQueued(_ texts: [String]) {
        for text in texts { queuedTexts.insert(text) }
    }

    /// 片单广场：全部固定片单。
    private(set) var playlists: [CatalogPlaylist] = HomeCatalog.charts

    private let service = CatalogService.shared
    private var generation = 0

    // MARK: - 精选

    func loadFeatured(settings: AppSettings, forceRefresh: Bool = false) async {
        guard !isLoading else { return }
        generation += 1
        let token = generation
        isLoading = rows.isEmpty
        let lists = enabledHomeRows(settings)
        featuredRows = lists
        let pages = await service.playlists(lists, limit: 20, forceRefresh: forceRefresh)
        guard token == generation else { return }

        var loaded: [String: [CatalogWork]] = [:]
        for list in lists {
            loaded[list.id] = Array(applyTaste(pages[list.id]?.works ?? [],
                                               profile: settings.tasteProfile).prefix(20))
        }
        rows = loaded
        // 编辑精选：本周口碑（豆瓣）→ TMDB 高分 → 豆瓣冷门，取第一个有内容的。
        heroWork = ["douban.weekly", "tmdb.topRatedMovie", "douban.cold"]
            .compactMap { loaded[$0]?.first }
            .first
        isLoading = false
        didLoadOnce = true
    }

    /// 按数据源开关过滤片单：IMDb / AniList 关掉时，对应的行直接不出现。
    private func enabledHomeRows(_ settings: AppSettings) -> [CatalogPlaylist] {
        HomeCatalog.homeRows.filter { list in
            switch list.source {
            case .imdb: return settings.imdbChartsEnabled
            case .anilist: return settings.aniListEnabled
            default: return true
            }
        }
    }

    /// 下拉刷新：绕过列表缓存重新取；片单的 `Rows` 与精选主推一起换。
    func refreshFeatured(settings: AppSettings) async {
        await loadFeatured(settings: settings, forceRefresh: true)
    }

    // MARK: - 类型 / 年代

    func loadGenre() async {
        let playlists = HomeCatalog.genrePlaylists(kind: selectedKind,
                                                   genre: selectedGenre,
                                                   sort: sort)
        await load(playlists)
    }

    func loadEra() async {
        let playlists = HomeCatalog.eraPlaylists(eraName: selectedEra)
        await load(playlists)
    }

    func loadPlaylists() async {
        let lists = playlists.filter { list in
            if list.source == .imdb { return true }
            if list.source == .anilist { return true }
            return true
        }
        await load(lists)
    }

    private func load(_ lists: [CatalogPlaylist]) async {
        generation += 1
        let token = generation
        isLoading = rows.isEmpty
        let pages = await service.playlists(lists, limit: 20)
        guard token == generation else { return }
        var loaded: [String: [CatalogWork]] = [:]
        for list in lists {
            loaded[list.id] = Array((pages[list.id]?.works ?? []).prefix(20))
        }
        rows = loaded
        isLoading = false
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
