import Foundation
import CryptoKit

/// 一个源的稳定坐标：哪个配置、哪个仓库、哪个 key。
///
/// `Site.key` 仍然是收藏 / 历史 / 续播 / Keychain 的关联键，**永不改**；
/// `repoID` 只用来区分「同一个 key 来自不同仓库」的情况（多仓合并时会出现）。
struct SourceRef: Hashable, Codable, Sendable {
    var configID: UUID
    var repoID: String?
    var siteKey: String
}

enum SourceIdentity {
    /// 仓库 ID：取 URL 的规范化形式的 sha256 前 12 位。
    /// 用它而不是直接用 URL，是因为 URL 会带签名/token（gitee raw、kdocs 之类），
    /// 每次抓到的都不一样，不能让「同一个仓」变成两个仓。
    static func repoID(for urlString: String) -> String {
        let normalized = normalizedRepoURL(urlString)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(12))
    }

    /// 归一化：去掉 query（签名参数）、统一小写 host、去掉末尾斜杠。
    /// 注意**保留 path**：同一个 host 下不同大仓是不同的仓库。
    static func normalizedRepoURL(_ urlString: String) -> String {
        let raw = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: raw) else { return raw.lowercased() }
        components.query = nil
        components.fragment = nil
        components.host = components.host?.lowercased()
        var path = components.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        components.path = path
        // 非 ASCII 主机（中文域名仓在目标源里有 3 个）交给 URLComponents 处理：
        // 设 host 后取 `url` 会自动转 punycode，无需手工编码。
        return components.url?.absoluteString ?? raw.lowercased()
    }

    /// 跨仓同 key 的命名空间化 key。
    /// ★合并多仓时**一律**加后缀，不能只在「与存量冲突」时加 —— 存量里本来就没有这些 key。
    static func namespacedKey(_ siteKey: String, repoID: String) -> String {
        "\(siteKey)@\(repoID.prefix(8))"
    }

    /// 判断两个站点是否等价（key 相同 且 归一化后的 api 相同）。
    /// 用于跨仓去重：两个仓各有 `key = "豆瓣"` 但指向不同 api 时，它们是两个不同的源。
    static func isSameSite(_ lhs: Site, _ rhs: Site) -> Bool {
        guard lhs.key == rhs.key else { return false }
        return normalizedAPI(lhs.api) == normalizedAPI(rhs.api)
    }

    static func normalizedAPI(_ api: String) -> String {
        var value = api.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("//") { value = "https:" + value }
        // 去掉 query 与尾斜杠：`?ac=list` 与 `?ac=videolist` 是同一台接口。
        if let index = value.firstIndex(of: "?") { value = String(value[..<index]) }
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }
}
