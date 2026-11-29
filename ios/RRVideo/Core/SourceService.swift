import Foundation

/// 取数派发层。**所有源侧取数都必须经过这里**，这样调度预算与健康记录只有一个落点。
final class SourceService: @unchecked Sendable {
    let cms = CMSClient()
    let emby = EmbyService()
    let js = JSSpider.shared

    /// 离线判定：离线时失败**不计数**，避免「用户断网 = 所有源被降权」。
    private var isOnline: Bool { NetworkMonitor.shared.isOnline }

    func fetchClasses(site: Site, fresh: Bool = false) async throws -> [TypeClass] {
        try await scheduled(site, isProbe: false) {
            switch site.kind {
            case .emby: return try await self.emby.fetchClasses(site: site)
            case .jsSpider: return try await self.js.classes(site: site)
            default: return await self.cms.fetchClasses(site: site, fresh: fresh)
            }
        }
    }

    func list(site: Site, typeID: String, page: Int, filters: [String: String] = [:],
              fresh: Bool = false) async throws -> VideoPage {
        try await scheduled(site, isProbe: false) {
            switch site.kind {
            case .emby:
                return try await self.emby.list(site: site, typeID: typeID, page: page, filters: filters)
            case .jsSpider:
                return try await self.js.list(site: site, typeID: typeID, page: page, filters: filters)
            default:
                return try await self.cms.list(site: site, typeID: typeID, page: page,
                                               filters: filters, fresh: fresh)
            }
        }
    }

    func detail(site: Site, id: String, fresh: Bool = false) async throws -> Movie? {
        try await scheduled(site, isProbe: false) {
            switch site.kind {
            case .emby: return try await self.emby.detail(site: site, id: id)
            case .jsSpider: return try await self.js.detail(site: site, id: id)
            default: return try await self.cms.detail(site: site, id: id, fresh: fresh)
            }
        }
    }

    func search(site: Site, keyword: String, page: Int = 1) async throws -> VideoPage {
        try await scheduled(site, isProbe: false) {
            switch site.kind {
            case .emby: return try await self.emby.search(site: site, keyword: keyword, page: page)
            case .jsSpider: return try await self.js.search(site: site, keyword: keyword, page: page)
            default: return try await self.cms.search(site: site, keyword: keyword, page: page)
            }
        }
    }

    func filters(site: Site, typeID: String) async -> [FilterGroup] {
        let result: [FilterGroup]? = try? await scheduled(site, isProbe: false) {
            switch site.kind {
            case .emby: return await self.emby.fetchFilters(site: site, parentID: typeID)
            case .jsSpider: return (try? await self.js.filters(site: site, typeID: typeID)) ?? []
            default: return await self.cms.filters(site: site, typeID: typeID)
            }
        }
        return result ?? []
    }

    /// 走调度预算 + 记录健康。
    ///
    /// 健康记录的两条纪律：
    ///   - 成功一次即清零（`recordSuccess`）
    ///   - **直链 404 / 播放内容失败不算站点失败**（那属于播放层，由 PlaybackHost 用
    ///     `isContentFailure: true` 单独上报）
    private func scheduled<T: Sendable>(_ site: Site, isProbe: Bool,
                                        _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let started = Date()
        do {
            let value = try await SourceScheduler.run(site: site, isProbe: isProbe) { try await work() }
            let latency = Int(Date().timeIntervalSince(started) * 1000)
            SourceHealthStore.shared.recordSuccess(key: site.key, latencyMs: latency)
            return value
        } catch {
            let failureClass = (error as? RRVideoError)?.failureClass ?? "net"
            SourceHealthStore.shared.recordFailure(key: site.key,
                                                   failureClass: failureClass,
                                                   isOnline: isOnline)
            throw error
        }
    }
}
/// type3 `parse:1` 的二次解析。优先使用返回的 `jx` 同名规则，否则取第一条 JSON 规则。
final class ParseRuleResolver: @unchecked Sendable {
    private let network = NetworkClient.shared

    func resolve(jx: String, rawURL: String, rules: [ParseRule], site: Site) async throws -> URL? {
        guard let rule = selectRule(jx: jx, rules: rules) else { return nil }
        switch rule.type {
        case 1:
            let endpoint = rule.url + (CMSClient.encoded(rawURL))
            let text = try await network.fetchText(urlString: endpoint, site: site, timeout: 12)
            let object = try JSONCleaner.object(from: text)
            guard let value = object["url"] as? String,
                  let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return nil }
            return url
        case 0:
            return try await PlaybackResolver().resolve(rule.url + rawURL, site: site).url
        default:
            return nil
        }
    }

    private func selectRule(jx: String, rules: [ParseRule]) -> ParseRule? {
        if !jx.isEmpty, let matched = rules.first(where: { $0.name == jx }) {
            return matched
        }
        return rules.first(where: { $0.type == 1 }) ?? rules.first(where: { $0.type == 0 })
    }
}

struct PlaybackSource: Sendable {
    var url: URL
    var headers: [String: String]
}

final class PlaybackResolver: @unchecked Sendable {
    private let network = NetworkClient.shared

    func resolve(_ rawURL: String, site: Site) async throws -> PlaybackSource {
        let raw = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw RRVideoError.invalidURL(raw)
        }
        let ext = url.pathExtension.lowercased()
        let known: Set<String> = ["m3u8", "mp4", "m4v", "mov"]
        if known.contains(ext) {
            return PlaybackSource(url: url, headers: playbackHeaders(site: site, for: url))
        }

        var head: HTTPResult?
        do {
            head = try await network.send("HEAD", urlString: raw, headers: network.headers(for: site), timeout: 9)
        } catch {
            head = nil
        }
        if let head, (200..<400).contains(head.status) {
            let mime = head.mimeType
            if mime.contains("mpegurl") || mime.hasPrefix("video/") ||
                (mime.contains("octet-stream") && !mime.contains("text")) {
                return PlaybackSource(url: url, headers: playbackHeaders(site: site, for: url))
            }
        }

        // The address is a share/landing page: fetch it and prefer HLS, then MP4.
        let pageText: String
        do {
            pageText = try await network.fetchText(urlString: raw, site: site, timeout: 15)
        } catch {
            if let head, (200..<400).contains(head.status), !head.mimeType.contains("html") {
                return PlaybackSource(url: url, headers: playbackHeaders(site: site, for: url))
            }
            throw RRVideoError.noPlayableURL
        }
        if let media = extractMediaURL(from: pageText, baseURL: url) {
            return PlaybackSource(url: media, headers: playbackHeaders(site: site, for: media))
        }
        throw RRVideoError.noPlayableURL
    }

    private func playbackHeaders(site: Site, for url: URL) -> [String: String] {
        var headers: [String: String] = [:]
        headers["User-Agent"] = site.ua.isEmpty ? NetworkClient.defaultUA : site.ua
        if let scheme = url.scheme, let host = url.host {
            let port = url.port.map { ":\($0)" } ?? ""
            headers["Referer"] = "\(scheme)://\(host)\(port)/"
            headers["Origin"] = "\(scheme)://\(host)\(port)"
        }
        return headers
    }

    private func extractMediaURL(from source: String, baseURL: URL) -> URL? {
        let normalized = source
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u0026", with: "&")
            .replacingOccurrences(of: "&amp;", with: "&")
        let pattern = #"(?:https?:)?//[^\s"'<>]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        let matches = regex.matches(in: normalized, options: [], range: range)
        var candidates: [String] = []
        for match in matches {
            guard let matchRange = Range(match.range, in: normalized) else { continue }
            var value = String(normalized[matchRange])
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: ");,"))
            if value.hasPrefix("//") { value = "\(baseURL.scheme ?? "https"):\(value)" }
            if !candidates.contains(value) { candidates.append(value) }
        }
        let hls = candidates.first { $0.lowercased().contains(".m3u8") }
        let mp4 = candidates.first { $0.lowercased().contains(".mp4") }
        return URL(string: hls ?? mp4 ?? "")
    }
}
