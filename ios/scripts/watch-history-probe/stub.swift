import Foundation
// 探针只需要 Models.swift 里的 Movie；AppSettings 引用 Discovery 层，这里用最小替身。
struct Movie {
    var vodId = ""; var name = ""; var pic = ""; var remarks = ""; var year = ""
    var updateMs: Double = 0; var pubMs: Double = 0; var area = ""; var typeName = ""
    var typeId = ""; var actor = ""; var director = ""; var content = ""
    var playFrom = ""; var playUrl = ""; var siteKey = ""
    var identity: String { "\(siteKey)_\(vodId)" }
}
enum TitleMeta {
    static func year(_ movie: Movie) -> Int {
        if let value = Int(movie.year.trimmingCharacters(in: .whitespaces)) { return value }
        if let range = movie.name.range(of: #"(?:19|20)\d{2}"#, options: .regularExpression) {
            return Int(movie.name[range]) ?? 0
        }
        return 0
    }
}
enum CatalogMerger {
    static func single(_ record: CatalogRecord) -> CatalogWork {
        CatalogWork(id: record.id, title: record.title, originalTitle: record.originalTitle,
                    aliases: record.aliases, year: record.year, poster: record.poster,
                    posterAlternates: [], rating: record.rating, ratingSource: "",
                    ratingCount: record.ratingCount, kind: record.kind, genres: record.genres,
                    regions: record.regions, intro: record.intro, titleIsTranslated: false,
                    introIsTranslated: false, episodes: record.episodes, sources: [record], rank: nil)
    }
}
