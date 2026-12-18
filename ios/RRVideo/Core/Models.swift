import Foundation

enum SiteKind: Int, Codable, Sendable {
    case cmsJSON = 0
    case cmsXML = 1
    case jsSpider = 3
    case emby = 4
}

/// TVBox 站点里「我们以前丢掉、但会影响播放/搜索/换源」的字段。
/// ★整个结构体的属性**全部 Optional**：Swift 合成 `Decodable` 对非 Optional 属性走 `decode`，
///   即使写了属性默认值，键缺失也会抛 `keyNotFound` —— 而 `AppFileStore.load()` 是整份快照解码，
///   一个字段抛错就会把用户的收藏/历史/续播全部清空。
struct SiteExtras: Codable, Hashable, Sendable {
    /// TVBox `site.header`：Referer / Origin / 自定义请求头。
    var header: [String: String]? = nil
    /// 仅记录，不伪造搜索语义（本项目搜索一律走 searchable）。
    var quickSearch: Bool? = nil
    var filterable: Bool? = nil
    /// FongMi 语义：该站是否允许被「换源」逻辑选中。0 = 不允许。
    var changeable: Bool? = nil
    /// 仅用于默认源/聚合排序，**不从列表隐藏**（用户要能看到配置里写了什么）。
    var hide: Bool? = nil
    /// 生态原始 type（2 / 4 / 未知值），用于能力判定与文案。
    var rawType: Int? = nil
    var jar: String? = nil
    /// 协议分类：cmsJSON / cmsXML / cmsJSONLegacy / drpy2 / jsClass / emby / jarDex / cspJava / python。
    /// ★能力判定一律按它而不是 rawType：`SiteKind` 把 type 4 映射 `.emby`，
    ///   但 TVBox 配置里的 type4 多数只是普通 CMS 接口，直接当 Emby 会污染搜索与换源。
    var protocolClass: String? = nil
    /// 多仓来源。repoID = sha256(url).prefix(12)。
    var repoID: String? = nil
    var repoName: String? = nil
    /// 用户手动屏蔽（随快照与备份走）。
    var bannedByUser: Bool? = nil
    /// 站点级播放器标记（playUrl / playurl / playerType / click / homePage 等），
    /// 出现这些字段的站会以「外站播放器」方式失败，导入时应标 degraded 而不是静默算可用。
    var playUrl: String? = nil
    var playerType: Int? = nil
    var click: String? = nil
    var homePage: String? = nil
}

struct Site: Identifiable, Codable, Hashable, Sendable {
    var key: String = ""
    var name: String = ""
    var type: Int = 0
    var api: String = ""
    var searchable: Bool = true
    var driver: String = ""
    var ext: String = ""
    var base: String = ""
    var runnable: Bool = true
    var unsupported: String = ""
    var token: String = ""
    var userId: String = ""
    var deviceId: String = ""
    var account: String = ""
    var pass: String = ""
    var timeoutMs: Int = 0
    var ua: String = ""

    /// ★只在尾部追加且必须 Optional —— 见 `SiteExtras` 注释。
    var extras: SiteExtras? = nil

    var id: String { key }
    var kind: SiteKind { SiteKind(rawValue: type) ?? .cmsJSON }
    var isEmby: Bool { kind == .emby }

    /// 唯一超时访问器。TVBox 配置里的 `timeout` 是**秒**，本项目内部一律毫秒。
    /// - 0 → 按协议给缺省（CMS 20s / JS 25s / Emby 30s）
    /// - 1..999 → 视为旧快照把「秒」原样存进了 timeoutMs
    /// - ≥1000 → 毫秒
    /// 最终夹到 5–60 秒：低于 5s 的源几乎必然超时，高于 60s 会拖死整轮搜索。
    var effectiveTimeoutSec: Int {
        let raw = timeoutMs
        let seconds: Int
        if raw <= 0 {
            switch kind {
            case .jsSpider: seconds = 25
            case .emby: seconds = 30
            default: seconds = 20
            }
        } else if raw < 1000 {
            seconds = raw
        } else {
            seconds = raw / 1000
        }
        return max(5, min(60, seconds))
    }

    var effectiveTimeoutMs: Int { effectiveTimeoutSec * 1000 }

    var isPlayableSource: Bool {
        runnable && (kind == .cmsJSON || kind == .cmsXML || kind == .jsSpider || kind == .emby)
    }
    var sourceLabel: String {
        switch kind {
        case .cmsJSON: return "CMS · JSON"
        case .cmsXML: return "CMS · XML"
        case .jsSpider: return "JS 源"
        case .emby: return "Emby"
        }
    }

    /// Source names in third-party packs often carry decorative prefixes. Keep the persisted
    /// identity untouched, but strip presentation-only noise from compact UI controls.
    var displayName: String {
        var value = name
            .replacingOccurrences(of: "❤️", with: "")
            .replacingOccurrences(of: "❤", with: "")
            .replacingOccurrences(of: "\u{FE0F}", with: "")
        for prefix in ["影视 | ", "️"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? name : value
    }

    static func cms(key: String, name: String, api: String, type: Int = 0, searchable: Bool = true) -> Site {
        Site(key: key, name: name, type: type, api: api, searchable: searchable)
    }

    static func emby(key: String, name: String, host: String, token: String, userId: String,
                     deviceId: String, account: String, pass: String) -> Site {
        Site(key: key, name: name, type: SiteKind.emby.rawValue, api: host, searchable: true,
             token: token, userId: userId, deviceId: deviceId, account: account, pass: pass)
    }
}

struct TypeClass: Codable, Hashable, Identifiable, Sendable {
    var typeId: String = ""
    var typeName: String = ""
    var typePid: String = "0"

    var id: String { typeId }
}

struct FilterValue: Codable, Hashable, Identifiable, Sendable {
    var v: String
    var n: String

    var id: String { v }
}

struct FilterGroup: Codable, Hashable, Identifiable, Sendable {
    var key: String
    var name: String
    var values: [FilterValue]

    var id: String { key }
}

struct Movie: Codable, Hashable, Identifiable, Sendable {
    var vodId: String = ""
    var name: String = ""
    var pic: String = ""
    var remarks: String = ""
    var year: String = ""
    var updateMs: Double = 0
    var pubMs: Double = 0
    /// 来源配置。★必须 Optional：老记录没有这个键，加上后仍要能解码。
    /// 仅新记录写入；老记录读取时回退到「按 siteKey 全局查找」的旧路径。
    var originConfigID: UUID? = nil
    var area: String = ""
    var typeName: String = ""
    var typeId: String = ""
    var actor: String = ""
    var director: String = ""
    var content: String = ""
    var playFrom: String = ""
    var playUrl: String = ""
    var siteKey: String = ""

    var id: String { "\(siteKey)|\(vodId)|\(name)" }
    var identity: String { "\(siteKey)_\(vodId)" }
    var metaLine: String {
        [year, area, typeName].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " · ")
    }
}

struct Episode: Codable, Hashable, Identifiable, Sendable {
    var name: String
    var url: String

    var id: String { "\(name)|\(url)" }
}

/// 详情页「季切换」的一档。
///
/// 首页多季合并后，一张系列卡只带得动一个条目；各季的其它条目要靠它带进详情页，
/// 否则第 2 季在合并之后反而**不可达**（比合并前更难用）。
struct SeasonRef: Codable, Hashable, Identifiable, Sendable {
    var season: Int
    var movie: Movie
    /// 多季时才显示「第N季」，单季留空
    var label: String

    var id: Int { season }
}

struct PlayGroup: Codable, Hashable, Identifiable, Sendable {
    var from: String
    var episodes: [Episode]

    var id: String { from }
}

struct VideoPage: Codable, Hashable, Sendable {
    var list: [Movie] = []
    var classes: [TypeClass] = []
    var page: Int = 1
    var pageCount: Int = 1
    var total: Int = 0

    var hasMore: Bool { page < pageCount }
}

struct ConfigEntry: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case tvbox
        case cms
        case emby
    }

    var id: UUID = UUID()
    var name: String = ""
    var kind: Kind = .tvbox
    var sourceURL: String = ""
    var sites: [Site] = []
    var parseRules: [ParseRule]? = nil
    var createdAt: Date = Date()
    /// 多仓入口里可选的仓库列表；单仓配置为 nil。用于事后「切换仓库」。
    var repos: [ConfigRepo]? = nil
    /// 当前实际使用的仓库地址（多仓时非空）；单仓为 nil。
    var repoURL: String? = nil

    /// 目录层（S2）：当前激活的仓 ID（repoID = sha256(url).prefix(12)）。
    var activeRepoID: String? = nil
    /// 目录层：额外被合并进当前源表的仓。nil = 只用 activeRepoID（旧行为）。
    var enabledRepoIDs: [String]? = nil
    /// 用户显式删除的源 key。刷新/切仓时不得复活，只有用户点「恢复此源」才解禁。
    var deletedKeys: [String]? = nil

    var playableSites: [Site] { sites.filter(\.isPlayableSource) }
}

/// TVBox 顶层 `parses` 规则。type 1 是 JSON 解析接口，type 0 是网页解析器。
struct ParseRule: Codable, Hashable, Sendable {
    var name: String = ""
    var type: Int = 1
    var url: String = ""
}

struct SavedMovie: Codable, Identifiable, Hashable, Sendable {
    var movie: Movie
    var savedAt: Date

    var id: String { movie.identity }
}

struct HistoryItem: Codable, Identifiable, Hashable, Sendable {
    var movie: Movie
    var episodeIndex: Int
    var episodeName: String
    var updatedAt: Date
    var positionMs: Double = 0
    var durationMs: Double = 0

    var id: String { movie.identity }
}

struct ResumeSpot: Codable, Hashable, Sendable {
    var episodeIndex: Int = 0
    var positionMs: Double = 0
    var durationMs: Double = 0
    var updatedAt: Date = Date()
}

struct AppSettings: Codable, Hashable, Sendable {
    var autoNext: Bool = true
    var autoResume: Bool = true
    var preferredRate: Float = 1.0

    // 播放
    var seekForward: Int = 10
    var seekBackward: Int = 10
    var keepAwake: Bool = true
    /// 播放器「时间 + 电量」状态条在控件隐藏后是否仍常驻显示（2026-11-29 用户要求）。
    var playerStatusPersistent: Bool = false
    var skipAd: Bool = true
    var adFilterProxy: Bool = true
    var showResumeToast: Bool = true
    var autoPlayOnDetail: Bool = false
    var doubleTapSeek: Bool = true
    /// 左滑返回时的轻微震动。默认开；关掉后手势照常可用，只是不再有触感反馈。
    var swipeBackHaptic: Bool = true

    // 数据
    var hdPoster: Bool = true
    var searchConcurrency: Int = 8
    var preferredAudioLanguage: String = ""
    var preferredSubtitleLanguage: String = ""

    // MARK: 源层（S4/S6：体检、搜索集、聚合、自动换源）
    /// 导入时抽样测速，把仓/代表源按速度排序后再决定默认仓。
    var sourceProbeOnImport: Bool = true
    /// 回前台 / 冷启动时复检陈旧源。
    var sourceProbeOnForeground: Bool = true
    /// 源体检结果多久算陈旧（小时）。
    var probeFreshHours: Int = 12
    /// 全局搜索最多同时打多少个源（首批）。
    var searchSiteLimit: Int = 12
    /// 多仓导入时最多合并几个仓进当前源表。
    var mergeRepoLimit: Int = 3
    /// 是否把被降权的源也纳入搜索（默认不纳入）。
    var includeDemotedInSearch: Bool = false
    /// 跨源自动兜底：播放失败时自动换到其它健康源。
    var autoSourceFallback: Bool = true
    /// 只在 Wi-Fi 下做抽样播放探测（蜂窝只做轻量延迟探测）。
    var probeOnWiFiOnly: Bool = false

    /// 用户偏好的内容类型（「电影」「电视剧」「动漫」「综艺」「纪录片」…）。
    /// 经典首页横幅推荐会据此加权（见 `HomeHeroPicker.pick`）。
    var preferredGenres: [String] = []

    // MARK: - 海报墙（2026-12-05 v2）
    var posterWallEnabled: Bool = true
    /// 海报墙口味：内容形态 / 题材 / 年代 / 地区 / 不想看。
    var tasteProfile: TasteProfile = TasteProfile()
    /// 海报墙数据源开关。
    var imdbChartsEnabled: Bool = true
    var aniListEnabled: Bool = true

    /// 多评分渠道：Trakt 官方 API 的 client_id（选填）。
    /// 空 = 不请求、不显示 Trakt 分数。其余渠道（豆瓣/IMDb/烂番茄）都是直连公开数据，无需凭据。
    var traktClientId: String = ""

    /// 用户从「继续观看」里隐藏的条目，按片源、影片和集数记录。
    /// 历史与断点仍然保留；再次主动播放并产生新进度后会重新出现。
    var hiddenResumeKeys: [String] = []

    // 诊断
    var verboseLog: Bool = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case autoNext, autoResume, preferredRate
        case seekForward, seekBackward, keepAwake, playerStatusPersistent, skipAd, adFilterProxy
        case showResumeToast, autoPlayOnDetail, hdPoster
        case searchConcurrency, preferredAudioLanguage, preferredSubtitleLanguage, verboseLog
        case doubleTapSeek, traktClientId, swipeBackHaptic
        // 源层（S4/S6）
        case sourceProbeOnImport, sourceProbeOnForeground, probeFreshHours
        case searchSiteLimit, mergeRepoLimit
        case includeDemotedInSearch, autoSourceFallback, probeOnWiFiOnly
        case preferredGenres
        case posterWallEnabled, tasteProfile, imdbChartsEnabled, aniListEnabled
        case hiddenResumeKeys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoNext = (try? container.decodeIfPresent(Bool.self, forKey: .autoNext)) ?? true
        autoResume = (try? container.decodeIfPresent(Bool.self, forKey: .autoResume)) ?? true
        preferredRate = (try? container.decodeIfPresent(Float.self, forKey: .preferredRate)) ?? 1.0
        seekForward = (try? container.decodeIfPresent(Int.self, forKey: .seekForward)) ?? 10
        seekBackward = (try? container.decodeIfPresent(Int.self, forKey: .seekBackward)) ?? 10
        keepAwake = (try? container.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? true
        playerStatusPersistent = (try? container.decodeIfPresent(Bool.self, forKey: .playerStatusPersistent)) ?? false
        skipAd = (try? container.decodeIfPresent(Bool.self, forKey: .skipAd)) ?? true
        adFilterProxy = (try? container.decodeIfPresent(Bool.self, forKey: .adFilterProxy)) ?? true
        showResumeToast = (try? container.decodeIfPresent(Bool.self, forKey: .showResumeToast)) ?? true
        autoPlayOnDetail = (try? container.decodeIfPresent(Bool.self, forKey: .autoPlayOnDetail)) ?? false
        doubleTapSeek = (try? container.decodeIfPresent(Bool.self, forKey: .doubleTapSeek)) ?? true
        hdPoster = (try? container.decodeIfPresent(Bool.self, forKey: .hdPoster)) ?? true
        searchConcurrency = (try? container.decodeIfPresent(Int.self, forKey: .searchConcurrency)) ?? 8
        preferredAudioLanguage = (try? container.decodeIfPresent(String.self, forKey: .preferredAudioLanguage)) ?? ""
        preferredSubtitleLanguage = (try? container.decodeIfPresent(String.self, forKey: .preferredSubtitleLanguage)) ?? ""
        verboseLog = (try? container.decodeIfPresent(Bool.self, forKey: .verboseLog)) ?? false
        traktClientId = (try? container.decodeIfPresent(String.self, forKey: .traktClientId)) ?? ""
        swipeBackHaptic = (try? container.decodeIfPresent(Bool.self, forKey: .swipeBackHaptic)) ?? true
        // 源层（S4/S6）
        sourceProbeOnImport = (try? container.decodeIfPresent(Bool.self, forKey: .sourceProbeOnImport)) ?? true
        sourceProbeOnForeground = (try? container.decodeIfPresent(Bool.self, forKey: .sourceProbeOnForeground)) ?? true
        probeFreshHours = (try? container.decodeIfPresent(Int.self, forKey: .probeFreshHours)) ?? 12
        searchSiteLimit = (try? container.decodeIfPresent(Int.self, forKey: .searchSiteLimit)) ?? 12
        mergeRepoLimit = (try? container.decodeIfPresent(Int.self, forKey: .mergeRepoLimit)) ?? 3
        includeDemotedInSearch = (try? container.decodeIfPresent(Bool.self, forKey: .includeDemotedInSearch)) ?? false
        autoSourceFallback = (try? container.decodeIfPresent(Bool.self, forKey: .autoSourceFallback)) ?? true
        probeOnWiFiOnly = (try? container.decodeIfPresent(Bool.self, forKey: .probeOnWiFiOnly)) ?? false
        preferredGenres = (try? container.decodeIfPresent([String].self, forKey: .preferredGenres)) ?? []
        posterWallEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .posterWallEnabled)) ?? true
        tasteProfile = (try? container.decodeIfPresent(TasteProfile.self, forKey: .tasteProfile)) ?? TasteProfile()
        imdbChartsEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .imdbChartsEnabled)) ?? true
        aniListEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .aniListEnabled)) ?? true
        hiddenResumeKeys = (try? container.decodeIfPresent([String].self, forKey: .hiddenResumeKeys)) ?? []
    }
}

struct AppSnapshot: Codable, Sendable {
    /// 快照 schema 版本。新写 = 2；旧文件缺这个键 = 1（Optional → decodeIfPresent，解码不受影响）。
    /// 只在「需要按版本做迁移」时读取，读取方一律按 `schemaVersion ?? 1` 处理。
    var schemaVersion: Int? = nil
    var configs: [ConfigEntry] = []
    var activeConfigID: UUID?
    var activeSiteKey: String?
    var favorites: [SavedMovie] = []
    var history: [HistoryItem] = []
    var resumes: [String: ResumeSpot] = [:]
    var settings: AppSettings = AppSettings()
    /// 海报墙：想看清单（目录条目，与收藏分开）。
    var watchlist: [WatchlistItem] = []
    /// 海报墙：收藏片单书签（v1 只做书签）。
    var playlistBookmarks: [PlaylistBookmark] = []
    /// 已看过（2026-12-13）：手动标记 + 播放完成度 >95% 自动标记。
    /// ★Optional：旧快照没有这个键，解码后为 nil，读取方一律 `?? WatchHistoryStore()`。
    var watchHistory: WatchHistoryStore? = nil
}

struct PlaybackRequest: Identifiable, Sendable {
    var id = UUID()
    var movie: Movie
    var site: Site
    var groups: [PlayGroup]
    var groupIndex: Int
    var episodeIndex: Int

    var currentGroup: PlayGroup? {
        groups.indices.contains(groupIndex) ? groups[groupIndex] : nil
    }

    var currentEpisode: Episode? {
        guard let group = currentGroup, group.episodes.indices.contains(episodeIndex) else { return nil }
        return group.episodes[episodeIndex]
    }
}

struct ParsedConfig: Sendable {
    var sites: [Site] = []
    var configName: String = ""
    var parseRules: [ParseRule] = []
}

struct ConfigRepo: Codable, Hashable, Identifiable, Sendable {
    var name: String
    var url: String

    /// ★不能用 url 做 id：多仓里常有「两个名字同一个地址」（DC.txt 的
    /// 🚀小盒子 / 菜妮丝线路 都是 tv.菜妮丝.top），重复 id 会让 ForEach 渲染错乱、
    /// 点击落到别的行、切换后打勾也不更新。
    var id: String { "\(name)|\(url)" }
}

enum RRVideoError: LocalizedError, Sendable {
    case invalidURL(String)
    case http(Int, String)
    case emptyResponse
    case unsupported(String)
    case parse(String)
    case noPlayableURL
    case playback(String)
    /// 地址返回的是网页（下载页 / 导航页 / 被拦截页），不是配置。
    /// ★单独成一个 case 是为了让导入摘要能给出「换一个配置地址」这种可行动的结论，
    ///   而不是笼统的「数据解析失败」——实测目标源 27 仓里有 5 个是这种。
    case htmlPage(String)
    /// 传输层错误（超时 / DNS / TLS / 断网），保留 URLError.Code 便于归因与健康记录。
    case transport(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let value):
            return "地址无效：\(value)"
        case .http(let code, let detail):
            return detail.isEmpty ? "服务器返回 HTTP \(code)" : "服务器返回 HTTP \(code)：\(detail)"
        case .emptyResponse:
            return "服务器返回空内容"
        case .unsupported(let message):
            return message
        case .parse(let message):
            return "数据解析失败：\(message)"
        case .noPlayableURL:
            return "没有解析到可播放的 m3u8 / mp4 地址"
        case .playback(let message):
            return "播放失败：\(message)"
        case .htmlPage(let hint):
            return hint.isEmpty
                ? "这个地址返回的是网页（下载页 / 导航页），不是配置文件"
                : "这个地址返回的是网页：\(hint)"
        case .transport(let code, let message):
            return message.isEmpty ? "网络连接失败（\(code)）" : "网络连接失败：\(message)"
        }
    }

    /// 给健康记录用的粗分类。UI 文案走 `errorDescription`，这一层只用于统计与降权。
    var failureClass: String {
        switch self {
        case .invalidURL: return "config"
        case .http(let code, _): return (code == 401 || code == 403) ? "blocked" : "net"
        case .emptyResponse: return "empty"
        case .unsupported: return "unsupported"
        case .parse: return "parse"
        case .noPlayableURL: return "play"
        case .playback: return "play"
        case .htmlPage: return "html"
        case .transport: return "net"
        }
    }
}
