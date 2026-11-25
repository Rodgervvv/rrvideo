import Foundation

func mediaPlaylist(prefix: String, total: Int, adRange: ClosedRange<Int>?, adComment: String? = nil, adPath: String? = nil) -> String {
    var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:6", "#EXT-X-MEDIA-SEQUENCE:0"]
    for i in 0..<total {
        let isAd = adRange?.contains(i) ?? false
        // 真实的广告注入是「成对 DISC」：广告块前开一条、正片恢复处再关一条
        if isAd, i == adRange?.lowerBound { lines.append("#EXT-X-DISCONTINUITY") }
        if !isAd, let r = adRange, i == r.upperBound + 1 { lines.append("#EXT-X-DISCONTINUITY") }
        if isAd, let c = adComment, i == adRange?.lowerBound { lines.append(c) }
        lines.append("#EXTINF:3.200,")
        if isAd, let p = adPath {
            lines.append("\(p)seg\(i).ts")
        } else if isAd {
            lines.append("/video/adjump/time/seg\(i).ts")
        } else {
            lines.append("\(prefix)\(String(format: "%032x", i)).ts")
        }
    }
    lines.append("#EXT-X-ENDLIST")
    return lines.joined(separator: "\n")
}

var failures = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    if cond { print("  ✅ \(name)") } else { print("  ❌ \(name) \(detail())"); failures += 1 }
}

print("== R1 明文标记（ppvod）==")
let r1 = AdFilter.filter(mediaPlaylist(prefix: "https://cdn.a.com/v/", total: 40, adRange: 18...19,
                                       adComment: "# ppvod-ad-injected v1"), baseUrl: "https://cdn.a.com/v/index.m3u8")
check("changed", r1.changed, "aborted=\(r1.abortReason)")
check("剔除 2 段", r1.removedSegments == 2, "实际 \(r1.removedSegments)")
check("reason=marker", r1.ads.first?.reason == "marker", r1.ads.first?.reason ?? "-")
check("区间落在 57.6s", abs((r1.ads.first?.startSeconds ?? 0) - 57.6) < 0.01, "\(r1.ads.first?.startSeconds ?? -1)")

print("== R2 广告路径（adjump，无注释）==")
let r2 = AdFilter.filter(mediaPlaylist(prefix: "https://cdn.b.com/v/", total: 40, adRange: 30...32), baseUrl: "https://cdn.b.com/v/index.m3u8")
check("changed", r2.changed, "aborted=\(r2.abortReason)")
check("剔除 3 段", r2.removedSegments == 3, "实际 \(r2.removedSegments)")
check("reason=ad-path", r2.ads.first?.reason == "ad-path", r2.ads.first?.reason ?? "-")

print("== 静默型（同目录 hash 命名，无标记）==")
let r3 = AdFilter.filter(mediaPlaylist(prefix: "https://cdn.c.com/", total: 60, adRange: 50...54), baseUrl: "https://cdn.c.com/index.m3u8")
check("changed", r3.changed, "aborted=\(r3.abortReason)")
check("剔除 5 段", r3.removedSegments == 5, "实际 \(r3.removedSegments)")

print("== 封装伪影（每 5 段一个 DISC）==")
var artifact = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:6"]
for i in 0..<300 {
    if i % 5 == 0 { artifact.append("#EXT-X-DISCONTINUITY") }
    artifact.append("#EXTINF:4.000,")
    artifact.append("/h/\(i).ts")
}
artifact.append("#EXT-X-ENDLIST")
let r4 = AdFilter.filter(artifact.joined(separator: "\n"), baseUrl: "https://cdn.d.com/h/index.m3u8")
check("aborted=packaging", r4.aborted && r4.abortReason == "packaging", "aborted=\(r4.aborted) \(r4.abortReason)")
check("未删任何段", r4.removedSegments == 0)

print("== 干净清单（无 DISC）==")
let r5 = AdFilter.filter(mediaPlaylist(prefix: "https://cdn.e.com/v/", total: 40, adRange: nil), baseUrl: "https://cdn.e.com/v/index.m3u8")
check("changed=false", !r5.changed, "\(r5.summary)")
check("totalSegments=40", r5.totalSegments == 40, "\(r5.totalSegments)")

print("== 主清单 ==")
let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=2400000\nhigh.m3u8"
let r6 = AdFilter.filter(master, baseUrl: "https://cdn.f.com/index.m3u8")
check("aborted=master", r6.aborted && r6.abortReason == "master")
check("firstVariant=high", AdFilter.firstVariant(master) == "high.m3u8", AdFilter.firstVariant(master))

print("== BYTERANGE 闸门 ==")
let br = "#EXTM3U\n#EXT-X-VERSION:4\n#EXTINF:3.0,\n#EXT-X-BYTERANGE:1000@0\na.ts\n#EXTINF:3.0,\n#EXT-X-BYTERANGE:1000@1000\na.ts\n#EXT-X-ENDLIST"
let r7 = AdFilter.filter(br, baseUrl: "https://cdn.g.com/a.m3u8")
check("aborted=byterange", r7.aborted && r7.abortReason == "byterange")

print("== URI 解析 ==")
check("相对", AdFilter.resolveUri("seg.ts", base: "https://h.com/a/b/index.m3u8") == "https://h.com/a/b/seg.ts")
check("根相对", AdFilter.resolveUri("/x/seg.ts", base: "https://h.com/a/b/index.m3u8") == "https://h.com/x/seg.ts")
check("协议相对", AdFilter.resolveUri("//cdn.h.com/seg.ts", base: "https://h.com/a/index.m3u8") == "https://cdn.h.com/seg.ts")
check("带 query", AdFilter.resolveUri("seg.ts", base: "https://h.com/a/index.m3u8?token=1") == "https://h.com/a/seg.ts")
check("looksHls", AdFilter.looksHls("https://h.com/x/index.m3u8?a=1"))

print("== 重建文本保留恰好一条 DISC ==")
let rebuilt = r1.text
let discCount = rebuilt.components(separatedBy: "\n").filter { $0.contains("#EXT-X-DISCONTINUITY") }.count
check("DISC 数量 == 1", discCount == 1, "实际 \(discCount)")
check("ENDLIST 保留", rebuilt.contains("#EXT-X-ENDLIST"))
check("EXTINF 数量 38", rebuilt.components(separatedBy: "\n").filter { $0.hasPrefix("#EXTINF") }.count == 38)

print(failures == 0 ? "\n全部通过" : "\n失败 \(failures) 项")
exit(failures == 0 ? 0 : 1)
