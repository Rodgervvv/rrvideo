import Foundation

/// 播放地址解析探针（S2）。
///
/// 背景（2026-11-30 真机）：一台 iPhone 上「任何视频都播不出来」，另一台同源同片正常。
/// 定位结论：非凡资源（ffzy）这类源的播放页**只给页面相对路径**
/// `const url = "/20261117/45761_3bcc8997/index.m3u8?sign=…"`，
/// 旧正则 `(?:https?:)?//…` 一条都匹配不上 → 必然抛 noPlayableURL → 该源全部视频不可播。
///
/// 本探针锁住四条契约：
///   1) 页面相对路径（带引号 / 裸路径）按分享页 origin 补成绝对地址
///   2) 绝对地址、协议相对地址、`/` 开头路径长期共存时仍优先取 .m3u8
///   3) 页面没有任何媒体地址 → nil（不能瞎猜）
///   4) 目录形式的相对路径（`../` / 子目录）也按 URL 语义解析
///
/// 不联网、不需要模拟器。改 PlaybackResolver / SourceService 后必跑。

/// 与 PlaybackResolver.extractMediaURL 同源实现（保持逐字一致，改那边要同步改这里）。
func extractMediaURL(from source: String, baseURL: URL) -> URL? {
    let normalized = source
        .replacingOccurrences(of: "\\/", with: "/")
        .replacingOccurrences(of: "\\u0026", with: "&")
        .replacingOccurrences(of: "&amp;", with: "&")
    let absolutePattern = #"(?:https?:)?//[^\s"'<>]+"#
    let relativePattern = #""/[^\s"'<>]+?(?:\.m3u8|\.mp4)[^\s"'<>]*""#
    var candidates: [String] = []
    func collect(pattern: String) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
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
    if let regex = try? NSRegularExpression(pattern: #"(?<![:/])\/[^\s"'<>]+\.(?:m3u8|mp4)[^\s"'<>]*"#, options: [.caseInsensitive]) {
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

@main
struct PlaybackResolveProbe {
    static var failures = 0

    static func check(_ name: String, _ got: URL?, expect: String) {
        let actual = got?.absoluteString ?? "nil"
        if actual == expect {
            print("  PASS \(name)")
        } else {
            print("  FAIL \(name)\n        期望: \(expect)\n        实得: \(actual)")
            failures += 1
        }
    }

    static func main() {
        // ── 1. ffzy 分享页真实样本（2026-11-30 从 super.ffzy-online6.com 抓的真页面）──
        let ffzy = """
        <head><title>新影子姐妹2026第1集</title></head>
        <script>
                const vid = "3bcc8997df233ab581f30dd65f14698c";
                const url = "/20261117/45761_3bcc8997/index.m3u8?sign=359e1546f7b213bb8e210ab1bad34745";
                const pic = "/20261117/45761_3bcc8997/1.jpg";
        </script>
        """
        check("ffzy 分享页页面相对路径",
              extractMediaURL(from: ffzy,
                              baseURL: URL(string: "https://super.ffzy-online6.com/share/3bcc8997df233ab581f30dd65f14698c")!),
              expect: "https://super.ffzy-online6.com/20261117/45761_3bcc8997/index.m3u8?sign=359e1546f7b213bb8e210ab1bad34745")

        // ── 2. 绝对地址（老路径不能被破坏）──
        check("绝对地址",
              extractMediaURL(from: "var u='https://cdn.example.com/a/b.m3u8?x=1';",
                              baseURL: URL(string: "https://page.example.com/x")!),
              expect: "https://cdn.example.com/a/b.m3u8?x=1")

        // ── 3. 协议相对地址 ──
        check("协议相对地址",
              extractMediaURL(from: "<script>src=\"//cdn.example.com/v.m3u8\"</script>",
                              baseURL: URL(string: "https://page.example.com/x")!),
              expect: "https://cdn.example.com/v.m3u8")

        // ── 4. 裸相对路径（无引号，脚本拼接）──
        check("裸相对路径",
              extractMediaURL(from: "url: /videos/x/y.mp4?token=abc, nope",
                              baseURL: URL(string: "https://page.example.com/dir/")!),
              expect: "https://page.example.com/videos/x/y.mp4?token=abc")

        // ── 5. 绝对 m3u8 与相对 mp4 共存时优先 HLS ──
        check("同时存在时优先 m3u8",
              extractMediaURL(from: "a='/a/x.mp4'; b='/a/y.m3u8';",
                              baseURL: URL(string: "https://page.example.com/")!),
              expect: "https://page.example.com/a/y.m3u8")

        // ── 6. 没有地址不能瞎猜 ──
        check("无地址返回 nil",
              extractMediaURL(from: "<html><body>hello</body></html>",
                              baseURL: URL(string: "https://a.com/")!),
              expect: "nil")

        // ── 7. 页面给了 HTML 转义 / JSON 转义后的地址 ──
        check("JSON 转义 + &amp; 还原",
              extractMediaURL(from: "{\"play\":\"https:\\/\\/cdn.example.com\\/v.m3u8?a=1&amp;b=2\"}",
                              baseURL: URL(string: "https://page.example.com/")!),
              expect: "https://cdn.example.com/v.m3u8?a=1&b=2")

        // ── 8. 相对路径带上一级目录语义 ──
        check("子目录相对路径按 URL 语义解析",
              extractMediaURL(from: "src='/hls/2026/index.m3u8'",
                              baseURL: URL(string: "https://page.example.com/share/abc")!),
              expect: "https://page.example.com/hls/2026/index.m3u8")

        print(failures == 0 ? "\nALL PASS" : "\nFAILURES=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}
