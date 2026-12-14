import Foundation

/// 在 `@Sendable` 闭包里回写实测延迟用的容器（Swift 不允许在泛型函数内嵌类型）。
private final class LatencyBox: @unchecked Sendable {
    var ms = 0
}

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

    func search(site: Site, keyword: String, page: Int = 1,
                background: Bool = false) async throws -> VideoPage {
        try await scheduled(site, isProbe: background) {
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
        // ★2026-12-01：延迟只算**真正发请求**的时间，不含在 `SourceScheduler` 里排队等并发槽的时间。
        //   以前从 acquire 之前开始计时，搜 29 个源时排在后面的源会被前面的队列拖成「慢源」，
        //   换源列表里的延迟就失去参考价值（健康评分也被同样污染）。
        let box = LatencyBox()
        do {
            let value = try await SourceScheduler.run(site: site, isProbe: isProbe) {
                let started = Date()
                defer { box.ms = Int(Date().timeIntervalSince(started) * 1000) }
                return try await work()
            }
            // 有些源会把取消包装成空列表。保留返回值，但不让它清零真实的失败记录。
            if Task.isCancelled { return value }
            let latency = box.ms
            #if DEBUG
            print("[src] \(site.key) OK \(latency)ms")
            #endif
            SourceHealthStore.shared.recordSuccess(key: site.key, latencyMs: latency)
            return value
        } catch {
            // 用户收起页面或搜索够数后取消，不是站点失败。调度槽已由 run 归还。
            if Task.isCancelled || error is CancellationError { throw error }
            let failureClass = (error as? RRVideoError)?.failureClass ?? "net"
            SourceHealthStore.shared.recordFailure(key: site.key,
                                                   failureClass: failureClass,
                                                   isOnline: isOnline)
            #if DEBUG
            print("[src] \(site.key) FAIL \(failureClass): \(error.localizedDescription)")
            #endif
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
        // ★2026-11-30 修复「分享页里是相对路径 → 整源都不能播」：
        //   非凡资源（ffzy）这类源的播放页只给 `const url = "/20261117/xxx/index.m3u8?sign=…"`，
        //   以前的正则只认 `http(s)://` 和 `//host/…`，页面相对路径一条都匹配不上，
        //   解析必然抛 noPlayableURL —— 该源下**所有**视频都播不了（真机实测复现）。
        //   现在额外扫页面相对路径（/…），按分享页自己的 origin 补成绝对地址。
        let absolutePattern = #"(?:https?:)?//[^\s"'<>]+"#
        let relativePattern = #""/[^\s"'<>]+?(?:\.m3u8|\.mp4)[^\s"'<>]*""#
        var candidates: [String] = []

        func collect(pattern: String) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            else { return }
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            for match in regex.matches(in: normalized, options: [], range: range) {
                guard let matchRange = Range(match.range, in: normalized) else { continue }
                var value = String(normalized[matchRange])
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\");,"))
                if value.hasPrefix("//") { value = "\(baseURL.scheme ?? "https"):\(value)" }
                if !candidates.contains(value) { candidates.append(value) }
            }
        }
        collect(pattern: absolutePattern)
        // 页面相对路径（含引号包裹，取出内容后相对于分享页 origin 解析）。
        if let regex = try? NSRegularExpression(pattern: relativePattern, options: [.caseInsensitive]) {
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            for match in regex.matches(in: normalized, options: [], range: range) {
                guard let matchRange = Range(match.range, in: normalized) else { continue }
                var value = String(normalized[matchRange])
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\");,"))
                if let absolute = URL(string: value, relativeTo: baseURL)?.absoluteURL,
                   absolute.scheme == "http" || absolute.scheme == "https" {
                    let string = absolute.absoluteString
                    if !candidates.contains(string) { candidates.append(string) }
                }
            }
        }
        // 页面里还可能直接给不带引号的相对路径（脚本里拼接的字符串）。
        if let regex = try? NSRegularExpression(pattern: #"(?<![:/])\/[^\s"'<>]+\.(?:m3u8|mp4)[^\s"'<>]*"#,
                                                 options: [.caseInsensitive]) {
            let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
            for match in regex.matches(in: normalized, options: [], range: range) {
                guard let matchRange = Range(match.range, in: normalized) else { continue }
                var value = String(normalized[matchRange])
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\");,"))
                if let absolute = URL(string: value, relativeTo: baseURL)?.absoluteURL,
                   absolute.scheme == "http" || absolute.scheme == "https" {
                    let string = absolute.absoluteString
                    if !candidates.contains(string) { candidates.append(string) }
                }
            }
        }
        let hls = candidates.first { $0.lowercased().contains(".m3u8") }
        let mp4 = candidates.first { $0.lowercased().contains(".mp4") }
        return URL(string: hls ?? mp4 ?? "")
    }
}
