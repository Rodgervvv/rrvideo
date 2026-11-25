import Foundation

/// 一季（或"无季标记"的那一档）以及它下面各源的条目。
struct SeriesSeason: Identifiable, Hashable, Sendable {
    var season: Int
    var movies: [Movie]

    var id: Int { season }
    /// 单季不显示季标签（避免「第1季」这种噪声）
    func label(total: Int) -> String {
        total > 1 ? "第\(season)季" : ""
    }
}

/// 系列卡数据：一张卡 = 一部剧（可能含多季、多源）。
///
/// 对齐鸿蒙 `model/Models.ets` 的 `SeriesItem`，但**不带豆瓣分**——
/// iOS 的评分是异步链路（`MetaService`），聚合发生时还拿不到，
/// 硬塞一个空分会让副标题区域时有时无。副标题统一用代表条的 `metaLine`，稳定可预期。
struct SeriesGroup: Identifiable, Hashable, Sendable {
    var key: String
    var name: String
    var seasons: [SeriesSeason]
    var pic: String
    var remarks: String
    var sourceCount: Int
    /// 点卡片时优先打开的条目（优先当前片源）
    var pick: Movie

    var id: String { key }

    var seasonCount: Int { seasons.count }
    var seasonLabels: [String] {
        seasons.map { $0.label(total: seasons.count) }
    }
}

/// 跨源「系列聚合」（移植自鸿蒙 `common/AggEngine.ets` 的 `merge(mergeSeasons: true)`）。
///
/// 两种语义要分清楚：
///   · 这里做的是**系列级合并**（同一部剧的各季并成一张卡）——只用于聚合首页；
///   · 单源模式**不做**，因为单源的每一季本来就是独立条目，合并后会少掉入口。
///
/// 保守原则（与鸿蒙一致）：
///   1. `TitleKey.seriesKey` 返回空的片名**不参与合并**，各自单卡（宁可多一张卡，绝不错并）；
///   2. 同源同 vodId 同季去重；
///   3. 展示名用 `displayBase`（去季标记/年份，保留原大小写），否则单季卡会显示成「某某第三季」。
enum SeriesMerge {

    static func merge(_ movies: [Movie], currentSiteKey: String?) -> [SeriesGroup] {
        var map: [String: SeriesGroup] = [:]
        var order: [String] = []

        for movie in movies {
            guard !movie.name.isEmpty else { continue }
            let seriesKey = TitleKey.seriesKey(movie.name)
            // 不可聚合（基名过短）→ 独立成卡，不能丢内容
            let cardKey = seriesKey.isEmpty ? "single:\(movie.id)" : seriesKey
            let seasonNo = max(1, TitleKey.seasonOf(movie.name))

            if map[cardKey] == nil {
                map[cardKey] = SeriesGroup(key: cardKey,
                                           name: seriesKey.isEmpty ? movie.name : TitleKey.displayBase(movie.name),
                                           seasons: [],
                                           pic: "",
                                           remarks: "",
                                           sourceCount: 0,
                                           pick: movie)
                order.append(cardKey)
            }
            guard var group = map[cardKey] else { continue }

            // 找到/新建该季
            var seasonIndex = group.seasons.firstIndex { $0.season == seasonNo }
            if seasonIndex == nil {
                group.seasons.append(SeriesSeason(season: seasonNo, movies: []))
                seasonIndex = group.seasons.count - 1
            }
            guard let index = seasonIndex else { continue }

            // 同源同 vodId 去重
            let duplicated = group.seasons[index].movies.contains {
                $0.siteKey == movie.siteKey && $0.vodId == movie.vodId
            }
            if !duplicated {
                group.seasons[index].movies.append(movie)
            }

            if group.pic.isEmpty, !movie.pic.isEmpty { group.pic = movie.pic }
            if betterRemark(movie.remarks, group.remarks) { group.remarks = movie.remarks }

            // 代表条：优先当前片源；同一片源内也取"更完整"的一条
            if let current = currentSiteKey, movie.siteKey == current,
               group.pick.siteKey != current || richer(movie, group.pick) {
                group.pick = movie
            } else if group.pick.siteKey != currentSiteKey, richer(movie, group.pick) {
                group.pick = movie
            }

            map[cardKey] = group
        }

        var out: [SeriesGroup] = []
        out.reserveCapacity(order.count)
        for key in order {
            guard var group = map[key] else { continue }
            group.seasons.sort { $0.season < $1.season }
            group.seasons.removeAll { $0.movies.isEmpty }
            guard !group.seasons.isEmpty else { continue }
            var seen = Set<String>()
            for season in group.seasons {
                for movie in season.movies { seen.insert(movie.siteKey) }
            }
            group.sourceCount = seen.count
            // 合并完成后代表条仍按"当前源优先"再校一次（构造期只做了粗选）
            if let current = currentSiteKey,
               let hit = group.seasons.flatMap(\.movies).first(where: { $0.siteKey == current }) {
                group.pick = hit
            }
            if group.name.count < 2 { group.name = group.pick.name }
            out.append(group)
        }
        return out
    }

    /// 备注择优：优先带「更新」（信息量最大），其次更长。
    /// 与鸿蒙 `AggEngine.betterRemark` 等价。
    static func betterRemark(_ candidate: String, _ existing: String) -> Bool {
        if candidate.isEmpty { return false }
        if existing.isEmpty { return true }
        let candidateUpdate = candidate.contains("更新")
        let existingUpdate = existing.contains("更新")
        if candidateUpdate != existingUpdate { return candidateUpdate }
        return candidate.count > existing.count
    }

    private static func richer(_ lhs: Movie, _ rhs: Movie) -> Bool {
        let l = (lhs.pic.isEmpty ? 0 : 2) + (lhs.remarks.isEmpty ? 0 : 1) + (TitleMeta.year(lhs) > 0 ? 1 : 0)
        let r = (rhs.pic.isEmpty ? 0 : 2) + (rhs.remarks.isEmpty ? 0 : 1) + (TitleMeta.year(rhs) > 0 ? 1 : 0)
        return l > r
    }
}
