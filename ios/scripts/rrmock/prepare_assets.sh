#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "缺少 ffmpeg，无法生成本地 HLS 分片" >&2
  exit 1
fi

mkdir -p posters
cat > /tmp/rrvideo_mock_posters.swift <<'SWIFT'
import AppKit

let labels: [(String, String)] = [
    ("101", "电影·壹"), ("102", "电影·贰"), ("103", "电影·叁"),
    ("601", "动作片·壹"), ("602", "动作片·贰"), ("603", "动作片·叁"),
    ("604", "动作片·肆"), ("605", "动作片·伍"), ("606", "动作片·陆"),
    ("701", "喜剧片·壹"), ("702", "喜剧片·贰"), ("703", "喜剧片·叁"),
    ("704", "喜剧片·肆"), ("705", "喜剧片·伍"), ("706", "喜剧片·陆"),
    ("801", "科幻片·壹"), ("802", "科幻片·贰"), ("803", "科幻片·叁"),
    ("804", "科幻片·肆"), ("805", "科幻片·伍"), ("806", "科幻片·陆"),
    ("201", "剧集·壹"), ("202", "剧集·贰"), ("203", "剧集·叁"),
    ("204", "剧集·肆"), ("205", "剧集·伍"),
    ("901", "国产剧·壹"), ("902", "国产剧·贰"), ("903", "国产剧·叁"), ("904", "国产剧·肆"),
    ("1001", "日韩剧·壹"), ("1002", "日韩剧·贰"), ("1003", "日韩剧·叁"), ("1004", "日韩剧·肆"),
    ("301", "动漫·壹"), ("302", "动漫·贰"), ("303", "动漫·叁"),
    ("1101", "国漫·壹"), ("1102", "国漫·贰"), ("1103", "国漫·叁"), ("1104", "国漫·肆"),
    ("401", "综艺·壹"), ("402", "综艺·贰"), ("403", "综艺·叁"),
    ("1201", "大陆综艺·壹"), ("1202", "大陆综艺·贰"), ("1203", "大陆综艺·叁"),
]
let home = (1...14).map { (String(format: "h%02d", $0), String(format: "首页新片·%02d", $0)) }
let all = labels + home
let palette: [(CGFloat, CGFloat, CGFloat)] = [
    (0.15, 0.17, 0.29), (0.29, 0.13, 0.17), (0.09, 0.23, 0.20),
    (0.23, 0.16, 0.29), (0.27, 0.21, 0.10), (0.12, 0.20, 0.27),
]
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let segment = NSSize(width: 600, height: 900)
let titleAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 30, weight: .bold),
    .foregroundColor: NSColor.white,
]
let subAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 18, weight: .medium),
    .foregroundColor: NSColor(white: 1, alpha: 0.65),
]
for (index, item) in all.enumerated() {
    let size = segment
    let image = NSImage(size: size)
    image.lockFocus()
    if let context = NSGraphicsContext.current {
        context.imageInterpolation = .high
        context.cgContext.translateBy(x: 0, y: 900)
        context.cgContext.scaleBy(x: 1, y: -1)
    }
    let base = palette[index % palette.count]
    let gradient = NSGradient(colors: [
        NSColor(red: base.0, green: base.1, blue: base.2, alpha: 1),
        NSColor(red: min(1, base.0 + 0.18), green: min(1, base.1 + 0.18),
                blue: min(1, base.2 + 0.18), alpha: 1),
    ])!
    gradient.draw(in: NSRect(origin: .zero, size: size), angle: 90)
    (item.1 as NSString).draw(at: NSPoint(x: 40, y: 370), withAttributes: titleAttributes)
    ("LOCAL MOCK" as NSString).draw(at: NSPoint(x: 40, y: 300), withAttributes: subAttributes)
    image.unlockFocus()
    guard let tiff = image.tiffRepresentation,
          let source = NSBitmapImageRep(data: tiff),
          let target = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 450,
                                       bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
        fatalError("位图创建失败")
    }
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: target)!
    NSGraphicsContext.current = context
    context.cgContext.interpolationQuality = .high
    context.cgContext.translateBy(x: 0, y: 450)
    context.cgContext.scaleBy(x: 1, y: -1)
    source.draw(in: NSRect(x: 0, y: 0, width: 300, height: 450))
    NSGraphicsContext.restoreGraphicsState()
    guard let png = target.representation(using: .png, properties: [:]) else {
        fatalError("PNG 编码失败")
    }
    try png.write(to: output.appendingPathComponent(item.0 + ".png"))
}
print("posters: \(all.count)")
SWIFT
swift /tmp/rrvideo_mock_posters.swift "$PWD/posters"

mkdir -p media
ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "color=c=0x101828:s=640x360:r=24:d=24" \
  -c:v libx264 -pix_fmt yuv420p -g 48 -keyint_min 48 -sc_threshold 0 \
  -f hls -hls_time 10 -hls_playlist_type vod \
  -hls_segment_filename 'media/seg%d.ts' media/index.m3u8

echo "media: $(find media -type f | wc -l | tr -d ' ') files"
