import Foundation

/// 海报墙口味：来自媒体站的分类，而不是当前片源的 class 表。
///
/// 偏好只参与**排序与选片**；“不想看”是硬过滤（避免页面被过滤空）。
///
/// 2026-12-12 细化：新增评分门槛、评价人数门槛与「新鲜度」倾向，
/// 让「为你推荐」能真正体现用户主动配置的偏好。
struct TasteProfile: Codable, Hashable, Sendable {
    /// 内容形态 key（`CatalogTaxonomy.kinds` 的 key：movie / tv / anime / variety / documentary）。
    var media: [String] = []
    /// 题材名（`CatalogTaxonomy.genres` 的 name）。
    var genres: [String] = []
    /// 年代名（`CatalogTaxonomy.eras` 的 name）。
    var eras: [String] = []
    /// 地区名（`CatalogTaxonomy.regions` 的 name）。
    var regions: [String] = []
    /// 不想看（硬过滤）：题材名。
    var blockedGenres: [String] = []
    /// 评分门槛：0 = 不限；7 / 8 / 8.5。低于门槛的条目**降权**而不是丢弃（候选不足时仍可补位）。
    var minRating: Double = 0
    /// 评价人数门槛：0 = 不限；10000 / 100000。用来挡「没人看过的新片」。
    var minVotes: Int = 0
    /// 新鲜度倾向：`balanced` 均衡 / `fresh` 新片优先 / `hot` 热度优先 / `award` 口碑优先。
    var freshness: String = "balanced"

    var isEmpty: Bool {
        media.isEmpty && genres.isEmpty && eras.isEmpty && regions.isEmpty
            && minRating == 0 && minVotes == 0 && freshness == "balanced"
    }

    var summary: String {
        if isEmpty && blockedGenres.isEmpty { return "未设置" }
        var parts: [String] = []
        if !media.isEmpty {
            parts.append(media.compactMap { CatalogTaxonomy.kind(named: $0)?.name }.joined(separator: "、"))
        }
        if !genres.isEmpty {
            let head = genres.prefix(3).joined(separator: "、")
            parts.append(genres.count > 3 ? "\(head) 等 \(genres.count) 类" : head)
        }
        if minRating > 0 { parts.append("≥\(String(format: "%.1f", minRating)) 分") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - 兼容旧快照

    private enum CodingKeys: String, CodingKey {
        case media, genres, eras, regions, blockedGenres
        case minRating, minVotes, freshness
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        media = (try? c.decodeIfPresent([String].self, forKey: .media)) ?? []
        genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
        eras = (try? c.decodeIfPresent([String].self, forKey: .eras)) ?? []
        regions = (try? c.decodeIfPresent([String].self, forKey: .regions)) ?? []
        blockedGenres = (try? c.decodeIfPresent([String].self, forKey: .blockedGenres)) ?? []
        minRating = (try? c.decodeIfPresent(Double.self, forKey: .minRating)) ?? 0
        minVotes = (try? c.decodeIfPresent(Int.self, forKey: .minVotes)) ?? 0
        freshness = (try? c.decodeIfPresent(String.self, forKey: .freshness)) ?? "balanced"
    }
}
