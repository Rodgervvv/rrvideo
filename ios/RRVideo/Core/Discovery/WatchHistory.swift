import Foundation

/// 作品身份键：让「已看过」在**目录条目**与**片源条目**之间对得上。
///
/// 用户在片源里播放的是 `Movie`（有 `vodId`、`siteKey`、中文名、年份），
/// 首页推荐的是 `CatalogWork`（有豆瓣 subject id、IMDb id、中文名、年份）。
/// 两边编号体系不同，所以只能在**归一标题 + 年份 + 内容形态**上对齐；
/// 再叠加外部 ID（IMDb `tt` / 豆瓣 subject）作为高置信别名。
///
/// 纪律与 `CatalogIdentity` 一致：宁可漏标（换源后重播一次），也不错标
/// （把没看过的片子标成已看过，用户会以为 App 坏了）。
enum WatchKey {
    /// 一条记录可能对应的全部身份键（任一对上即视为同一部）。
    struct Identity: Hashable, Sendable {
        var titles: [String]
        var year: Int?
        var kindFamily: String

        /// 用于持久化的主键：标题取最短的一条（中文名通常最短），年份缺失用 `?`。
        var storageKey: String {
            let title = titles.min(by: { $0.count < $1.count }) ?? ""
            return "\(kindFamily)|\(title)|\(year.map(String.init) ?? "?")"
        }

        /// 归一标题是否全部可用（标题过短的记录不参与跨源对齐）。
        var isUsable: Bool { titles.contains { CatalogIdentity.title($0).isValid } }
    }

    /// 从目录条目推导身份。`CatalogIdentity.titleStrings` 里已含中文名 / 原名 / 别名。
    static func identity(for work: CatalogWork) -> Identity {
        var titles: [String] = []
        for raw in CatalogIdentity.titleStrings(work) {
            if let key = titleKey(raw), !titles.contains(key) { titles.append(key) }
        }
        return Identity(titles: titles, year: work.year,
                        kindFamily: CatalogIdentity.kindFamily(work.kind))
    }

    /// 从片源条目推导身份。`Movie.name` 常带「国语」「蓝光」「更新至第N集」这类噪声，
    /// 必须和目录条目的中文名归一到同一个键，否则「看完片源」永远标不到「目录卡片」。
    static func identity(for movie: Movie) -> Identity {
        var titles: [String] = []
        if let key = titleKey(movie.name), !titles.contains(key) { titles.append(key) }
        let year = Int(movie.year.trimmingCharacters(in: .whitespaces)) ?? TitleMeta.year(movie)
        let family = kindFamily(forTypeName: movie.typeName)
        return Identity(titles: titles, year: year > 0 ? year : nil, kindFamily: family)
    }

    /// 归一标题键：**标题两边必须用同一个函数**，这是「片源 ↔ 目录」能对上的前提。
    ///
    /// 用 `TitleKey.seriesKey` 而不是 `CatalogIdentity.title`：
    ///   - `seriesKey` 会剥掉「国语 / 粤语 / 蓝光 / 更新至第N集」这类片源站噪声，
    ///     还会剥掉结尾年份与标点（年份由 `Identity.year` 单独比对）；
    ///   - `CatalogIdentity.title` 只处理括号里的噪声，片名自带的「肖申克的救赎 国语」
    ///     会被原样保留，导致和豆瓣的「肖申克的救赎」对不上。
    ///
    /// 季号单独保存（`seriesKey` 会剥掉它）：只有第 2 季及以后才加后缀，
    /// 「第 1 季」与「无季标记」同档（豆瓣只给总剧名时会命中第 1 季）。
    static func titleKey(_ raw: String) -> String? {
        let season = CatalogIdentity.seasonNumber(in: raw) ?? 0
        var base = TitleKey.seriesKey(raw)
        if base.isEmpty { base = CatalogIdentity.title(raw).base }
        guard base.count >= 2 else { return nil }
        return season > 1 ? "\(base)\(season)" : base
    }

    /// 片源条目的类型名（「欧美剧」「日本动漫」「大陆综艺」…）→ 形态族。
    /// 认不出时归到 `movie`：宁可把一部剧当电影漏标，也不要把它标到另一类上。
    static func kindFamily(forTypeName raw: String) -> String {
        let text = raw.lowercased()
        if text.contains("综艺") || text.contains("真人秀") || text.contains("脱口秀") {
            return CatalogIdentity.kindFamily(.variety)
        }
        if text.contains("动漫") || text.contains("动画") || text.contains("番") {
            return CatalogIdentity.kindFamily(.anime)
        }
        if text.contains("纪录") { return CatalogIdentity.kindFamily(.documentary) }
        if text.contains("剧") { return CatalogIdentity.kindFamily(.tv) }
        return CatalogIdentity.kindFamily(.movie)
    }

    /// 两条身份是否指同一部：标题有交集 + 形态族相同 + 年份为空或相差 ≤1。
    static func matches(_ a: Identity, _ b: Identity) -> Bool {
        guard a.kindFamily == b.kindFamily else { return false }
        if let ya = a.year, let yb = b.year, abs(ya - yb) > 1 { return false }
        let setB = Set(b.titles)
        return a.titles.contains { setB.contains($0) }
    }
}

/// 「已看过」存储：按用户维度记住看过的作品，供推荐池过滤与卡片标记。
///
/// 两类来源：
///   1. **自动**：播放完成度 > 95%（`PlaybackHost.saveProgress` 判定）时由
///      `AppStore.noteCompletion` 写入；
///   2. **手动**：卡片 / 详情页的「标记已看过」。
///
/// 存储只放**身份**（标题 + 年份 + 形态族），不放 `CatalogWork` 本体：
///   - 目录缓存 30 分钟就过期，存整条很快就会指向已经不存在的 id；
///   - 身份在换源、换标题写法（中英文）后仍然稳定；
///   - 体积小：300 条身份 ≈ 20KB。
struct WatchHistoryStore: Codable, Equatable, Sendable {
    /// 单条已看过记录。
    struct Entry: Codable, Hashable, Sendable {
        var titles: [String]
        var year: Int?
        var kindFamily: String
        var watchedAt: Date
        /// 自动标记时记下当时的完成度（0…1），手动标记为 nil；诊断页/调试用。
        var progress: Double?
        /// 来源片源 key（手动标记或片源播放时才有），用于「哪一部片被我标过」的追溯。
        var siteKey: String?

        var identity: WatchKey.Identity {
            WatchKey.Identity(titles: titles, year: year, kindFamily: kindFamily)
        }
    }

    /// 最多保留多少条。一部片一条，300 条足够覆盖几年观看量；超出按时间裁剪。
    static let maxEntries = 300

    var entries: [Entry] = []

    init() {}

    // MARK: - 查询

    func contains(_ identity: WatchKey.Identity) -> Bool {
        guard identity.isUsable else { return false }
        return entries.contains { WatchKey.matches($0.identity, identity) }
    }

    func contains(_ work: CatalogWork) -> Bool {
        // ① 外部 ID 直查（最高置信，跨语言也成立）。
        if let imdb = work.sources.lazy.compactMap(\.imdbID).first(where: { !$0.isEmpty }) {
            if entries.contains(where: { $0.siteKey == "imdb:\(imdb)" }) { return true }
        }
        // ② 身份比对。
        return contains(WatchKey.identity(for: work))
    }

    func contains(_ movie: Movie) -> Bool {
        contains(WatchKey.identity(for: movie))
    }

    // MARK: - 写入

    /// 标记一条。返回是否**新增**（已存在时只刷新时间，不算新增）。
    @discardableResult
    mutating func mark(_ identity: WatchKey.Identity, progress: Double? = nil,
                       siteKey: String? = nil, at date: Date = Date()) -> Bool {
        guard identity.isUsable else { return false }
        if let index = entries.firstIndex(where: { WatchKey.matches($0.identity, identity) }) {
            entries[index].watchedAt = date
            if let progress { entries[index].progress = progress }
            if let siteKey, !siteKey.isEmpty { entries[index].siteKey = siteKey }
            return false
        }
        entries.insert(Entry(titles: identity.titles, year: identity.year,
                             kindFamily: identity.kindFamily, watchedAt: date,
                             progress: progress, siteKey: siteKey), at: 0)
        trim()
        return true
    }

    @discardableResult
    mutating func mark(_ work: CatalogWork, progress: Double? = nil) -> Bool {
        mark(WatchKey.identity(for: work), progress: progress)
    }

    @discardableResult
    mutating func mark(_ movie: Movie, progress: Double? = nil) -> Bool {
        mark(WatchKey.identity(for: movie), progress: progress,
             siteKey: movie.siteKey.isEmpty ? nil : movie.siteKey)
    }

    /// 取消标记（「取消已看过」/ 误标恢复）。
    @discardableResult
    mutating func unmark(_ identity: WatchKey.Identity) -> Bool {
        let count = entries.count
        entries.removeAll { WatchKey.matches($0.identity, identity) }
        return entries.count != count
    }

    @discardableResult
    mutating func unmark(_ work: CatalogWork) -> Bool {
        unmark(WatchKey.identity(for: work))
    }

    @discardableResult
    mutating func unmark(_ movie: Movie) -> Bool {
        unmark(WatchKey.identity(for: movie))
    }

    mutating func clear() {
        entries = []
    }

    private mutating func trim() {
        if entries.count <= Self.maxEntries { return }
        entries.sort { $0.watchedAt > $1.watchedAt }
        entries = Array(entries.prefix(Self.maxEntries))
    }
}
