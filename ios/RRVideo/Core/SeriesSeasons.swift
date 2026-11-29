import Foundation

/// 把一组同名条目按季号整理成详情页可切换的 `SeasonRef`。
///
/// 搜索页与详情页共用：
///   · 搜索页 group 里的 `movies` 已经按基名聚合，直接按季拆开；
///   · 详情页跨源识别到同系列条目后，也用同一套规则选代表、去重、排序。
enum SeriesSeasons {
    static func refs(from movies: [Movie],
                     seriesKey: String? = nil,
                     preferredSiteKey: String? = nil) -> [SeasonRef] {
        var bySeason: [Int: [Movie]] = [:]
        for movie in movies where !movie.name.isEmpty {
            if let seriesKey, TitleKey.seriesKey(movie.name) != seriesKey { continue }
            bySeason[max(1, TitleKey.seasonOf(movie.name)), default: []].append(movie)
        }

        return bySeason.keys.sorted().compactMap { season in
            guard let list = bySeason[season], !list.isEmpty else { return nil }
            var seen = Set<String>()
            let unique = list.filter { seen.insert($0.id).inserted }
            let pick = unique.first { $0.siteKey == preferredSiteKey }
                ?? unique.max { lhs, rhs in
                    let l = (lhs.pic.isEmpty ? 0 : 1) + (TitleMeta.year(lhs) > 0 ? 1 : 0)
                    let r = (rhs.pic.isEmpty ? 0 : 1) + (TitleMeta.year(rhs) > 0 ? 1 : 0)
                    return l < r
                }
                ?? unique[0]
            return SeasonRef(season: season, movie: pick, label: "第\(season)季")
        }
    }
}
