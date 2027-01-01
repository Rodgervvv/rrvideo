import UIKit
import OSLog

/// 方向管理：浏览页锁竖屏；播放器**只允许横屏**（2026-11-26 五改，竖屏播放已移除）。
///
/// ★进入播放时 mask 收紧到 `.landscape` 并**主动请求** `.landscapeRight`；
///   只放开 mask 不请求，iPhone 会一直保持竖屏。退出播放回 `.portrait`。
final class OrientationManager {
    static let shared = OrientationManager()

    /// 当前方向锁。播放器的呈现与退出都以它为准。
    private(set) var mask: UIInterfaceOrientationMask = .portrait
    /// 上次请求的目标方向。
    private var forced: UIInterfaceOrientation = .portrait
    /// 播放器呈现周期内的转屏兜底。场景旋转跨多拍完成，单次请求可能遇到时序抖动。
    private var landscapeTask: Task<Void, Never>?
    private var landscapeGeneration = 0
    private var playerPresentationActive = false

    private init() {}

    // MARK: - 播放器生命周期

    /// 进入播放：先收紧 mask，并在播放器**呈现之前**把场景转到横屏。
    ///
    /// ★★这里踩过实锤（2026-12-15）：如果先呈现 `fullScreenCover` 再请求转屏，
    /// `fullScreenCover` 的容器会先以竖屏上屏，日志原文：
    /// `所有已请求的方向均不受视图控制器支持。已请求：landscapeRight；受支持：portrait`。
    /// 因而必须在 cover 出现**之前**让当前场景完成旋转，再呈现播放器。
    /// `PlaybackHost` 会等 `isLandscape` 为真后才置 `isFullPlayerPresented`。
    func enterPlayer() {
        // 2026-11-26 五改：竖屏播放已移除，播放器只允许横屏。
        playerPresentationActive = true
        apply(.landscape, forced: .landscapeRight)
        startLandscapeRetry()
        RLog.playback.info("enterPlayer mask=\(self.mask.rawValue, privacy: .public)")
    }

    /// 离开播放：回竖屏浏览。
    func exitPlayer() {
        playerPresentationActive = false
        cancelLandscapeRetry()
        apply(.portrait, forced: .portrait)
    }

    /// 播放器呈现前等场景真正完成横屏旋转。
    /// 最多等 `timeout`，超时也返回当前状态，由调用方决定是否仍呈现。
    @MainActor
    func waitForLandscape(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isLandscape {
            guard Date() < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        return isLandscape
    }

    /// 播放页上屏后确认横屏没有因转场被系统改回竖屏。
    @MainActor
    func ensurePlayerLandscape() {
        guard forced == .landscapeRight else { return }
        playerPresentationActive = true
        restartLandscapeRetryOnlyIfNeeded()
        guard !isLandscape else { return }
        request(.landscapeRight)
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

    private func startLandscapeRetry() {
        cancelLandscapeRetry()
        launchLandscapeRetry()
    }

    /// 同一播放会话里 onAppear / viewDidAppear 会各调一次；
    /// 已有在跑的任务就继续用，避免两次调用互相取消、把重试窗口缩回原点。
    private func restartLandscapeRetryOnlyIfNeeded() {
        if landscapeTask != nil { return }
        startLandscapeRetry()
    }

    private func launchLandscapeRetry() {
        let generation = landscapeGeneration
        landscapeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var interval: UInt64 = 16_000_000
            for _ in 0..<40 {
                guard !Task.isCancelled,
                      self.landscapeGeneration == generation,
                      self.playerPresentationActive,
                      self.forced == .landscapeRight else { return }
                if self.isLandscape { return }
                self.request(.landscapeRight)
                interval = min(interval * 2, 300_000_000)
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func cancelLandscapeRetry() {
        landscapeGeneration += 1
        landscapeTask?.cancel()
        landscapeTask = nil
    }

    private func request(_ orientation: UIInterfaceOrientation) {
        DispatchQueue.main.async {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if #available(iOS 16.0, *) {
                let preferences = UIWindowScene.GeometryPreferences.iOS(
                    interfaceOrientations: Self.mask(of: orientation))
                for scene in scenes {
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
            } else {
                UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
                UIViewController.attemptRotationToDeviceOrientation()
            }
        }
    }

    /// ★★把方向锁刷新到**最顶层的已呈现控制器**上，不只是 `rootViewController`。
    ///
    /// 这是「默认横屏失效」的真正原因（2026-11-26 实测日志）：
    /// `所有已请求的方向均不受视图控制器支持。已请求：landscapeRight；受支持：portrait`。
    /// 系统问的是**最顶层**那个 VC（这里就是 `fullScreenCover` 呈现出来的那个），
    /// 只更新根控制器等于没更新 —— 播放器自己的 VC 依旧回答「我只支持竖屏」。
    @available(iOS 16.0, *)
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
