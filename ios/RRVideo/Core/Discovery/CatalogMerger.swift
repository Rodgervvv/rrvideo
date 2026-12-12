import Foundation

/// 双主源合并：把同一作品的多条 `CatalogRecord` 合成一个 `CatalogWork`。
///
/// 原则（DESIGN.md §6.6）：**先合并作品，再选字段；宁可分开，不可错并。**
///   - 外部 ID（IMDb tt）最优先；标题 + 年份 + 类型其次。
///   - 中文标题 / 海报 / 评分 / 简介分别择优，不整条覆盖。
///   - 低置信不合并，保留两张卡。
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

    /// 合并一组记录（按来源顺序：豆瓣 → TMDB → IMDb → AniList）。
    static func merge(_ records: [CatalogRecord]) -> [CatalogWork] {
        var groups: [[CatalogRecord]] = []
        for record in records {
            var placed = false
            for index in groups.indices where matches(groups[index], record) {
                groups[index].append(record)
                placed = true
                break
            }
            if !placed { groups.append([record]) }
        }
        return groups.map { build($0) }
    }

    /// 同一部作品的两条记录是否足够相似。
    static func matches(_ group: [CatalogRecord], _ candidate: CatalogRecord) -> Bool {
        for existing in group {
            if let a = existing.imdbID, let b = candidate.imdbID,
               !a.isEmpty, !b.isEmpty, a == b {
                return true
            }
            if sameWork(existing, candidate) { return true }
        }
        return false
    }

    private static func sameWork(_ lhs: CatalogRecord, _ rhs: CatalogRecord) -> Bool {
        // 类型不同不合并（电影 vs 剧集同名很常见）。
        if !compatible(lhs.kind, rhs.kind) { return false }
        let lYears = yearCandidates(lhs)
        let rYears = yearCandidates(rhs)
        let lTitles = titleCandidates(lhs)
        let rTitles = titleCandidates(rhs)
        if lTitles.isEmpty || rTitles.isEmpty { return false }
        for l in lTitles {
            for r in rTitles {
                let ls = TitleMeta.normalized(l)
                let rs = TitleMeta.normalized(r)
                guard !ls.isEmpty, !rs.isEmpty else { continue }
                if ls == rs {
                    if yearsMatch(lYears, rYears) { return true }
                    continue
                }
                // 标题包含只允许「一个字幕长度差以内的短名」当别名，且必须同年。
                if ls.contains(rs) || rs.contains(ls) {
                    if abs(ls.count - rs.count) <= 3, yearsMatch(lYears, rYears) { return true }
                }
            }
        }
        return false
    }

    private static func compatible(_ lhs: CatalogKind, _ rhs: CatalogKind) -> Bool {
        if lhs == rhs { return true }
        // 动画在 TMDB 里是 tv/movie，和 anime 视为一类。
        let animeSet: Set<CatalogKind> = [.anime, .tv, .movie]
        if lhs == .anime || rhs == .anime {
            return animeSet.contains(lhs) && animeSet.contains(rhs)
        }
        return false
    }

    private static func titleCandidates(_ record: CatalogRecord) -> [String] {
        var out: [String] = []
        func push(_ value: String) {
            let text = TextCleaner.cleanTitle(value)
            if !text.isEmpty, !out.contains(text) { out.append(text) }
        }
        push(record.title)
        push(record.originalTitle)
        record.aliases.forEach(push)
        return out
    }

    private static func yearCandidates(_ record: CatalogRecord) -> [Int] {
        record.year.map { [$0] } ?? []
    }

    private static func yearsMatch(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        if lhs.isEmpty || rhs.isEmpty { return true } // 缺年份时按标题合并，风险由标题闸门控制
        for l in lhs {
            for r in rhs where abs(l - r) <= 1 { return true }
        }
        return false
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

/// 标题清洗：全角空格、零宽字符、首尾标点。
enum TextCleaner {
    static func cleanTitle(_ raw: String) -> String {
        var text = raw
        for junk in ["\u{200E}", "\u{200F}", "\u{200B}", "\u{FEFF}"] {
            text = text.replacingOccurrences(of: junk, with: "")
        }
        text = text.replacingOccurrences(of: "\u{3000}", with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, " /-·:：".contains(last) {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}
