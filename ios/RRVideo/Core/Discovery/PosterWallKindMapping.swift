import Foundation

/// `CatalogKind` ↔ `CatalogTaxonomy.KindOption.kindKey` 的桥。
/// ★单独成文件：`CatalogTaxonomy.swift` 要保持零依赖（探针直接编译它），
///   不能引用 `CatalogKind`（定义在 `CatalogModels.swift`）。
extension CatalogTaxonomy.KindOption {
    var kind: CatalogKind? {
        switch kindKey {
        case "movie": return .movie
        case "tv": return .tv
        case "anime": return .anime
        case "variety": return .variety
        case "documentary": return .documentary
        default: return nil
        }
    }
}

extension CatalogTaxonomy {
    /// 按 `CatalogKind` 查内容形态配置（kindKey 与 rawValue 同名）。
    static func option(for kind: CatalogKind) -> KindOption? {
        kinds.first { $0.kindKey == kind.rawValue }
    }
}
