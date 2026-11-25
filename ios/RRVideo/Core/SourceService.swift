import Foundation

final class SourceService: @unchecked Sendable {
    let cms = CMSClient()
    let emby = EmbyService()
    let js = JSSpider.shared

    func fetchClasses(site: Site, fresh: Bool = false) async throws -> [TypeClass] {
        switch site.kind {
        case .emby: return try await emby.fetchClasses(site: site)
        case .jsSpider: return try await js.classes(site: site)
        default: return await cms.fetchClasses(site: site, fresh: fresh)
        }
    }

    func list(site: Site, typeID: String, page: Int, filters: [String: String] = [:],
              fresh: Bool = false) async throws -> VideoPage {
        switch site.kind {
        case .emby: return try await emby.list(site: site, typeID: typeID, page: page, filters: filters)
        case .jsSpider: return try await js.list(site: site, typeID: typeID,
                                                 page: page, filters: filters)
        default: return try await cms.list(site: site, typeID: typeID, page: page, filters: filters, fresh: fresh)
        }
    }

    func detail(site: Site, id: String, fresh: Bool = false) async throws -> Movie? {
        switch site.kind {
        case .emby: return try await emby.detail(site: site, id: id)
        case .jsSpider: return try await js.detail(site: site, id: id)
        default: return try await cms.detail(site: site, id: id, fresh: fresh)
        }
    }

    func search(site: Site, keyword: String, page: Int = 1) async throws -> VideoPage {
        switch site.kind {
        case .emby: return try await emby.search(site: site, keyword: keyword, page: page)
        case .jsSpider: return try await js.search(site: site, keyword: keyword, page: page)
        default: return try await cms.search(site: site, keyword: keyword, page: page)
        }
    }

    func filters(site: Site, typeID: String) async -> [FilterGroup] {
        switch site.kind {
        case .emby: return await emby.fetchFilters(site: site, parentID: typeID)
        case .jsSpider: return (try? await js.filters(site: site, typeID: typeID)) ?? []
        default: return await cms.filters(site: site, typeID: typeID)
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
