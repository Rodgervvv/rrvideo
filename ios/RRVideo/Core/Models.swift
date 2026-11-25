import Foundation

enum SiteKind: Int, Codable, Sendable {
    case cmsJSON = 0
    case cmsXML = 1
    case jsSpider = 3
    case emby = 4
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

    var id: String { key }
    var kind: SiteKind { SiteKind(rawValue: type) ?? .cmsJSON }
    var isEmby: Bool { kind == .emby }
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

enum ThemeMode: String, Codable, CaseIterable, Sendable {
    case system
    case dark
    case light

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "夜间"
        case .light: return "日间"
        }
    }
}

struct AppSettings: Codable, Hashable, Sendable {
    var autoNext: Bool = true
    var autoResume: Bool = true
    var preferredRate: Float = 1.0

    // 外观
    var theme: ThemeMode = .system

    // 播放
    var seekForward: Int = 10
    var seekBackward: Int = 10
    var keepAwake: Bool = true
    var skipAd: Bool = true
    var adFilterProxy: Bool = true
    var showResumeToast: Bool = true
    var autoPlayOnDetail: Bool = false
    var doubleTapSeek: Bool = true
    /// 左滑返回时的轻微震动。默认开；关掉后手势照常可用，只是不再有触感反馈。
    var swipeBackHaptic: Bool = true

    // 数据
    var hdPoster: Bool = true
    var aggregateEnabled: Bool = false
    var searchConcurrency: Int = 8
    var preferredAudioLanguage: String = ""
    var preferredSubtitleLanguage: String = ""

    /// 多评分渠道：Trakt 官方 API 的 client_id（选填）。
    /// 空 = 不请求、不显示 Trakt 分数。其余渠道（豆瓣/IMDb/烂番茄）都是直连公开数据，无需凭据。
    var traktClientId: String = ""

    // 诊断
    var verboseLog: Bool = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case autoNext, autoResume, preferredRate, theme
        case seekForward, seekBackward, keepAwake, skipAd, adFilterProxy
        case showResumeToast, autoPlayOnDetail, hdPoster, aggregateEnabled
        case searchConcurrency, preferredAudioLanguage, preferredSubtitleLanguage, verboseLog
        case doubleTapSeek, traktClientId, swipeBackHaptic
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoNext = (try? container.decodeIfPresent(Bool.self, forKey: .autoNext)) ?? true
        autoResume = (try? container.decodeIfPresent(Bool.self, forKey: .autoResume)) ?? true
        preferredRate = (try? container.decodeIfPresent(Float.self, forKey: .preferredRate)) ?? 1.0
        theme = (try? container.decodeIfPresent(ThemeMode.self, forKey: .theme)) ?? .system
        seekForward = (try? container.decodeIfPresent(Int.self, forKey: .seekForward)) ?? 10
        seekBackward = (try? container.decodeIfPresent(Int.self, forKey: .seekBackward)) ?? 10
        keepAwake = (try? container.decodeIfPresent(Bool.self, forKey: .keepAwake)) ?? true
        skipAd = (try? container.decodeIfPresent(Bool.self, forKey: .skipAd)) ?? true
        adFilterProxy = (try? container.decodeIfPresent(Bool.self, forKey: .adFilterProxy)) ?? true
        showResumeToast = (try? container.decodeIfPresent(Bool.self, forKey: .showResumeToast)) ?? true
        autoPlayOnDetail = (try? container.decodeIfPresent(Bool.self, forKey: .autoPlayOnDetail)) ?? false
        doubleTapSeek = (try? container.decodeIfPresent(Bool.self, forKey: .doubleTapSeek)) ?? true
        hdPoster = (try? container.decodeIfPresent(Bool.self, forKey: .hdPoster)) ?? true
        aggregateEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .aggregateEnabled)) ?? false
        searchConcurrency = (try? container.decodeIfPresent(Int.self, forKey: .searchConcurrency)) ?? 8
        preferredAudioLanguage = (try? container.decodeIfPresent(String.self, forKey: .preferredAudioLanguage)) ?? ""
        preferredSubtitleLanguage = (try? container.decodeIfPresent(String.self, forKey: .preferredSubtitleLanguage)) ?? ""
        verboseLog = (try? container.decodeIfPresent(Bool.self, forKey: .verboseLog)) ?? false
        traktClientId = (try? container.decodeIfPresent(String.self, forKey: .traktClientId)) ?? ""
        swipeBackHaptic = (try? container.decodeIfPresent(Bool.self, forKey: .swipeBackHaptic)) ?? true
    }
}

struct AppSnapshot: Codable, Sendable {
    var configs: [ConfigEntry] = []
    var activeConfigID: UUID?
    var activeSiteKey: String?
    var favorites: [SavedMovie] = []
    var history: [HistoryItem] = []
    var resumes: [String: ResumeSpot] = [:]
    var settings: AppSettings = AppSettings()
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

    var id: String { url }
}

enum RRVideoError: LocalizedError, Sendable {
    case invalidURL(String)
    case http(Int, String)
    case emptyResponse
    case unsupported(String)
    case parse(String)
    case noPlayableURL
    case playback(String)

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
        }
    }
}
