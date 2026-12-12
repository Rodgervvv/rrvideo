#if os(iOS)
import UIKit
import OSLog

/// 方向管理：浏览页锁竖屏；播放器**只允许横屏**（2026-11-26 五改，竖屏播放已移除）。
///
/// ★进入播放时 mask 收紧到 `.landscape` 并**主动请求** `.landscapeRight`；
///   只放开 mask 不请求，iPhone 会一直保持竖屏。退出播放回 `.portrait`。
final class OrientationManager {
    static let shared = OrientationManager()

    private(set) var mask: UIInterfaceOrientationMask = .portrait
    /// 上次请求的目标方向。`fullScreenCover` 呈现动画期间发的请求会被拒，
    /// 所以播放页上屏后还要 `ensurePlayerLandscape()` 补发（带重试）。
    private var forced: UIInterfaceOrientation = .portrait

    private init() {}

    // MARK: - 播放器生命周期

    /// 进入播放：**只放开 mask、不在这里请求横屏**。
    ///
    /// ★★这里踩过实锤（2026-11-26）：`start()` 调本方法时 `fullScreenCover` 还没呈现，
    /// 此刻发 `requestGeometryUpdate` 会被拒，日志原文：
    /// `所有已请求的方向均不受视图控制器支持。已请求：landscapeRight；受支持：portrait`。
    /// 表现就是「点了播放还是竖屏」。请求要等播放页真正上屏后由
    /// `ensurePlayerLandscape()` 发——见 `PlayerScreen.onAppear`。
    func enterPlayer() {
        // 2026-11-26 五改：竖屏播放已移除，播放器只允许横屏。
        mask = .landscape
        forced = .landscapeRight
        RLog.playback.info("enterPlayer mask=\(self.mask.rawValue, privacy: .public) (defer request)")
    }

    /// 离开播放：回竖屏浏览。
    func exitPlayer() {
        apply(.portrait, forced: .portrait)
    }

    /// 播放页上屏后调用：把「默认横屏」真正落地。
    func ensurePlayerLandscape() {
        guard forced == .landscapeRight, !isLandscape else { return }
        request(.landscapeRight, attempt: 0)
    }

    // MARK: - 安全区

    /// 播放器整屏 `ignoresSafeArea`，SwiftUI 给不出 insets；横屏要躲开刘海 —— 只能自己去窗口上读。
    var windowInsets: UIEdgeInsets {
        Self.activeScene?.keyWindow?.safeAreaInsets ?? .zero
    }

    /// 当前是否横屏（用于日志/兜底判断）。
    var isLandscape: Bool {
        (Self.activeScene?.interfaceOrientation ?? .portrait).isLandscape
    }

    /// 当前 key window（PiP 的常驻源图层挂在它上面）。
    var keyWindow: UIWindow? { Self.activeScene?.keyWindow }

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    // MARK: - 落地

    private func apply(_ newMask: UIInterfaceOrientationMask, forced: UIInterfaceOrientation) {
        mask = newMask
        self.forced = forced
        RLog.playback.info("""
            orientation apply mask=\(newMask.rawValue, privacy: .public) \
            target=\(String(describing: forced), privacy: .public)
            """)
        request(forced)
    }

    private func request(_ orientation: UIInterfaceOrientation, attempt: Int = 0) {
        let preferences = UIWindowScene.GeometryPreferences.iOS(
            interfaceOrientations: Self.mask(of: orientation))
        DispatchQueue.main.async {
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                Self.refreshOrientationLock(in: scene)
                scene.requestGeometryUpdate(preferences, errorHandler: { error in
                    // ★不要写成 `{ _ in }`：转屏失败是**静默**的，界面就停在原方向，
                    //   看起来像「代码没生效」。这个日志是唯一能分辨「请求被拒」与「没发出」的手段。
                    RLog.playback.error("""
                        geometry update failed: \(error.localizedDescription, privacy: .public) \
                        target=\(String(describing: orientation), privacy: .public)
                        """)
                })
            }
            // ★只为「要横屏」这一趟做重试：失败原因是时序（`fullScreenCover` 呈现动画没走完时
            //   最顶层 VC 还不接受转屏），不是方向不支持。竖屏方向不重试 —— 用户在横屏里按
            //   「切竖屏」若被拒，重试也救不了，反而会在后台把他按回横屏。
            guard orientation == .landscapeRight, attempt < 4 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let manager = OrientationManager.shared
                // 用户可能已经手动切回竖屏，别把他按回去
                guard manager.forced == .landscapeRight, !manager.isLandscape else { return }
                manager.request(.landscapeRight, attempt: attempt + 1)
            }
        }
    }

    /// ★★把方向锁刷新到**最顶层的已呈现控制器**上，不只是 `rootViewController`。
    ///
    /// 这是「默认横屏失效」的真正原因（2026-11-26 实测日志）：
    /// `所有已请求的方向均不受视图控制器支持。已请求：landscapeRight；受支持：portrait`。
    /// 系统问的是**最顶层**那个 VC（这里就是 `fullScreenCover` 呈现出来的那个），
    /// 只更新根控制器等于没更新 —— 播放器自己的 VC 依旧回答「我只支持竖屏」。
    private static func refreshOrientationLock(in scene: UIWindowScene) {
        for window in scene.windows {
            var controller = window.rootViewController
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            var depth = 0
            while let presented = controller?.presentedViewController, depth < 8 {
                presented.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = presented
                depth += 1
            }
        }
    }

    private static func mask(of orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask {
        switch orientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }
}

final class RRVideoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationManager.shared.mask
    }
}

#else
import Foundation
import OSLog

/// macOS：窗口可以任意缩放，没有「方向锁」概念。
/// 保留同名类型只为让共用代码里的注释/引用成立；所有方法都是空操作。
final class OrientationManager {
    static let shared = OrientationManager()
    private init() {}

    func enterPlayer() {}
    func exitPlayer() {}
    func ensurePlayerLandscape() {}
    var isLandscape: Bool { false }
}

final class RRVideoAppDelegate: NSObject {}
#endif
