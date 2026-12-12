import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 屏幕方向 / 窗口上下文
//
// iOS 的方向锁是一整套 UIWindowScene + GeometryPreferences 机制；macOS 窗口可以
// 任意缩放，没有「方向」概念。播放器从「全屏 cover + 强制横屏」改成「独立窗口」，
// 方向相关调用在 Mac 上全部退化为空操作；窗口安全区与 key window 由 AppKit 提供。

@MainActor
enum WindowContext {

    /// 是否横屏。Mac 恒为 false（播放器是独立窗口，宽高由用户决定）。
    static var isLandscape: Bool {
        #if os(iOS)
        OrientationManager.shared.isLandscape
        #else
        false
        #endif
    }

    /// 内容安全区（刘海/Home 指示条）。Mac 没有这些，恒为 .zero。
    static var safeAreaInsets: EdgeInsetsValue {
        #if os(iOS)
        let insets = OrientationManager.shared.windowInsets
        return EdgeInsetsValue(top: insets.top, bottom: insets.bottom,
                               left: insets.left, right: insets.right)
        #else
        return .zero
        #endif
    }

    /// 进入播放器：iOS 请求横屏；Mac 只把播放器窗口提到前台（窗口管理在 Mac 壳层）。
    static func enterPlayer() {
        #if os(iOS)
        OrientationManager.shared.enterPlayer()
        #else
        NSApp.activate(ignoringOtherApps: true)
        #endif
    }

    /// 播放器页上屏后补发横屏请求（iOS 的时序修补）；Mac 空操作。
    static func ensurePlayerLandscape() {
        #if os(iOS)
        OrientationManager.shared.ensurePlayerLandscape()
        #endif
    }

    /// 退出播放：iOS 回竖屏；Mac 空操作。
    static func exitPlayer() {
        #if os(iOS)
        OrientationManager.shared.exitPlayer()
        #endif
    }
}

/// 纯 Swift 的安全区结构：让共用代码不必 import UIKit 的类型。
struct EdgeInsetsValue: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var left: CGFloat = 0
    var right: CGFloat = 0
    static let zero = EdgeInsetsValue()
}

// MARK: - 平台视图别名
//
// PiP 的常驻源图层在 iOS 挂在 key window 上，在 macOS 挂在主窗口 contentView 上。
// 这两处只需要「一块可以 addSubview 的容器」，用别名抹平类型差异。

#if canImport(UIKit)
import UIKit
typealias PlatformView = UIView
typealias PlatformRect = CGRect
#elseif canImport(AppKit)
import AppKit
typealias PlatformView = NSView
typealias PlatformRect = NSRect
#endif

/// 给共用播放代码提供「当前窗口的容器视图」。
@MainActor
enum PlatformWindow {
    #if canImport(UIKit)
    /// iOS：当前激活场景的 key window（PiP 常驻图层的挂载点）。
    static var hostingView: UIView? { OrientationManager.shared.keyWindow }
    #else
    /// macOS：主窗口的 contentView（PiP 常驻图层的挂载点）。
    static var hostingView: NSView? { NSApp.keyWindow?.contentView ?? NSApp.windows.first?.contentView }
    #endif
}

// MARK: - 平台视图桥的别名
//
// VLC 的画面宿主在 iOS 是 `UIViewRepresentable`、在 macOS 是 `NSViewRepresentable`。
// 直接 `#if` 会把 VLCVideoSurface 整段复制两份，这里用协议别名把两个名字统一成
// `PlatformViewRepresentable` + `makePlatformView/updatePlatformView`。

#if canImport(UIKit)
protocol PlatformViewRepresentable: UIViewRepresentable {
    associatedtype PlatformView
    func makePlatformView(context: Context) -> PlatformView
    func updatePlatformView(_ view: PlatformView, context: Context)
    static func dismantlePlatformView(_ view: PlatformView, coordinator: ())
}

extension PlatformViewRepresentable {
    static func dismantlePlatformView(_ view: PlatformView, coordinator: ()) {}

    func makeUIView(context: Context) -> PlatformView { makePlatformView(context: context) }
    func updateUIView(_ view: PlatformView, context: Context) { updatePlatformView(view, context: context) }
    static func dismantleUIView(_ view: PlatformView, coordinator: ()) {
        dismantlePlatformView(view, coordinator: coordinator)
    }
}
#elseif canImport(AppKit)
protocol PlatformViewRepresentable: NSViewRepresentable {
    associatedtype PlatformView
    func makePlatformView(context: Context) -> PlatformView
    func updatePlatformView(_ view: PlatformView, context: Context)
    static func dismantlePlatformView(_ view: PlatformView, coordinator: ())
}

extension PlatformViewRepresentable {
    static func dismantlePlatformView(_ view: PlatformView, coordinator: ()) {}

    func makeNSView(context: Context) -> PlatformView { makePlatformView(context: context) }
    func updateNSView(_ view: PlatformView, context: Context) { updatePlatformView(view, context: context) }
    static func dismantleNSView(_ view: PlatformView, coordinator: ()) {
        dismantlePlatformView(view, coordinator: coordinator)
    }
}
#endif
