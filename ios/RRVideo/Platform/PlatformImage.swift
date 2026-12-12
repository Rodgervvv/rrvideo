import SwiftUI

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage

/// 图片缩放后的结果尺寸（点）；UIImage 的 scale 对远程图恒为 1，等于像素。
func platformImagePixelSize(_ image: PlatformImage) -> (width: CGFloat, height: CGFloat) {
    let w = CGFloat(image.cgImage?.width ?? Int(image.size.width * image.scale))
    let h = CGFloat(image.cgImage?.height ?? Int(image.size.height * image.scale))
    return (w, h)
}

func platformImage(from cgImage: CGImage) -> PlatformImage {
    UIImage(cgImage: cgImage)
}

func platformImage(data: Data) -> PlatformImage? {
    UIImage(data: data)
}

/// 取 CGImage 的平台名（UIImage 直接给 `cgImage`）。
func platformCGImage(of image: PlatformImage) -> CGImage? {
    image.cgImage
}

extension Image {
    /// `Image(uiImage:)` 的跨平台名字（macOS 上是 `Image(nsImage:)`）。
    init(platformImage image: UIImage) {
        self.init(uiImage: image)
    }
}
#elseif canImport(AppKit)
import AppKit
typealias PlatformImage = NSImage

/// NSImage 的 `size` 常常是**点**（带 DPI 元数据），远程图片经 ImageIO 解码后
/// rep 的 pixelWidth 才是真实像素。优先取 representation 的像素尺寸，
/// 取不到再退回 `size × 1`。
func platformImagePixelSize(_ image: PlatformImage) -> (width: CGFloat, height: CGFloat) {
    if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
        return (CGFloat(rep.pixelsWide), CGFloat(rep.pixelsHigh))
    }
    return (image.size.width, image.size.height)
}

func platformImage(from cgImage: CGImage) -> PlatformImage {
    NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
}

func platformImage(data: Data) -> PlatformImage? {
    NSImage(data: data)
}

/// 取 CGImage 的平台名：UIImage 直接 `.cgImage`；NSImage 要经 `cgImage(forProposedRect:)`。
func platformCGImage(of image: PlatformImage) -> CGImage? {
    image.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

extension Image {
    /// `Image(nsImage:)` 的跨平台名字（iOS 上是 `Image(uiImage:)`）。
    init(platformImage image: PlatformImage) {
        self.init(nsImage: image)
    }
}
#endif
