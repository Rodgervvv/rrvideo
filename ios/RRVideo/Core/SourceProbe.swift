import Foundation

/// 一次探测的结果。
struct ProbeResult: Sendable {
    var siteKey: String
    var tier: ProbeTier
    var ok: Bool
    var latencyMs: Int?
    var throughputKBps: Double?
    var itemCount: Int?
    var failureClass: String?
    var message: String?
}

/// 站点探测：T1 延迟、T2 抽样播放。
///
/// ★口径（与上游 tvyuan 的 test_play_speed 对齐，但请求量压到 1/10）：
///   T1 = 一次最便宜的列表请求，同时拿到延迟、有效性、条目数。
///   T2 = master 用 `Range: bytes=0-4095` + 首个分片用 `Range: bytes=0-65535`，
///        最多试 3 个分片、成功 2 个即算通过，总下载 ≤512KB，硬超时 8s，换算 KB/s。
///   抽样而不是全量播放，是因为一轮体检可能涉及几十个源，全量会把用户流量打穿。
final class SourceProbe: @unchecked Sendable {
    static let shared = SourceProbe()

    private let network = NetworkClient.shared

    /// T1：只测延迟与有效性。
    /// ★2026-11-30 修复误判：`ac=list` 没有 class 时退回 `ac=videolist` 再试一次——
    ///   只支持 videolist 的正常 CMS 源之前会被 T1 判失败、第一次就进「不可用」
    ///   （对齐 `CMSClient.fetchClasses` 的回退行为）。
    func probeLatency(site: Site) async -> ProbeResult {
        let started = Date()
        do {
            let url = CMSClient.join(site.api, "ac=list")
            let text = try await network.fetchText(urlString: url, site: site, timeout: 8)
            let latency = Int(Date().timeIntervalSince(started) * 1000)
            // 用同一个响应做解析，不额外发请求。
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return ProbeResult(siteKey: site.key, tier: .t1, ok: false, latencyMs: latency,
                                   failureClass: "empty", message: "响应为空")
            }
            if JSONCleaner.isHTMLPage(trimmed) {
                return ProbeResult(siteKey: site.key, tier: .t1, ok: false, latencyMs: latency,
                                   failureClass: "html", message: "返回的是网页")
            }
            let count: Int
            if trimmed.hasPrefix("<") {
                count = (try? CMSXMLParser.parseClasses(trimmed))?.count ?? 0
            } else {
                let root = try JSONCleaner.object(from: trimmed)
                count = root.array("class").count
            }
            if count > 0 {
                return ProbeResult(siteKey: site.key, tier: .t1, ok: true, latencyMs: latency,
                                   itemCount: count)
            }
            // ac=list 没有 class：videolist 回退（只要能取回一页列表就算源活着）。
            let fallbackURL = CMSClient.join(site.api, "ac=videolist&pg=1")
            let page = try await network.fetchText(urlString: fallbackURL, site: site, timeout: 8)
            let pageTrimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pageTrimmed.isEmpty, !JSONCleaner.isHTMLPage(pageTrimmed) else {
                return ProbeResult(siteKey: site.key, tier: .t1, ok: false, latencyMs: latency,
                                   failureClass: "empty", message: "响应为空")
            }
            let pageCount: Int
            if pageTrimmed.hasPrefix("<") {
                pageCount = (try? CMSXMLParser.parseClasses(pageTrimmed))?.count ?? 0
            } else {
                let pageRoot = try JSONCleaner.object(from: pageTrimmed)
                pageCount = pageRoot.array("list").count
            }
            return ProbeResult(siteKey: site.key, tier: .t1, ok: true, latencyMs: latency,
                               itemCount: pageCount)
        } catch {
            return ProbeResult(siteKey: site.key, tier: .t1, ok: false, latencyMs: nil,
                               failureClass: (error as? RRVideoError)?.failureClass ?? "net",
                               message: error.localizedDescription)
        }
    }

    /// T2：抽样播放测吞吐。只对 CMS 源做（type3 走 JS 引擎，代价太高）。
    func probeThroughput(site: Site) async -> ProbeResult {
        let started = Date()
        do {
            // 1) 取一页列表，挑第一条有播放地址的。
            let page = try await CMSClient().list(site: site, typeID: "", page: 1)
            guard let movie = page.list.first(where: { !$0.playUrl.isEmpty }) else {
                return ProbeResult(siteKey: site.key, tier: .t2, ok: false,
                                   failureClass: "play", message: "列表里没有可抽样的播放地址")
            }
            let groups = CMSParserGroups.groups(from: movie.playFrom, playURL: movie.playUrl)
            guard let firstURL = groups.first?.episodes.first?.url, firstURL.contains(".m3u8") else {
                return ProbeResult(siteKey: site.key, tier: .t2, ok: false,
                                   failureClass: "play", message: "首条不是 m3u8")
            }
            // 2) master：只要前 4KB。
            let master = try await fetchRange(firstURL, bytes: 4095, timeout: 8)
            guard master.text.contains("#EXTM3U") || master.text.contains("#EXTINF") else {
                return ProbeResult(siteKey: site.key, tier: .t2, ok: false,
                                   failureClass: "play", message: "master 不是有效 m3u8")
            }
            // 3) 找媒体清单与分片。
            let mediaURL = Self.mediaPlaylistURL(from: master.text, base: firstURL) ?? firstURL
            let media = mediaURL == firstURL ? master.text
                : (try await fetchRange(mediaURL, bytes: 4095, timeout: 8)).text
            let segments = Self.segmentURLs(from: media, base: mediaURL)
            guard !segments.isEmpty else {
                return ProbeResult(siteKey: site.key, tier: .t2, ok: false,
                                   failureClass: "play", message: "媒体清单里没有分片")
            }
            // 4) 抽样分片：最多 3 个、成功 2 个即通过、总下载 ≤512KB。
            var bytes = 0
            var elapsed = 0.0
            var successes = 0
            for segment in segments.prefix(3) {
                let sample = try? await fetchRange(segment, bytes: 64 * 1024, timeout: 8)
                guard let sample, sample.bytes > 1024 else { continue }
                bytes += sample.bytes
                elapsed += sample.elapsed
                successes += 1
                if successes >= 2 || bytes >= 512 * 1024 { break }
            }
            guard successes >= 2, elapsed > 0 else {
                return ProbeResult(siteKey: site.key, tier: .t2, ok: false,
                                   failureClass: "play", message: "分片抽样未通过（成功 \(successes)/2）")
            }
            let kbps = Double(bytes) / 1024.0 / elapsed
            return ProbeResult(siteKey: site.key, tier: .t2, ok: true,
                               latencyMs: Int(Date().timeIntervalSince(started) * 1000),
                               throughputKBps: kbps, itemCount: segments.count)
        } catch {
            return ProbeResult(siteKey: site.key, tier: .t2, ok: false,
                               failureClass: (error as? RRVideoError)?.failureClass ?? "play",
                               message: error.localizedDescription)
        }
    }

    // MARK: - 内部

    private struct RangeResult {
        var text: String
        var bytes: Int
        var elapsed: Double
    }

    private func fetchRange(_ urlString: String, bytes: Int, timeout: TimeInterval) async throws -> RangeResult {
        let started = Date()
        let result = try await network.send("GET", urlString: urlString,
                                            headers: ["Range": "bytes=0-\(bytes)"],
                                            timeout: timeout)
        let elapsed = max(0.001, Date().timeIntervalSince(started))
        return RangeResult(text: result.text, bytes: result.data.count, elapsed: elapsed)
    }

    /// 从 master 里取出第一路媒体清单地址（相对路径按 master 地址解析）。
    static func mediaPlaylistURL(from master: String, base: String) -> String? {
        let lines = master.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            guard line.contains("#EXT-X-STREAM-INF") else { continue }
            guard index + 1 < lines.count else { continue }
            let next = lines[index + 1].trimmingCharacters(in: .whitespaces)
            guard !next.isEmpty, !next.hasPrefix("#") else { continue }
            return ConfigParser.resolveAPI(next, baseURL: base)
        }
        return master.contains("#EXTINF") ? base : nil
    }

    /// 从媒体清单里取出分片地址。
    static func segmentURLs(from media: String, base: String) -> [String] {
        let lines = media.components(separatedBy: .newlines)
        var urls: [String] = []
        for (index, line) in lines.enumerated() {
            guard line.hasPrefix("#EXTINF") else { continue }
            guard index + 1 < lines.count else { continue }
            let next = lines[index + 1].trimmingCharacters(in: .whitespaces)
            guard !next.isEmpty, !next.hasPrefix("#") else { continue }
            urls.append(ConfigParser.resolveAPI(next, baseURL: base))
        }
        return urls
    }
}

/// 把 `vod_play_url` 拆成线路与集（探测用）。直接复用 `PlayListParser.parseGroups`。
enum CMSParserGroups {
    static func groups(from playFrom: String, playURL: String) -> [PlayGroup] {
        PlayListParser.parseGroups(from: playFrom, playURL: playURL)
    }
}
