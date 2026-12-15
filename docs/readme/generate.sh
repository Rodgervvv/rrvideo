#!/usr/bin/env bash
set -euo pipefail

# Build the README showcase from fixed, real film artwork.
# Artwork is downloaded into a temporary directory and is never committed.

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$ROOT/docs/readme/showcase.jpg"
LOGO="$ROOT/ios/RRVideo/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/rrvideo-readme.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fetch() {
  local url="$1"
  local name="$2"
  curl --fail --location --silent --show-error \
    --retry 3 --retry-all-errors --connect-timeout 10 --max-time 45 \
    "$url" -o "$TMP/$name"
}

# Keep the examples recognisable while avoiding any implication that these
# titles are bundled with the app. Attribution is included in the README.
fetch "https://image.tmdb.org/t/p/w500/jc45pxTMTuOlBilSItOejMAMH34.jpg" "inception-poster.jpg"
fetch "https://image.tmdb.org/t/p/w1280/10gAiH8Cs8FpimMJhZTLMy829p6.jpg" "inception-backdrop.jpg"
fetch "https://image.tmdb.org/t/p/w500/aAdnwqwkKX5PPcr8EdtaiA8AZVl.jpg" "shawshank-poster.jpg"
fetch "https://image.tmdb.org/t/p/w500/spQm5r317XPNHK1941ChWmqzkZs.jpg" "interstellar-poster.jpg"
fetch "https://image.tmdb.org/t/p/w500/aYKyogZGZmrdn5QdEzPvViBkkVZ.jpg" "dune2-poster.jpg"
fetch "https://image.tmdb.org/t/p/w500/rsIPinYsOSzTMQgy1cRZwzuMUzs.jpg" "oppenheimer-poster.jpg"

test -f "$LOGO" || {
  echo "缺少 App 图标：$LOGO" >&2
  exit 1
}

cat > "$TMP/render.swift" <<'SWIFT'
import AppKit

let args = CommandLine.arguments
guard args.count == 4 else {
    fputs("usage: render.swift ASSET_DIR APP_ICON OUTPUT\n", stderr)
    exit(2)
}

let assetDir = URL(fileURLWithPath: args[1])
let logoURL = URL(fileURLWithPath: args[2])
let outputURL = URL(fileURLWithPath: args[3])
let canvas = NSSize(width: 2400, height: 1350)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

let background = color(0x08090C)
let backgroundLift = color(0x141014)
let surface = color(0x1C1C1E)
let raised = color(0x2C2C2E)
let text = color(0xEDEDF2)
let secondary = color(0x9A9AA5)
let tertiary = color(0x63636E)
let accent = color(0xFF6A00)
let gold = color(0xFFB400)
let line = color(0xFFFFFF, 0.10)

func font(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: weight)
}

func roundedPath(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func fill(_ rect: NSRect, radius: CGFloat, color: NSColor) {
    color.setFill()
    roundedPath(rect, radius: radius).fill()
}

func stroke(_ rect: NSRect, radius: CGFloat, color: NSColor, width: CGFloat = 1) {
    color.setStroke()
    let path = roundedPath(rect, radius: radius)
    path.lineWidth = width
    path.stroke()
}

func drawText(
    _ string: String,
    in rect: NSRect,
    size: CGFloat,
    weight: NSFont.Weight = .regular,
    color: NSColor = text,
    alignment: NSTextAlignment = .left,
    lineHeight: CGFloat? = nil,
    tracking: CGFloat = 0
) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byTruncatingTail
    if let lineHeight {
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
    }
    var attrs: [NSAttributedString.Key: Any] = [
        .font: font(size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: paragraph,
        .kern: tracking,
    ]
    if let lineHeight {
        attrs[.baselineOffset] = (lineHeight - font(size, weight: weight).ascender
            + font(size, weight: weight).descender) / 2
    }
    (string as NSString).draw(
        with: rect,
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: attrs
    )
}

func drawWrappedText(
    _ string: String,
    in rect: NSRect,
    size: CGFloat,
    weight: NSFont.Weight = .regular,
    color: NSColor = text,
    alignment: NSTextAlignment = .left,
    lineHeight: CGFloat? = nil,
    tracking: CGFloat = 0
) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byWordWrapping
    if let lineHeight {
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
    }
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font(size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: paragraph,
        .kern: tracking,
    ]
    (string as NSString).draw(
        with: rect,
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: attrs
    )
}

func pointText(
    _ string: String,
    at point: NSPoint,
    size: CGFloat,
    weight: NSFont.Weight = .regular,
    color: NSColor = text,
    tracking: CGFloat = 0
) {
    (string as NSString).draw(
        at: point,
        withAttributes: [
            .font: font(size, weight: weight),
            .foregroundColor: color,
            .kern: tracking,
        ]
    )
}

func drawAspectFill(_ image: NSImage, in rect: NSRect, radius: CGFloat) {
    let imageSize = image.size
    guard imageSize.width > 0, imageSize.height > 0 else { return }
    let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
    let source = NSRect(
        x: (imageSize.width - rect.width / scale) / 2,
        y: (imageSize.height - rect.height / scale) / 2,
        width: rect.width / scale,
        height: rect.height / scale
    )
    NSGraphicsContext.saveGraphicsState()
    roundedPath(rect, radius: radius).addClip()
    NSGraphicsContext.current?.imageInterpolation = .high
    NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: rect.midY)
    NSGraphicsContext.current?.cgContext.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: -rect.midY)
    image.draw(in: rect, from: source, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
}

func drawAspectFill(_ image: NSImage, in rect: NSRect) {
    let imageSize = image.size
    guard imageSize.width > 0, imageSize.height > 0 else { return }
    let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
    let source = NSRect(
        x: (imageSize.width - rect.width / scale) / 2,
        y: (imageSize.height - rect.height / scale) / 2,
        width: rect.width / scale,
        height: rect.height / scale
    )
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: rect).addClip()
    NSGraphicsContext.current?.imageInterpolation = .high
    NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: rect.midY)
    NSGraphicsContext.current?.cgContext.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: -rect.midY)
    image.draw(in: rect, from: source, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
}

func symbol(_ name: String, size: CGFloat, color: NSColor, in rect: NSRect) {
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
        return
    }
    image.isTemplate = true
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
    let configured = image.withSymbolConfiguration(config) ?? image
    configured.isTemplate = true
    color.set()
    let tinted = configured.tinted(with: color)
    tinted.draw(in: rect)
}

func statusTextCenterY(_ rect: NSRect, font fontPointSize: CGFloat,
                       weight: NSFont.Weight) -> CGFloat {
    rect.midY - font(fontPointSize, weight: weight).capHeight / 2
}

extension NSImage {
    func tinted(with color: NSColor) -> NSImage {
        let result = NSImage(size: size)
        result.lockFocus()
        color.set()
        NSRect(origin: .zero, size: size).fill(using: .sourceOver)
        draw(at: .zero, from: NSRect(origin: .zero, size: size), operation: .destinationIn, fraction: 1)
        result.unlockFocus()
        return result
    }
}

func drawStatusBar(in screen: NSRect) {
    pointText("9:41", at: NSPoint(x: screen.minX + 32, y: screen.minY + 24),
              size: 16, weight: .semibold, color: .white)
    for (index, name) in ["cellularbars", "wifi", "battery.100"].enumerated() {
        symbol(name, size: 15, color: .white,
               in: NSRect(x: screen.maxX - 98 + CGFloat(index) * 26,
                          y: screen.minY + 22, width: 20, height: 20))
    }
}

func drawTabBar(in screen: NSRect) {
    let tab = NSRect(x: screen.minX + 14, y: screen.maxY - 84,
                     width: screen.width - 28, height: 64)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.42)
    shadow.shadowBlurRadius = 20
    shadow.shadowOffset = NSSize(width: 0, height: 6)
    shadow.set()
    fill(tab, radius: 30, color: color(0x121317, 0.95))
    NSGraphicsContext.restoreGraphicsState()
    stroke(tab, radius: 30, color: line, width: 1)

    let items: [(String, String, Bool)] = [
        ("film.fill", "影视", true),
        ("person.crop.circle", "我的", false),
        ("gearshape.fill", "设置", false),
    ]
    let column = tab.width / CGFloat(items.count)
    for (index, item) in items.enumerated() {
        let centerX = tab.minX + column * (CGFloat(index) + 0.5)
        symbol(item.0, size: 18, color: item.2 ? accent : secondary,
               in: NSRect(x: centerX - 12, y: tab.minY + 10, width: 24, height: 24))
        drawText(item.1, in: NSRect(x: centerX - 30, y: tab.minY + 36, width: 60, height: 18),
                 size: 11, weight: item.2 ? .semibold : .regular,
                 color: item.2 ? accent : secondary, alignment: .center)
    }
}

func drawPortraitPhone(_ rect: NSRect, label: String, caption: String, drawScreen: (NSRect) -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.72)
    shadow.shadowBlurRadius = 34
    shadow.shadowOffset = NSSize(width: 0, height: 16)
    shadow.set()
    fill(rect, radius: 58, color: color(0x040507))
    NSGraphicsContext.restoreGraphicsState()
    stroke(rect, radius: 58, color: color(0xFFFFFF, 0.18), width: 1.5)

    let screen = rect.insetBy(dx: 12, dy: 12)
    fill(screen, radius: 47, color: color(0x050506))
    NSGraphicsContext.saveGraphicsState()
    roundedPath(screen, radius: 47).addClip()
    drawScreen(screen)
    NSGraphicsContext.restoreGraphicsState()

    let island = NSRect(x: screen.midX - 52, y: screen.minY + 12, width: 104, height: 30)
    fill(island, radius: 15, color: color(0x010101))

    drawText(label, in: NSRect(x: rect.minX, y: rect.minY - 54, width: rect.width, height: 26),
             size: 17, weight: .semibold, color: text, alignment: .center, tracking: 0.2)
    drawText(caption, in: NSRect(x: rect.minX - 12, y: rect.minY - 27, width: rect.width + 24, height: 22),
             size: 12, weight: .regular, color: secondary, alignment: .center)
}

func drawLandscapePhone(_ rect: NSRect, label: String, caption: String, drawScreen: (NSRect) -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.72)
    shadow.shadowBlurRadius = 34
    shadow.shadowOffset = NSSize(width: 0, height: 16)
    shadow.set()
    fill(rect, radius: 70, color: color(0x040507))
    NSGraphicsContext.restoreGraphicsState()
    stroke(rect, radius: 70, color: color(0xFFFFFF, 0.18), width: 1.5)

    let screen = rect.insetBy(dx: 10, dy: 10)
    fill(screen, radius: 62, color: color(0x050506))
    NSGraphicsContext.saveGraphicsState()
    roundedPath(screen, radius: 62).addClip()
    drawScreen(screen)
    NSGraphicsContext.restoreGraphicsState()

    // In landscape the physical Dynamic Island rotates with the phone, so it
    // becomes a vertical capsule along the leading edge, not a horizontal pill.
    let island = NSRect(x: screen.minX + 17, y: screen.midY - 47,
                        width: 31, height: 94)
    fill(island, radius: 15.5, color: color(0x010101))
    let camera = NSRect(x: island.midX - 5, y: island.maxY - 18,
                        width: 10, height: 10)
    fill(camera, radius: 5, color: color(0x12151C))

    drawText(label, in: NSRect(x: rect.minX, y: rect.minY - 52, width: rect.width, height: 26),
             size: 17, weight: .semibold, color: text, alignment: .center, tracking: 0.2)
    drawText(caption, in: NSRect(x: rect.minX - 12, y: rect.minY - 25, width: rect.width + 24, height: 22),
             size: 12, weight: .regular, color: secondary, alignment: .center)
}

func distributeFooter(_ string: String, x: CGFloat, y: CGFloat, width: CGFloat) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font(10.5, weight: .regular),
        .foregroundColor: secondary,
    ]
    let textWidth = (string as NSString).size(withAttributes: attrs).width
    (string as NSString).draw(
        at: NSPoint(x: x + width - textWidth, y: y),
        withAttributes: attrs
    )
}

let backdrop = NSImage(contentsOf: assetDir.appendingPathComponent("inception-backdrop.jpg"))!
let inception = NSImage(contentsOf: assetDir.appendingPathComponent("inception-poster.jpg"))!
let shawshank = NSImage(contentsOf: assetDir.appendingPathComponent("shawshank-poster.jpg"))!
let interstellar = NSImage(contentsOf: assetDir.appendingPathComponent("interstellar-poster.jpg"))!
let dune = NSImage(contentsOf: assetDir.appendingPathComponent("dune2-poster.jpg"))!
let oppenheimer = NSImage(contentsOf: assetDir.appendingPathComponent("oppenheimer-poster.jpg"))!

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvas.width),
    pixelsHigh: Int(canvas.height),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
let rendered = NSImage(size: canvas, flipped: true) { _ in
    NSGradient(colors: [background, backgroundLift])!.draw(in: NSRect(origin: .zero, size: canvas), angle: 12)

    let glow = NSGradient(colors: [
        accent.withAlphaComponent(0.18),
        accent.withAlphaComponent(0.03),
        .clear,
    ])!
    NSGraphicsContext.saveGraphicsState()
    let glowPath = NSBezierPath(ovalIn: NSRect(x: 520, y: 100, width: 1420, height: 1080))
    glowPath.addClip()
    glow.draw(in: glowPath.bounds, angle: 90)
    NSGraphicsContext.restoreGraphicsState()

    let iconRect = NSRect(x: 118, y: 65, width: 42, height: 42)
    NSGraphicsContext.saveGraphicsState()
    roundedPath(iconRect, radius: 10).addClip()
    NSImage(contentsOf: logoURL)!.draw(in: iconRect)
    NSGraphicsContext.restoreGraphicsState()
    pointText("RR影视", at: NSPoint(x: iconRect.maxX + 12, y: iconRect.minY + 9),
              size: 21, weight: .bold, color: text, tracking: 0.2)
    pointText("IOS  /  PORTFOLIO EDITION", at: NSPoint(x: iconRect.maxX + 114, y: iconRect.minY + 14),
              size: 11, weight: .semibold, color: secondary, tracking: 1.2)

    let version = "3.0.7  ·  BUILD 12"
    let versionWidth = (version as NSString).size(withAttributes: [.font: font(11, weight: .semibold)]).width
    pointText(version, at: NSPoint(x: canvas.width - 118 - versionWidth, y: 78),
              size: 11, weight: .semibold, color: secondary, tracking: 1.1)

    pointText("RRVIDEO / A NATIVE IPHONE PLAYER", at: NSPoint(x: 118, y: 140),
              size: 11, weight: .bold, color: accent, tracking: 1.8)
    drawText("你的片源，自己的片库。", in: NSRect(x: 118, y: 171, width: 780, height: 58),
             size: 38, weight: .bold, color: text, tracking: -0.5)
    drawText("YOUR SOURCES. YOUR LIBRARY. A NATIVE PLAYER FOR IPHONE.",
             in: NSRect(x: 120, y: 230, width: 980, height: 24),
             size: 12, weight: .semibold, color: secondary, tracking: 1.5)

    let note = NSRect(x: 1340, y: 145, width: 942, height: 94)
    fill(note, radius: 15, color: color(0xFFFFFF, 0.045))
    stroke(note, radius: 15, color: line)
    pointText("DESIGNED FOR IPHONE", at: NSPoint(x: note.minX + 22, y: note.minY + 19),
              size: 10, weight: .bold, color: accent, tracking: 1.5)
    drawWrappedText(
        "Browse a catalogue, resolve a title across your sources, then play it in AVPlayer or VLC.",
        in: NSRect(x: note.minX + 22, y: note.minY + 42, width: note.width - 44, height: 38),
        size: 14, weight: .medium, color: text, lineHeight: 19
    )

    // Keep device bodies at the real 430 x 932 pt iPhone aspect ratio:
    // portrait ≈ 0.461:1, landscape ≈ 2.167:1.
    let phone1 = NSRect(x: 112, y: 296, width: 402, height: 870)
    let phone2 = NSRect(x: 568, y: 296, width: 402, height: 870)
    let phone3 = NSRect(x: 1180, y: 560, width: 1040, height: 480)

    drawPortraitPhone(phone1, label: "01  /  精选海报墙", caption: "设置中开启「新版首页」后使用") { screen in
    NSGradient(colors: [color(0x131216), color(0x050506)])!.draw(in: screen, angle: 90)
    drawStatusBar(in: screen)
    drawText("发现", in: NSRect(x: screen.minX, y: screen.minY + 62, width: screen.width, height: 28),
             size: 18, weight: .semibold, color: text, alignment: .center)
    symbol("sparkles", size: 17, color: text,
           in: NSRect(x: screen.maxX - 58, y: screen.minY + 65, width: 22, height: 22))
    symbol("magnifyingglass", size: 17, color: text,
           in: NSRect(x: screen.maxX - 29, y: screen.minY + 65, width: 22, height: 22))

    let hero = NSRect(x: screen.minX + 18, y: screen.minY + 112,
                      width: screen.width - 36, height: 145)
    fill(hero, radius: 14, color: surface)
    drawAspectFill(inception, in: NSRect(x: hero.minX + 10, y: hero.minY + 10,
                                        width: 83, height: 125), radius: 9)
    let badge = NSRect(x: hero.minX + 105, y: hero.minY + 23, width: 69, height: 20)
    fill(badge, radius: 10, color: accent.withAlphaComponent(0.16))
    drawText("编辑精选", in: NSRect(x: badge.minX, y: badge.minY + 3, width: badge.width, height: 16),
             size: 10, weight: .bold, color: accent, alignment: .center)
    drawText("盗梦空间", in: NSRect(x: hero.minX + 105, y: hero.minY + 51,
                                    width: hero.width - 122, height: 28),
             size: 21, weight: .heavy, color: text)
    drawText("豆瓣 9.3   ·   2010 · 美国 · 科幻", in: NSRect(x: hero.minX + 105, y: hero.minY + 82,
                                                         width: hero.width - 120, height: 18),
             size: 10.5, weight: .medium, color: gold)
    drawText("在片源中查找 →", in: NSRect(x: hero.minX + 105, y: hero.minY + 108,
                                       width: hero.width - 120, height: 18),
             size: 10.5, weight: .semibold, color: accent)

    drawText("一周口碑榜", in: NSRect(x: screen.minX + 18, y: screen.minY + 279,
                                      width: 190, height: 26),
             size: 17, weight: .bold, color: text)
    drawText("豆瓣 · 本周十佳", in: NSRect(x: screen.minX + 18, y: screen.minY + 302,
                                        width: 190, height: 18),
             size: 10.5, weight: .regular, color: tertiary)
    drawText("查看全部  ›", in: NSRect(x: screen.maxX - 102, y: screen.minY + 282,
                                     width: 84, height: 18),
             size: 10.5, weight: .medium, color: secondary, alignment: .right)

    let posters: [(NSImage, String, String)] = [
        (shawshank, "肖申克的救赎", "9.7"),
        (interstellar, "星际穿越", "9.4"),
        (dune, "沙丘2", "8.3"),
        (oppenheimer, "奥本海默", "8.9"),
    ]
    let posterWidth: CGFloat = 80
    let posterHeight: CGFloat = 120
    let gap: CGFloat = 11
    let originX = screen.minX + 18
    for (index, item) in posters.enumerated() {
        let x = originX + CGFloat(index) * (posterWidth + gap)
        let posterRect = NSRect(x: x, y: screen.minY + 334, width: posterWidth, height: posterHeight)
        drawAspectFill(item.0, in: posterRect, radius: 10)
        let rating = NSRect(x: posterRect.maxX - 35, y: posterRect.minY + 7, width: 29, height: 17)
        fill(rating, radius: 8, color: color(0x000000, 0.68))
        drawText(item.2, in: NSRect(x: rating.minX, y: rating.minY + 2, width: rating.width, height: 13),
                 size: 9, weight: .bold, color: gold, alignment: .center)
        drawText(item.1, in: NSRect(x: x, y: posterRect.maxY + 9, width: posterWidth, height: 34),
                 size: 11, weight: .medium, color: text, lineHeight: 14)
    }
    drawText("正在热映", in: NSRect(x: screen.minX + 18, y: screen.minY + 514,
                                  width: 190, height: 26),
             size: 17, weight: .bold, color: text)
    drawText("豆瓣 · 院线新片", in: NSRect(x: screen.minX + 18, y: screen.minY + 537,
                                       width: 190, height: 18),
             size: 10.5, weight: .regular, color: tertiary)
    for (index, image) in [inception, dune, oppenheimer, interstellar, shawshank].enumerated() {
        let x = screen.minX + 18 + CGFloat(index) * 69
        drawAspectFill(image, in: NSRect(x: x, y: screen.minY + 570, width: 59, height: 88), radius: 8)
    }
    drawTabBar(in: screen)
    }

    drawPortraitPhone(phone2, label: "02  /  详情与找源", caption: "一个片名，跨多个来源寻找可播线路") { screen in
    drawAspectFill(backdrop, in: NSRect(x: screen.minX, y: screen.minY,
                                       width: screen.width, height: 366))
    NSGradient(colors: [color(0x000000, 0.18), color(0x050506, 0.96)])!
        .draw(in: NSRect(x: screen.minX, y: screen.minY + 215, width: screen.width, height: 151), angle: 90)
    drawStatusBar(in: screen)

    let back = NSRect(x: screen.minX + 18, y: screen.minY + 61, width: 38, height: 38)
    fill(back, radius: 19, color: color(0x000000, 0.32))
    stroke(back, radius: 19, color: line)
    symbol("chevron.left", size: 15, color: .white,
           in: NSRect(x: back.midX - 7, y: back.midY - 10, width: 14, height: 20))
    symbol("heart", size: 15, color: .white,
           in: NSRect(x: screen.maxX - 100, y: screen.minY + 71, width: 19, height: 19))
    symbol("ellipsis", size: 15, color: .white,
           in: NSRect(x: screen.maxX - 65, y: screen.minY + 71, width: 19, height: 19))

    drawText("盗梦空间", in: NSRect(x: screen.minX + 20, y: screen.minY + 259,
                                  width: screen.width - 40, height: 38),
             size: 30, weight: .heavy, color: .white)
    drawText("2010 · 美国 · 科幻 / 悬疑 / 冒险", in: NSRect(x: screen.minX + 20,
                                                     y: screen.minY + 298,
                                                     width: screen.width - 40, height: 22),
             size: 12, weight: .medium, color: color(0xEDEDF2, 0.78))
    let rating = NSRect(x: screen.minX + 20, y: screen.minY + 327, width: 197, height: 27)
    fill(rating, radius: 13.5, color: color(0x000000, 0.40))
    pointText("豆瓣 9.3", at: NSPoint(x: rating.minX + 13, y: rating.minY + 7),
              size: 11, weight: .bold, color: gold)
    pointText("IMDb 8.8", at: NSPoint(x: rating.minX + 101, y: rating.minY + 7),
              size: 11, weight: .bold, color: color(0xC7B27B))

    let play = NSRect(x: screen.minX + 18, y: screen.minY + 374,
                      width: screen.width - 36, height: 50)
    fill(play, radius: 15, color: accent)
    symbol("play.fill", size: 13, color: .white,
           in: NSRect(x: play.midX - 66, y: play.minY + 18, width: 16, height: 16))
    drawText("播放 · 第 01 集", in: NSRect(x: play.midX - 43, y: play.minY + 13,
                                        width: 140, height: 22),
             size: 15, weight: .bold, color: .white)

    drawText("正在查找可播放来源", in: NSRect(x: screen.minX + 20, y: screen.minY + 448,
                                        width: 280, height: 23),
             size: 15, weight: .bold, color: text)
    drawText("7 个源 · 已响应 4 个", in: NSRect(x: screen.maxX - 153, y: screen.minY + 451,
                                          width: 133, height: 18),
             size: 10.5, weight: .medium, color: secondary, alignment: .right)
    let progressTrack = NSRect(x: screen.minX + 20, y: screen.minY + 478,
                               width: screen.width - 40, height: 4)
    fill(progressTrack, radius: 2, color: raised)
    fill(NSRect(x: progressTrack.minX, y: progressTrack.minY,
                width: progressTrack.width * 0.56, height: 4),
         radius: 2, color: accent)

    let source = NSRect(x: screen.minX + 18, y: screen.minY + 500,
                        width: screen.width - 36, height: 76)
    fill(source, radius: 13, color: surface)
    let tick = NSRect(x: source.minX + 14, y: source.minY + 18, width: 38, height: 38)
    fill(tick, radius: 19, color: accent.withAlphaComponent(0.14))
    symbol("checkmark", size: 17, color: accent,
           in: NSRect(x: tick.midX - 8, y: tick.midY - 9, width: 16, height: 18))
    drawText("高清线路 · 快速响应", in: NSRect(x: tick.maxX + 12, y: source.minY + 14,
                                         width: source.width - 80, height: 20),
             size: 13, weight: .semibold, color: text)
    drawText("1080P  ·  第 01 集", in: NSRect(x: tick.maxX + 12, y: source.minY + 39,
                                          width: source.width - 80, height: 20),
             size: 10.5, weight: .medium, color: secondary)
    symbol("chevron.right", size: 11, color: tertiary,
           in: NSRect(x: source.maxX - 26, y: source.midY - 8, width: 12, height: 16))

    let source2 = NSRect(x: source.minX, y: source.minY + 85, width: source.width, height: 76)
    fill(source2, radius: 13, color: color(0x1C1C1E, 0.72))
    let tick2 = NSRect(x: source2.minX + 14, y: source2.minY + 18, width: 38, height: 38)
    fill(tick2, radius: 19, color: raised)
    symbol("bolt.fill", size: 15, color: secondary,
           in: NSRect(x: tick2.midX - 8, y: tick2.midY - 9, width: 16, height: 18))
    drawText("备用线路 · 仍可播放", in: NSRect(x: tick2.maxX + 12, y: source2.minY + 14,
                                          width: source2.width - 80, height: 20),
             size: 13, weight: .semibold, color: text)
    drawText("720P  ·  第 01 集", in: NSRect(x: tick2.maxX + 12, y: source2.minY + 39,
                                         width: source2.width - 80, height: 20),
             size: 10.5, weight: .medium, color: secondary)

    drawText("也可以手动选源", in: NSRect(x: screen.minX + 20, y: source2.maxY + 14,
                                      width: 220, height: 18),
             size: 10.5, weight: .medium, color: accent)
    drawTabBar(in: screen)
    }

    drawLandscapePhone(phone3, label: "03  /  原生播放器", caption: "AVPlayer / VLC 双内核，支持 AirPlay 与 DLNA") { screen in
    let pt = screen.height / 430
    let side = 70.0 * pt
    let padTop = 6.0 * pt
    let padBottom = 30.0 * pt
    let statusHeight = 24.0 * pt
    let topBarHeight = 44.0 * pt

    let content = screen.insetBy(dx: screen.height / 430, dy: screen.height / 430)
    drawAspectFill(backdrop, in: content, radius: 61)
    NSGradient(colors: [color(0x000000, 0.58), .clear, color(0x000000, 0.62)])!
        .draw(in: content, angle: 90)

    // PlayerScreen hides the system status bar. Its persistent PlayerStatusRow
    // is a centred capsule below the top safe area, with time / battery / speed.
    let status = NSRect(x: screen.midX - 64 * pt, y: screen.minY + padTop,
                        width: 128 * pt, height: statusHeight)
    fill(status, radius: status.height / 2, color: color(0x000000, 0.38))
    let statusFont = 10 * pt
    let statusAttrs: [NSAttributedString.Key: Any] = [
        .font: font(statusFont, weight: .medium),
        .foregroundColor: color(0xEDEDF2, 0.78),
    ]
    let time = "9:41"
    let statusCenter = statusTextCenterY(status, font: statusFont, weight: .medium)
    pointText(time, at: NSPoint(x: status.minX + 10 * pt, y: statusCenter),
              size: statusFont, weight: .medium, color: color(0xEDEDF2, 0.78))
    let batteryString = "87%"
    let batteryX = status.minX + 10 * pt
        + (time as NSString).size(withAttributes: statusAttrs).width + 9 * pt
    symbol("battery.75", size: 14 * pt, color: color(0xEDEDF2, 0.78),
           in: NSRect(x: batteryX, y: status.minY + 4 * pt, width: 18 * pt, height: 15 * pt))
    pointText(batteryString,
              at: NSPoint(x: batteryX + 20 * pt, y: statusCenter),
              size: statusFont, weight: .medium, color: color(0xEDEDF2, 0.78))

    let topBarY = screen.minY + padTop + statusHeight
    let back = NSRect(x: screen.minX + side, y: topBarY, width: topBarHeight, height: topBarHeight)
    fill(back, radius: back.height / 2, color: color(0x000000, 0.35))
    stroke(back, radius: back.height / 2, color: line)
    symbol("chevron.left", size: 16 * pt, color: .white,
           in: NSRect(x: back.midX - 7 * pt, y: back.midY - 8 * pt,
                      width: 14 * pt, height: 16 * pt))
    drawText("盗梦空间", in: NSRect(x: back.maxX + 8 * pt, y: back.minY + 3 * pt,
                                   width: 300 * pt, height: 20 * pt),
             size: 15 * pt, weight: .semibold, color: .white)
    drawText("第 01 集", in: NSRect(x: back.maxX + 8 * pt, y: back.minY + 23 * pt,
                                    width: 130 * pt, height: 14 * pt),
             size: 11 * pt, weight: .regular, color: color(0xEDEDF2, 0.62))

    let controls: [(String, String)] = [
        ("1×", ""),
        ("pip.enter", ""),
        ("airplayvideo", ""),
        ("slider.horizontal.3", ""),
    ]
    let controlSize = 44.0 * pt
    let controlGap = 8.0 * pt
    let controlRight = screen.maxX - side
    for (index, item) in controls.enumerated() {
        let x = controlRight - controlSize * CGFloat(controls.count - index)
            - controlGap * CGFloat(controls.count - index - 1)
        let control = NSRect(x: x, y: topBarY, width: controlSize, height: controlSize)
        fill(control, radius: controlSize / 2, color: color(0x000000, 0.35))
        stroke(control, radius: controlSize / 2, color: color(0xFFFFFF, 0.16))
        if item.0 == "1×" {
            drawText("1×", in: NSRect(x: control.minX, y: control.midY - 8 * pt,
                                       width: control.width, height: 16 * pt),
                     size: 10 * pt, weight: .bold, color: .white, alignment: .center)
        } else {
            symbol(item.0, size: 15 * pt, color: .white,
                   in: NSRect(x: control.midX - 8 * pt, y: control.midY - 8 * pt,
                              width: 16 * pt, height: 16 * pt))
        }
    }

    let pauseDiameter = 66.0 * pt
    let pause = NSRect(x: screen.midX - pauseDiameter / 2,
                       y: screen.midY - pauseDiameter / 2,
                       width: pauseDiameter, height: pauseDiameter)
    fill(pause, radius: pauseDiameter / 2, color: color(0x000000, 0.35))
    stroke(pause, radius: pauseDiameter / 2, color: color(0xFFFFFF, 0.16))
    symbol("pause.fill", size: 27 * pt, color: .white,
           in: NSRect(x: pause.midX - 11 * pt, y: pause.midY - 13 * pt,
                      width: 22 * pt, height: 26 * pt))

    let track = NSRect(x: screen.minX + side, y: screen.maxY - padBottom - 28 * pt,
                       width: screen.width - side * 2, height: 3 * pt)
    fill(track, radius: track.height / 2, color: color(0xFFFFFF, 0.38))
    let elapsed: CGFloat = 0.27
    fill(NSRect(x: track.minX, y: track.minY,
                width: track.width * elapsed, height: track.height),
         radius: track.height / 2, color: color(0xFFFFFF, 0.92))
    let knob = NSRect(x: track.minX + track.width * elapsed - 5 * pt,
                      y: track.midY - 5 * pt, width: 10 * pt, height: 10 * pt)
    fill(knob, radius: knob.height / 2, color: .white)
    drawText("00:41", in: NSRect(x: track.minX, y: track.maxY + 3 * pt,
                                 width: 70 * pt, height: 14 * pt),
             size: 10 * pt, weight: .medium, color: color(0xEDEDF2, 0.62))
    drawText("-01:49", in: NSRect(x: track.maxX - 70 * pt, y: track.maxY + 3 * pt,
                                  width: 70 * pt, height: 14 * pt),
             size: 10 * pt, weight: .medium, color: color(0xEDEDF2, 0.62), alignment: .right)

    let home = NSRect(x: screen.midX - 53 * pt, y: screen.maxY - 8 * pt,
                      width: 106 * pt, height: 4 * pt)
    fill(home, radius: 2 * pt, color: color(0xFFFFFF, 0.86))
    }

    let rule = NSRect(x: 118, y: 1220, width: 2118, height: 1)
    fill(rule, radius: 0.5, color: line)
    pointText("REAL FILM ARTWORK  /  DEMONSTRATION ONLY",
              at: NSPoint(x: 118, y: 1244),
              size: 10, weight: .bold, color: accent, tracking: 1.4)
    let footer = "界面示意图 · 海报与剧照来自 TMDB，仅用于展示 · RR影视不内置任何片源或影视内容"
    distributeFooter(footer, x: 118, y: 1278, width: 2118)
    return true
}

let context = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.shouldAntialias = true
rendered.draw(in: NSRect(origin: .zero, size: canvas))
NSGraphicsContext.restoreGraphicsState()

guard let jpeg = rep.representation(using: .jpeg,
                                    properties: [.compressionFactor: 0.86]) else {
    fputs("JPEG encoding failed\n", stderr)
    exit(1)
}
try jpeg.write(to: outputURL)
print("showcase: \(outputURL.path)")
SWIFT

swift "$TMP/render.swift" "$TMP" "$LOGO" "$OUT"

width="$(sips -g pixelWidth "$OUT" | awk '/pixelWidth/ {print $2}')"
height="$(sips -g pixelHeight "$OUT" | awk '/pixelHeight/ {print $2}')"
bytes="$(stat -f%z "$OUT")"

test "$width" = "2400" && test "$height" = "1350" || {
  echo "showcase 尺寸错误：${width}x${height}" >&2
  exit 1
}
test "$bytes" -lt 2097152 || {
  echo "showcase 超过 2 MB：$bytes bytes" >&2
  exit 1
}

printf 'dimensions: %sx%s\nsize: %s bytes\n' "$width" "$height" "$bytes"
