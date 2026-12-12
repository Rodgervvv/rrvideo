import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 文本测量用的系统字体
//
// `UIFont.systemFont(ofSize:)` 在 macOS 上是 `NSFont.systemFont(ofSize:)`，
// 两者都满足「同字号、同 lineHeight」的测量语义。DetailView 只用它算简介展开阈值。

enum PlatformFont {
    #if canImport(UIKit)
    static func system(size: CGFloat) -> UIFont { UIFont.systemFont(ofSize: size) }

    static func lineHeight(of font: UIFont) -> CGFloat { font.lineHeight }

    static func attributes(font: UIFont, paragraphStyle: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: font, .paragraphStyle: paragraphStyle]
    }
    #else
    static func system(size: CGFloat) -> NSFont { NSFont.systemFont(ofSize: size) }

    static func lineHeight(of font: NSFont) -> CGFloat {
        // NSFont 没有 lineHeight 属性：用 ascender/descender/leading 求标准行高。
        font.ascender - font.descender + font.leading
    }

    static func attributes(font: NSFont, paragraphStyle: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: font, .paragraphStyle: paragraphStyle]
    }
    #endif
}
