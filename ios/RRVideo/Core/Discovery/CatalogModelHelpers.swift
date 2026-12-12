import Foundation

/// 目录层的各种「便捷转换」，集中在这里避免各文件重复实现。
enum CatalogHelpers {

    /// `CatalogWork` → 可播 `Movie`（用于复用现有详情页）。
    static func movieStub(from work: CatalogWork, siteKey: String) -> Movie {
        var movie = Movie()
        movie.name = work.title
        movie.pic = work.poster
        movie.year = work.year.map(String.init) ?? ""
        movie.typeName = work.kind.displayName
        movie.content = work.intro
        movie.siteKey = siteKey
        return movie
    }
}
