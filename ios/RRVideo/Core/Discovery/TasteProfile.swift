import Foundation

/// 海报墙口味：来自媒体站的分类，而不是当前片源的 class 表。
///
/// 偏好只参与**排序与选片**；“不想看”是硬过滤（避免页面被过滤空）。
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

    var isEmpty: Bool {
        media.isEmpty && genres.isEmpty && eras.isEmpty && regions.isEmpty
    }

    var summary: String {
        if isEmpty { return "未设置" }
        var parts: [String] = []
        if !media.isEmpty {
            parts.append(media.compactMap { CatalogTaxonomy.kind(named: $0)?.name }.joined(separator: "、"))
        }
        parts.append(genres.prefix(3).joined(separator: "、"))
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
