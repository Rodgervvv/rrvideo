import Foundation

/// 单条包装与多源字段择优。由 CatalogIdentity 和桥接层判断是否同一作品。
enum CatalogMerger {

    /// 单条记录的直接包装（provider 内部用；不做合并）。
    static func single(_ record: CatalogRecord) -> CatalogWork {
        CatalogWork(
            id: record.id,
            title: record.title,
            originalTitle: record.originalTitle,
            aliases: record.aliases,
            year: record.year,
            poster: record.poster,
            posterAlternates: [],
            rating: record.rating,
            ratingSource: record.source.displayName,
            ratingCount: record.ratingCount,
            kind: record.kind,
            genres: record.genres,
            regions: record.regions,
            intro: record.intro,
            titleIsTranslated: !TextCJK.contains(record.title),
            introIsTranslated: !TextCJK.contains(record.intro),
            episodes: record.episodes,
            sources: [record],
            rank: nil)
    }

    // MARK: - 字段择优

    static func build(_ records: [CatalogRecord]) -> CatalogWork {
        let primary = records[0]
        let title = bestTitle(records) ?? primary.title
        let poster = bestPoster(records)
        let alternates = alternates(records, primary: poster)
        let rating = bestRating(records)
        let intro = bestIntro(records)
        let year = records.compactMap(\.year).min()
        let genres = mergedGenres(records)
        let regions = mergedRegions(records)
        let episodes = records.compactMap(\.episodes).max()
        let original = records.first { !$0.originalTitle.isEmpty }?.originalTitle ?? ""
        let aliases = mergedAliases(records)

        let work = CatalogWork(
            id: "work:\(primary.id)",
            title: title,
            originalTitle: original,
            aliases: aliases,
            year: year,
            poster: poster,
            posterAlternates: alternates,
            rating: rating?.value,
            ratingSource: rating?.source ?? "",
            ratingCount: rating?.count,
            kind: primary.kind,
            genres: genres,
            regions: regions,
            intro: intro,
            titleIsTranslated: !TextCJK.contains(title),
            introIsTranslated: !TextCJK.contains(intro),
            episodes: episodes,
            sources: records,
            rank: nil)
        return work
    }

    private static func bestTitle(_ records: [CatalogRecord]) -> String? {
        // 中文优先：优先豆瓣，其次 TMDB zh-CN；再退英文/罗马音。
        let chinese = records.filter { TextCJK.contains($0.title) && $0.source == .douban }
            + records.filter { TextCJK.contains($0.title) && $0.source == .tmdb }
            + records.filter { TextCJK.contains($0.title) }
        if let first = chinese.first { return first.title }
        return records.first?.title
    }

    private static func bestPoster(_ records: [CatalogRecord]) -> String {
        let preferred: [CatalogSource] = [.douban, .tmdb, .imdb, .anilist]
        for source in preferred {
            if let hit = records.first(where: { $0.source == source && !$0.poster.isEmpty }),
               hit.poster.contains("image.tmdb.org") == false || source == .tmdb {
                if !hit.poster.isEmpty { return hit.poster }
            }
        }
        return records.first(where: { !$0.poster.isEmpty })?.poster ?? ""
    }

    private static func alternates(_ records: [CatalogRecord], primary: String) -> [String] {
        var out: [String] = []
        for record in records where !record.poster.isEmpty && record.poster != primary {
            if !out.contains(record.poster) { out.append(record.poster) }
        }
        return Array(out.prefix(3))
    }

    private static func bestRating(_ records: [CatalogRecord]) -> (value: Double, source: String, count: Int?)? {
        // 评价人数更多的更可靠；IMDb 的票数与豆瓣的计数不是同一量纲，
        // 所以按来源优先级 + 票数排序：豆瓣 > TMDB > IMDb > AniList。
        let weighted = records.compactMap { record -> (Double, String, Int, Int)? in
            guard let value = record.rating, value > 0 else { return nil }
            let sourceWeight: Int
            switch record.source {
            case .douban: sourceWeight = 4
            case .tmdb: sourceWeight = 3
            case .imdb: sourceWeight = 2
            case .anilist: sourceWeight = 1
            }
            return (value, record.source.displayName, record.ratingCount ?? 0, sourceWeight)
        }
        guard let best = weighted.max(by: { lhs, rhs in
            if lhs.3 != rhs.3 { return lhs.3 < rhs.3 }
            return lhs.2 < rhs.2
        }) else { return nil }
        return (best.0, best.1, best.2)
    }

    private static func bestIntro(_ records: [CatalogRecord]) -> String {
        let candidates = records.map { ($0.source, $0.intro.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
        // 中文优先，其次更长。
        let chinese = candidates.filter { TextCJK.contains($0.1) }
        if let best = chinese.max(by: { $0.1.count < $1.1.count }) { return best.1 }
        return candidates.max(by: { $0.1.count < $1.1.count })?.1 ?? ""
    }

    private static func mergedGenres(_ records: [CatalogRecord]) -> [String] {
        var out: [String] = []
        for record in records {
            for genre in record.genres.map(CatalogTaxonomy.normalizeGenre) where !genre.isEmpty {
                if !out.contains(genre) { out.append(genre) }
            }
        }
        return Array(out.prefix(4))
    }

    private static func mergedRegions(_ records: [CatalogRecord]) -> [String] {
        records.first(where: { !$0.regions.isEmpty && TextCJK.contains($0.regions[0]) })?.regions
            ?? records.first(where: { !$0.regions.isEmpty })?.regions
            ?? []
    }

    private static func mergedAliases(_ records: [CatalogRecord]) -> [String] {
        var out: [String] = []
        for record in records {
            for alias in ([record.title, record.originalTitle] + record.aliases) {
                let text = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty, !out.contains(text) { out.append(text) }
            }
        }
        return out
    }
}

extension CatalogSource {
    var displayName: String {
        switch self {
        case .douban: return "豆瓣"
        case .tmdb: return "TMDB"
        case .imdb: return "IMDb"
        case .anilist: return "AniList"
        }
    }
}
