import Foundation

/// 源能力三态：可运行 / 降级可运行 / 不可运行。
///
/// ★为什么按「协议分类」而不是 TVBox 的 raw type 判定：
///   `SiteKind` 把 type 4 映射成 `.emby`，但真实多仓里 76 个 type4 只是普通 CMS 接口。
///   直接按 raw type 会把这些站算成「可播放的 Emby」，污染全局搜索、换源面板与聚合。
enum SourceCapability: String, Codable, Sendable {
    /// 能正常取数、能播放。
    case runnable
    /// 能进来但可能不完整（例如声明了外站播放器、缺 ext、只支持列表不支持搜索）。
    case degraded
    /// 结构上就不可能跑（csp Java / JAR / Python / 未知 type）。
    case unrunnable
}

/// 不可运行 / 降级的具体原因。接 UI 时**一律走 `SourceCapabilityCopy`**，
/// 不要在视图里各拼各的字符串。
enum SourceBlockReason: String, Codable, Sendable {
    case cspJava            // csp_ 前缀：Java 蜘蛛，需要 JAR/dex
    case jarDex             // 声明了 jar 且 api 是 jar 类
    case python             // py_ 前缀 / .py
    case driverUnresolvable // type3 但驱动不是可解析的 .js
    case unsupportedType    // type2 / 未知 type
    case htmlPage           // 地址返回网页
    case encryptedNoKey     // 加密但缺 key=
    case emptyConfig        // 配置里没有站点
    case webPlayerOnly      // 声明了 playUrl / playerType：需要外站播放器
    case clickParse         // 声明了 click：需要网页点击解析
    case embyCredentials    // 缺 Emby 凭据
    case noSearch           // 可播放但不可搜索
}

/// 面向用户的统一文案：标题 / 说明 / 下一步。
struct CapabilityCopy: Sendable {
    var title: String
    var detail: String
    var nextStep: String
}

enum SourceCapabilityCopy {
    static func copy(for reason: SourceBlockReason) -> CapabilityCopy {
        switch reason {
        case .cspJava:
            return CapabilityCopy(
                title: "协议不支持",
                detail: "这个源由 Java 类实现（csp_ 系列），需要 JAR 与 dex 运行环境。",
                nextStep: "iOS 版无法运行这类源，它不会出现在搜索与换源里。")
        case .jarDex:
            return CapabilityCopy(
                title: "协议不支持",
                detail: "这个源需要外部 JAR 包运行。",
                nextStep: "iOS 版无法加载 JAR，它不会出现在搜索与换源里。")
        case .python:
            return CapabilityCopy(
                title: "协议不支持",
                detail: "这个源由 Python 脚本实现。",
                nextStep: "iOS 版没有 Python 运行时，它不会出现在搜索与换源里。")
        case .driverUnresolvable:
            return CapabilityCopy(
                title: "驱动无法解析",
                detail: "这是一个 JS 源，但配置里的驱动地址无法解析成可下载的 .js 文件。",
                nextStep: "多半是配置本身写错了，可以换一个仓库或换一份配置。")
        case .unsupportedType:
            return CapabilityCopy(
                title: "接口类型不支持",
                detail: "这个源使用了当前版本不认识的接口类型。",
                nextStep: "它会被保留在列表里，但不会参与搜索与播放。")
        case .htmlPage:
            return CapabilityCopy(
                title: "地址返回的是网页",
                detail: "这个地址打开是一个网页（下载页 / 导航页 / 被拦截页），不是配置文件。",
                nextStep: "换一个配置地址，或换一个仓库。")
        case .encryptedNoKey:
            return CapabilityCopy(
                title: "配置已加密",
                detail: "这份配置是加密的，需要地址里带密钥参数。",
                nextStep: "找回带 key= 参数的完整地址再试。")
        case .emptyConfig:
            return CapabilityCopy(
                title: "配置里没有源",
                detail: "这份配置解析成功，但里面没有可用的片源。",
                nextStep: "换一个仓库或换一份配置。")
        case .webPlayerOnly:
            return CapabilityCopy(
                title: "需要外站播放器",
                detail: "这个源声明了独立的播放页，播放要跳到外部播放器。",
                nextStep: "源可以浏览，但 App 内可能播不了。")
        case .clickParse:
            return CapabilityCopy(
                title: "需要网页点击解析",
                detail: "这个源要靠模拟点击网页才能拿到播放地址。",
                nextStep: "源可以浏览，但 App 内可能播不了。")
        case .embyCredentials:
            return CapabilityCopy(
                title: "需要登录信息",
                detail: "这是一个 Emby 服务器，但没有登录凭据。",
                nextStep: "在「添加 Emby」里补齐地址与账号。")
        case .noSearch:
            return CapabilityCopy(
                title: "不可搜索",
                detail: "这个源只能浏览分类，不提供搜索接口。",
                nextStep: "它仍可浏览与播放，只是不出现在全局搜索里。")
        }
    }
}

/// 一个站点在导入时的完整判定结果。
struct SiteCapability: Sendable {
    var capability: SourceCapability
    var reason: SourceBlockReason?
    /// 站点是否可被播放（`runnable && kind 可播`）。
    var playable: Bool
    var searchable: Bool
    /// 协议分类，与 `SiteExtras.protocolClass` 同源。
    var protocolClass: String

    var copy: CapabilityCopy? { reason.map(SourceCapabilityCopy.copy(for:)) }
}

enum SourceCapabilityResolver {
    /// 从 `Site` 推导能力。**入口唯一**：导入摘要、源列表徽标、搜索集、换源候选都读它。
    static func resolve(_ site: Site) -> SiteCapability {
        let protocolClass = site.extras?.protocolClass ?? fallbackProtocolClass(site)
        var capability: SourceCapability = .runnable
        var reason: SourceBlockReason?

        if !site.runnable {
            capability = .unrunnable
            reason = blockReason(site: site, protocolClass: protocolClass)
        } else if site.extras?.playUrl != nil || (site.extras?.playerType ?? 0) > 0 {
            // 声明了外站播放器：能取数、能浏览，但 App 内播放要跳转。
            capability = .degraded
            reason = .webPlayerOnly
        } else if site.extras?.click != nil {
            capability = .degraded
            reason = .clickParse
        } else if !site.searchable {
            capability = .degraded
            reason = .noSearch
        }

        return SiteCapability(capability: capability,
                              reason: reason,
                              playable: site.isPlayableSource && capability != .unrunnable,
                              searchable: site.searchable && capability != .unrunnable,
                              protocolClass: protocolClass)
    }

    private static func blockReason(site: Site, protocolClass: String) -> SourceBlockReason {
        switch protocolClass {
        case "cspJava": return .cspJava
        case "jarDex": return .jarDex
        case "python": return .python
        case "unsupported": return .unsupportedType
        default: break
        }
        if site.kind == .jsSpider { return .driverUnresolvable }
        if site.isEmby { return .embyCredentials }
        return .unsupportedType
    }

    /// `extras` 缺失时（老快照、手工添加的源）从 `Site` 现有字段推。
    private static func fallbackProtocolClass(_ site: Site) -> String {
        switch site.kind {
        case .jsSpider:
            if site.api.hasPrefix("csp_") { return "cspJava" }
            if site.api.lowercased().hasPrefix("py_") { return "python" }
            return "jsClass"
        case .emby: return "emby"
        case .cmsXML: return "cmsXML"
        case .cmsJSON: return "cmsJSON"
        }
    }
}

/// 一次导入的逐仓统计，供导入摘要与「N 站 · M 可用 · K 排除」口径使用。
struct SourceTotals: Codable, Hashable, Sendable {
    var parsed: Int = 0
    var playable: Int = 0
    var searchable: Int = 0
    /// 按原因分组的不可运行数（reason 的 rawValue → 数量）。
    var blocked: [String: Int] = [:]
    /// 降级可运行的数量。
    var degraded: Int = 0

    static func compute(from sites: [Site]) -> SourceTotals {
        var totals = SourceTotals()
        totals.parsed = sites.count
        for site in sites {
            let resolved = SourceCapabilityResolver.resolve(site)
            if resolved.playable { totals.playable += 1 }
            if resolved.searchable { totals.searchable += 1 }
            switch resolved.capability {
            case .unrunnable:
                let key = (resolved.reason ?? .unsupportedType).rawValue
                totals.blocked[key, default: 0] += 1
            case .degraded:
                totals.degraded += 1
            case .runnable:
                break
            }
        }
        return totals
    }

    /// 「234 站 · 66 可用 · 168 排除」这一口径的唯一出口。
    var summaryText: String {
        let excluded = parsed - playable
        return "\(parsed) 站 · \(playable) 可用" + (excluded > 0 ? " · \(excluded) 排除" : "")
    }

    /// 排除原因的短说明，例如「113 协议不支持 · 55 仅浏览」。
    var blockedSummary: String {
        var parts: [String] = []
        if let csp = blocked["cspJava"], csp > 0 { parts.append("\(csp) 协议不支持") }
        if let py = blocked["python"], py > 0 { parts.append("\(py) Python 源") }
        if degraded > 0 { parts.append("\(degraded) 仅浏览") }
        return parts.joined(separator: " · ")
    }
}
