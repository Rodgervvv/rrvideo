import Foundation

/// 中文桥接的**纯逻辑**部分（2026-12-13）。
///
/// 单独成文件的理由：这些规则（查询词拆分、严格匹配闸门、图床地址归一）
/// 是「跨语言去重 + 中文展示」的正确性核心，必须能被离线探针直接断言；
/// 它们不碰网络、不依赖 provider 实例，放在 `DoubanProvider` 里会让探针
/// 被迫把整份 provider / 网络层 / 闸门一起拖进来。
enum DoubanBridge {

    /// 查询词：全名 → 冒号/破折号前的主标题（`Frieren: Beyond Journey's End` → `Frieren`）。
    static func queries(_ raw: String) -> [String] {
        var output: [String] = []
        func push(_ text: String) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !output.contains(value) else { return }
            output.append(value)
        }
        push(raw)
        for separator in [":", "：", " — ", " - "] {
            if let range = raw.range(of: separator) {
                let head = String(raw[..<range.lowerBound])
                if head.count >= 3 { push(head) }
                break
            }
        }
        return output
    }

    /// 严格闸门：从候选里挑出**唯一**可信的那一条。
    ///   - 形态兼容（电影 ↔ 纪录片/动画电影；剧集 ↔ 综艺/动画剧集；电影与剧集不互桥）；
    ///   - 年份两边都有时相差 ≤1；查询有年份而候选没有时直接拒绝；
    ///   - 标题：候选的任一名字（中文名 / 原名 / 别名）与查询词归一后相等，且季号一致；
    ///   - 只有**恰好一条**候选通过全部闸门才返回 —— 同名多版本时宁可不桥接。
    ///
    /// `allowUniquePrefixHit`：`subject_suggest` 是前缀检索，未命中「名字相等」
    /// 但通过全部闸门的候选只剩一条时也接受（如 `Frieren` → 《葬送的芙莉莲》）。
    static func pick(_ candidates: [CatalogRecord], kind: CatalogKind,
                     year: Int?, season: Int, queries: [String],
                     allowUniquePrefixHit: Bool = false,
                     allowFirstRelevantHit: Bool = false) -> CatalogRecord? {
        let queryTitles = queries.map(CatalogIdentity.title).filter { $0.isValid }
        var qualified: [CatalogRecord] = []
        var named: [CatalogRecord] = []
        for candidate in candidates {
            guard CatalogIdentity.compatibleKinds(candidate.kind, kind) else { continue }
            let yearOK: Bool
            if let year, let candidateYear = candidate.year {
                yearOK = abs(year - candidateYear) <= 1
            } else {
                yearOK = year == nil
            }
            guard yearOK else { continue }

            // 季号从**所有名字**里取（标题或原名带季标记都算）。
            // 用原始 `season` 而不是 bucket：bucket 把「无季标记」与「第 1 季」视为相同 ——
            // 去重时对，用作桥接闸门会把「不带季号的查询」接到第 1 季。
            let candidateSeason = ([candidate.title, candidate.originalTitle] + candidate.aliases)
                .compactMap { name -> Int? in
                    let value = CatalogIdentity.title(name).season
                    return value > 0 ? value : CatalogIdentity.seasonNumber(in: name)
                }
                .max() ?? 0
            // 候选带季标记时，查询必须问同一季；查询没写季号就只接受第 1 季。
            if candidateSeason > 0 {
                let wanted = season > 0 ? season : 1
                guard candidateSeason == wanted else { continue }
            }

            qualified.append(candidate)
            var namesMatched = false
            for name in [candidate.title, candidate.originalTitle] + candidate.aliases {
                let other = CatalogIdentity.title(name)
                guard other.isValid else { continue }
                if queryTitles.contains(where: { $0.base == other.base }) {
                    namesMatched = true
                    break
                }
                // 剧集的季标题常带篇章名（「葬送的芙莉莲 第三季 黄金乡篇」），
                // 只要季号完全相同、且短名是长名的前缀，也算同一个标题。
                if queryTitles.contains(where: {
                    seriesMatch($0, other, querySeason: season, candidateSeason: candidateSeason)
                }) {
                    namesMatched = true
                    break
                }
            }
            if namesMatched { named.append(candidate) }
        }
        if named.count == 1 { return named[0] }
        // 唯一候选可以接，但必须同时满足三点，避免把「只是别的作品被年份/形态筛掉」当成命中：
        //   ① 有年份锚点（查询与候选年份相差 ≤1）；
        //   ② 候选标题含中文（查询本身是外文，这一条就是我们要的「中文名」）；
        //   ③ 通过全部闸门的候选只剩一条。
        if allowUniquePrefixHit, qualified.count == 1, year != nil,
           containsCJK(qualified[0].title) { return qualified[0] }
        // 「搜索首条」：跨语言检索里，豆瓣把最相关的结果排在第一位
        // （Oppenheimer → 《奥本海默》2023、The Bear → 《熊家餐馆 第一季》2022），
        // 而候选列表里只有中文名，和英文查询词天然对不上。放行条件仍然是全套闸门：
        // 形态兼容 + 年份 ±1 + 季号一致 + 标题含中文；只看第一条，不看后面的。
        if allowFirstRelevantHit, let first = qualified.first, year != nil,
           containsCJK(first.title) { return first }
        return nil
    }

    /// 剧集季标题的前缀匹配：季号完全相同 + 短名是长名的前缀 + 短名 ≥4 字且含中文。
    /// 例：「葬送的芙莉莲」（第 3 季）与「葬送的芙莉莲 第三季 黄金乡篇」。
    private static func seriesMatch(_ query: CatalogIdentity.Title,
                                    _ candidate: CatalogIdentity.Title,
                                    querySeason: Int, candidateSeason: Int) -> Bool {
        let wanted = querySeason > 0 ? querySeason : 1
        guard wanted >= 2, candidateSeason == wanted,
              query.isValid, candidate.isValid, query.base.count >= 4, candidate.base.count >= 4,
              containsCJK(query.base) || containsCJK(candidate.base) else { return false }
        let short = query.base.count <= candidate.base.count ? query.base : candidate.base
        let long = query.base.count <= candidate.base.count ? candidate.base : query.base
        return long.hasPrefix(short) && long.count - short.count <= 6
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value)
            || (0x3040...0x30FF).contains($0.value) }
    }

    /// 签名图床 URL 会过期（`qnmob3-sign` 带 `sa_ct` 时间戳），缓存/落盘前换成稳定图床：
    /// `view/photo/large/public/pXXXX.jpg?...` → `img3.doubanio.com/view/photo/l_ratio_poster/public/pXXXX.jpg`。
    /// `s_ratio` / `m_ratio` 同样升到 `l_ratio`（实测三档都可用）。
    static func stableCover(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.contains("doubanio.com"), text.contains("/view/photo/") else {
            return text
        }
        var base = text.components(separatedBy: "?").first ?? text
        guard let photoRange = base.range(of: #"/public/[^/]+$"#, options: .regularExpression) else {
            return text
        }
        let photo = String(base[photoRange])
        for size in ["s_ratio_poster", "m_ratio_poster", "large", "raw", "photo"] {
            if let range = base.range(of: "/\(size)/") {
                base = String(base[..<range.lowerBound])
                break
            }
        }
        // 主机统一成 img3（实测 img1/img2/img3 均可，签名主机的编号不可预测）。
        if let schemeRange = base.range(of: "://") {
            let schemeEnd = base.index(schemeRange.lowerBound, offsetBy: 3)
            if let hostEnd = base[schemeEnd...].firstIndex(of: "/") {
                base = String(base[..<schemeEnd]) + "img3.doubanio.com" + String(base[hostEnd...])
            }
        }
        return base.hasSuffix("/view/photo")
            ? base + "/l_ratio_poster" + photo
            : base + "/view/photo/l_ratio_poster" + photo
    }
}
