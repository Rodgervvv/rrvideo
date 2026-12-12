import AVKit
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

/// iOS 系统级画中画（PiP）—— 用户要的「iOS 悬浮窗播放能力」。
///
/// 三条硬约束（系统定的，不是实现选择）：
/// 1. **PiP 只吃 `AVPlayerLayer`**（或 sampleBufferDisplayLayer）。VLC 内核是自绘 CVPixelBuffer，
///    没有 AVPlayerLayer → 进不了 PiP。所以只有 `engineKind == .av` 可用，
///    VLC 时按钮点了给一句明确 toast，不装死。
/// 2. **源图层必须在窗口里且 `isReadyForDisplay == true`**。所以这里自建一块
///    `PiPHostLayerView`（2×2、alpha 0.01、不可交互）常驻 key window，
///    专门当 PiP 的源 —— **不复用播放页那块**。理由：播放页一收起，那块视图连同图层一起销毁，
///    PiP 立刻断掉；用常驻图层则「收起播放页 → 悬浮窗继续放」才成立。
/// 3. PiP 在后台继续放，必须有 `UIBackgroundModes = audio`（Info.plist）与
///    `AVAudioSession(.playback)`（`PlaybackHost.configureAudioSession` 已设）。
@MainActor
final class PiPPresenter: NSObject {
    static let shared = PiPPresenter()

    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    private(set) var isActive = false
    /// 起不来的原因，给 UI 用 toast 说明
    private(set) var lastError: String?

    /// 状态变化回调（起/停/失败），宿主据此同步 `PlaybackHost.isPiPActive`
    var onChange: (() -> Void)?

    private weak var player: AVPlayer?
    private var hostView: PiPHostLayerView?
    private var controller: AVPictureInPictureController?

    private override init() { super.init() }

    // MARK: - 绑定

    /// 绑到当前 AVPlayer。播放器创建时调一次，停止时传 nil。
    func bind(player: AVPlayer?) {
        self.player = player
        if player == nil {
            stop()
            controller?.delegate = nil
            controller = nil
            hostView?.removeFromSuperview()
            hostView = nil
            return
        }
        installHostIfNeeded()
        hostView?.playerLayer.player = player
    }

    // MARK: - 起停

    func start() async {
        guard Self.isSupported else {
            lastError = "此设备不支持画中画"
            RLog.playback.error("pip unavailable: not supported")
            onChange?()
            return
        }
        guard let player, player.currentItem != nil else {
            lastError = "还没有开始播放"
            RLog.playback.error("pip unavailable: no currentItem")
            onChange?()
            return
        }
        installHostIfNeeded()
        guard let layer = hostView?.playerLayer else {
            lastError = "画中画图层不可用"
            RLog.playback.error("pip unavailable: no host layer")
            onChange?()
            return
        }
        if !layer.isReadyForDisplay {
            // 图层就绪与点击有一拍延迟（起播瞬间/刚转场回来最常见）：短暂等它就绪再试，
            // 而不是直接报失败让用户再点一次。
            RLog.playback.info("""
                pip layer not ready, waiting \
                (status=\(player.currentItem?.status.rawValue ?? -1, privacy: .public) \
                inWindow=\(self.hostView?.window != nil, privacy: .public))
                """)
            let becameReady = await waitLayerReady(layer, timeout: 1.5)
            guard becameReady else {
                lastError = "画面还没就绪，稍后再试"
                RLog.playback.error("pip unavailable: layer still not ready after 1.5s")
                onChange?()
                return
            }
            RLog.playback.info("pip layer became ready")
        }
        let control = controller ?? makeController(layer: layer)
        guard let control else {
            lastError = "系统未能创建画中画会话"
            RLog.playback.error("pip unavailable: no controller")
            onChange?()
            return
        }
        guard control.isPictureInPicturePossible else {
            // 常见原因：App 不在前台、播放器暂停且没有可播内容、或系统正在别的 App 里用 PiP
            lastError = "当前无法进入画中画，请确认视频正在播放且 App 在前台"
            RLog.playback.error("""
                pip unavailable: not possible \
                (ready=\(layer.isReadyForDisplay, privacy: .public) \
                playing=\(player.rate > 0, privacy: .public))
                """)
            onChange?()
            return
        }
        lastError = nil
        RLog.playback.info("pip start requested")
        control.startPictureInPicture()
    }

    func stop() {
        guard isActive else { return }
        controller?.stopPictureInPicture()
    }

    /// 等 AVPlayerLayer 就绪（`isReadyForDisplay`）。100ms 一拍轮询，超时按当前值返回。
    /// 只在主线程使用 —— 图层状态的读写都在主线程。
    private func waitLayerReady(_ layer: AVPlayerLayer, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if layer.isReadyForDisplay { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return layer.isReadyForDisplay
    }

    // MARK: - 常驻图层

    private func installHostIfNeeded() {
        if let hostView, hostView.window != nil { return }
        guard let container = PlatformWindow.hostingView else { return }
        let view = hostView ?? PiPHostLayerView()
        hostView = view
        view.playerLayer.player = player
        view.frame = PlatformRect(x: 0, y: 0, width: 2, height: 2)
        if view.superview !== container {
            #if os(iOS)
            container.addSubview(view)
            container.sendSubviewToBack(view)
            #else
            container.addSubview(view, positioned: .below, relativeTo: nil)
            #endif
        }
    }

    private func makeController(layer: AVPlayerLayer) -> AVPictureInPictureController? {
        let source = AVPictureInPictureController.ContentSource(playerLayer: layer)
        let control = AVPictureInPictureController(contentSource: source)
        control.delegate = self
        // 从 inline 自动起 PiP 会在切后台时抢悬浮窗，用户没点就不该出现。
        #if os(iOS)
        control.canStartPictureInPictureAutomaticallyFromInline = false
        #endif
        controller = control
        return control
    }
}

/// PiP 专用宿主图层：只有 layer、没有内容，靠 `layerClass` 直接拿到 `AVPlayerLayer`。
#if os(iOS)
private final class PiPHostLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        // 不设 hidden、alpha 也不能为 0 —— 隐藏的图层 `isReadyForDisplay` 会一直是 false，
        // PiP 直接起不来。2×2 点 + 0.01 透明度肉眼等于不存在。
        alpha = 0.01
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
#else
private final class PiPHostLayerView: NSView {
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // 同 iOS：不能 hidden、alpha 不能为 0，否则 isReadyForDisplay 永远 false。
        alphaValue = 0.01
        playerLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
}
#endif

// AVKit 的 delegate 回调固定在主线程派发，与类的 @MainActor 隔离一致；
// @preconcurrency 声明这一事实，消除「conformance crosses into main actor」警告。
extension PiPPresenter: @preconcurrency AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
        RLog.playback.info("pip will start")
        onChange?()
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
        onChange?()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        isActive = false
        lastError = error.localizedDescription
        RLog.playback.info("pip failed: \(error.localizedDescription, privacy: .public)")
        onChange?()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = false
        RLog.playback.info("pip did stop")
        onChange?()
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // 用户点悬浮窗上的「返回 App」→ 把全屏播放器再拉起来（横屏）
        NotificationCenter.default.post(name: .rrOpenPlayer, object: nil)
        completionHandler(true)
    }
}
