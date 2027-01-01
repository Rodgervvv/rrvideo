import SwiftUI
import AVKit
import UIKit

// MARK: - 视频画面

struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = gravity
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = gravity
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// MARK: - 播放器

/// 全屏播放器。
///
/// ★2026-11-26 四改定稿：
/// 1. 顶栏：返回 + 标题 + 右上角**倍速 / PiP / 转屏 / AirPlay / 设置**，全部 Liquid Glass；
///    中央只留播放暂停，底部只留一条系统 `Slider` 进度条（拖动时滑块上方显示时间胶囊）。
/// 2. 设置：固定横屏右侧侧边栏；内容统一为系统 Form（Picker/Toggle）。
/// 3. 手势：单击显隐控件、双击暂停/播放；快进/快退（按钮、双击左右、横滑）全部移除。
/// 4. 系统栏跟控件同步；返回 = `host.stop()` 直接退出播放，不再回 MiniPlayer。
/// 5. 安全区仍是手动让位：根部 `ignoresSafeArea`，用 keyWindow 真实 insets 算 padding。
struct PlayerScreen: View {
    @EnvironmentObject private var host: PlaybackHost
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var controlsVisible = true
    @State private var slowBuffering = false
    @State private var hideTask: Task<Void, Never>?
    @State private var showPanel = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    /// 松手后的 seek 目标：seek 完成前保持滑块显示，避免「先弹回旧位置再跳过去」。
    @State private var seekHold: Double?
    @State private var seekHoldTask: Task<Void, Never>?
    @State private var dragSeekStart: Double?
    @State private var hintText: String?
    @State private var hintLevel: ToastLevel = .info
    @State private var hintTask: Task<Void, Never>?
    /// 投屏面板（AirPlay / DLNA 两种方式）。
    @State private var showCastSheet = false
    /// 播放失败（自动恢复用尽）的系统弹窗。
    @State private var showFailureAlert = false
    /// 投屏遥控页的进度条：拖动中不回写 host.position，松手才 seek。
    @State private var castScrubbing = false
    @State private var castScrubValue: Double = 0
    @State private var previewImage: UIImage?
    @State private var previewTask: Task<Void, Never>?
    @State private var previewCache: [Int: UIImage] = [:]
    @State private var previewBucket: Int?
    /// ★窗口安全区必须是 `@State`，不能在 body 里现读 `OrientationManager.shared.windowInsets`。
    /// 原因：旋转瞬间 SwiftUI 会按**旧窗口**的安全区算一次布局，而 window 的 insets 要等
    /// 转场结束才更新；body 不会因此重算，于是横屏一直沿用竖屏的 l/r=0 →
    /// 左上返回键压在刘海下面（2026-11-26 截图实测：padSide 实际只有 16pt，应为 70pt）。
    @State private var safeInsets = UIEdgeInsets.zero

    /// 顶部状态行的占位高度（时间/电量/网速一行的高度，控件区据此让位）。
    private static let statusRowHeight: CGFloat = 24

    var body: some View {
        GeometryReader { geo in
            // 根部忽略安全区后 geo.size 就是整屏；真正的安全区来自 `safeInsets`
            // （在 onAppear / 旋转 / 尺寸变化时从 keyWindow 同步，见下方 refreshInsets）。
            let insets = safeInsets
            let screen = geo.size
            let landscape = screen.width > screen.height

            // 两套让位值（竖屏 / 横屏）。数字是按实测 insets 定的：
            //   竖屏  t=62 b=34 l=0  r=0
            //   横屏  t=0  b=20 l=62 r=62   ← 刘海在**侧边**，左右必须让位
            let padTop = insets.top + (landscape ? 6 : 7)
            let padBottom = insets.bottom + (landscape ? 10 : 16)
            let padSide = (landscape ? max(insets.left, insets.right) + 8 : 16)

            ZStack {
                Color.black.ignoresSafeArea()

                if host.isCasting {
                    // ★投屏专属控件（2026-11-29 定稿，2026-12-01 起 AirPlay / DLNA 共用）：
                    //   投屏的使用场景是「手机当遥控器」，与本机播放完全不同。
                    castScreen(padTop: padTop, padBottom: padBottom, padSide: padSide)
                } else {
                    videoSurface(in: screen)

                    // ★手势层：**最底下**那层透明视图，只它吃点按/双击/横滑。
                    //   控件层在它上面，按钮因此不会被容器手势抢走。
                    interactionLayer(in: screen)
                        .ignoresSafeArea()

                    // ★中央播放键三态（2026-11-29 用户定稿）：加载中 = 转圈，播放/暂停 = 图标。
                    //   起播/卡缓冲不再叠加一个独立的居中转圈，避免与播放键重叠。
                    //   网速移到最上方常驻状态行（见下方 PlayerStatusRow）。

                    // ★顶部提示堆叠（2026-11-29 提示规范化）：toast 一律在**顶栏下方**一条线，
                    //   不再放屏幕正中 —— 正中会被播放/暂停按钮挡住（用户反馈）。
                    //   用全局统一的 ToastView；需要决策的弹窗走系统 alert（挂在外层）。
                    VStack(spacing: 8) {
                        if let hint = hintText {
                            ToastView(text: hint, level: hintLevel)
                                .transition(.opacity)
                                .allowsHitTesting(false)
                        }
                        // 广告跳过胶囊：与控件显隐无关，跳过就必须让人看得见（且能撤销）。
                        AdSkipTipPill(engine: host.adSkip)
                    }
                    .padding(.top, padTop + 44)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: hintText)

                    if controlsVisible {
                        controls(padTop: padTop, padBottom: padBottom, padSide: padSide)
                            .transition(.opacity)
                    }

                    // ★状态行只保留**一个实例**（2026-11-30）：控件显隐时如果一边淡出、
                    //   另一边新建一个 PlayerStatusRow，会看到电量/网速闪一下（新实例的
                    //   @State 电量先回到 -1）。这里常驻同一实例，控件区用等高占位让位。
                    //   放在 controls 之后，避免被控件层的渐变背景压暗。
                    if controlsVisible || store.settings.playerStatusPersistent {
                        PlayerStatusRow(speed: host.speedText)
                            .frame(height: Self.statusRowHeight)
                            .padding(.top, padTop)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }

                }

                // 设置：固定横屏右侧侧边栏（2026-11-26 用户定稿）。
                // ★2026-12-01：投屏遥控页也要能开设置（复用同一个面板），所以从
                //   「本机播放」分支里提出来，两种模式共用一层。
                if showPanel {
                    PlayerSettingsLayer(insets: safeInsets,
                                        onClose: {
                                            showPanel = false
                                            DispatchQueue.main.async { scheduleHide() }
                                        })
                        .transition(.opacity)
                        .zIndex(40)
                }
            }
            // ★2026-11-29：系统状态栏在播放器里**始终隐藏** —— 时间/电量改由我们的
            //   PlayerStatusRow 显示（位置固定在顶部中央，横竖屏一致，且支持常驻开关）。
            //   Home 指示条仍跟播放器控件同步显隐。
            .statusBarHidden(true)
            .compatPersistentSystemOverlays(controlsVisible)
            .onChangeCompat(of: controlsVisible) { _ in
                // 状态栏出现/消失会改变 top inset；等系统栏落地后重读一次。
                refreshInsets(stage: "controls")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    refreshInsets(stage: "controls settled")
                }
            }
            .onChangeCompat(of: host.recoveryNotice) { notice in
            guard let notice else { return }
            showHint(notice)
            host.consumeRecoveryNotice()
        }
        .onChangeCompat(of: showCastSheet) { open in
            // 菜单关上后恢复正常的自动隐藏节奏。
            if !open { scheduleHide() }
        }
        .onChangeCompat(of: host.isPreparingPlayback) { preparing in
            if !preparing { scheduleHide() }
        }
        .onChangeCompat(of: geo.size) { newValue in
                // 尺寸变化 = 转了屏（或分屏尺寸变了）。安全区此刻可能还没跟上，
                // 立刻读一次 + 0.35s 后再读一次（转场结束才是最终值）。
                refreshInsets(stage: "size \(Int(newValue.width))x\(Int(newValue.height))")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    refreshInsets(stage: "size settled")
                }
            }
            .onAppear {
                refreshInsets(stage: "appear")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    refreshInsets(stage: "appear settled")
                }
            }
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controlsVisible)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: showPanel)
        // ★播放失败（自动恢复用尽）→ 系统 alert，带 重试/切换线路/返回 三个出口。
        //   挂在外层节点：与 ZStack 链上的「无法直接投屏」alert 分开，
        //   同一个 view 节点挂两个 .alert 会互相顶掉。
        .onChangeCompat(of: host.errorText) { value in
            showFailureAlert = value != nil
        }
        .alert("播放失败", isPresented: $showFailureAlert) {
            Button("重试") { host.retryAfterFailure() }
            if host.canSwitchLineManually {
                Button("切换线路") { host.switchLineAfterFailure() }
            }
            Button("返回", role: .cancel) { exitPlayback() }
        } message: {
            Text(host.errorText ?? "无法播放当前视频")
        }
        .onAppear {
            scheduleHide()
            host.finishPlayerPresentationTransition()
            host.saveProgress(force: true)
            // ★默认横屏的请求必须在**播放页已经上屏之后**发。`start()` 里发的那次
            //   会被系统拒绝（topmost VC 还是一级页面），日志原文「所有已请求的方向均不受
            //   视图控制器支持。已请求：landscapeRight；受支持：portrait」。
            //   若转场期间又被系统改回竖屏，`ensurePlayerLandscape()` 会补发。
            OrientationManager.shared.ensurePlayerLandscape()
        }
        .task(id: host.isBuffering) {
            if host.isBuffering {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                slowBuffering = true
            } else {
                slowBuffering = false
            }
        }
        .onDisappear {
            host.saveProgress(force: true)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: 画面

    @ViewBuilder
    private func videoSurface(in size: CGSize) -> some View {
        if host.engineKind == .vlc {
            VLCVideoSurface(bridge: host.vlc)
                .ignoresSafeArea()
        } else {
            switch host.aspectMode {
            case .fit, .fill:
                VideoSurface(player: host.player, gravity: host.aspectMode.videoGravity)
                    .ignoresSafeArea()
            case .sixteenNine:
                VideoSurface(player: host.player, gravity: .resizeAspect)
                    .frame(width: size.width, height: size.width * 9 / 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.ignoresSafeArea())
            case .fourThree:
                VideoSurface(player: host.player, gravity: .resizeAspect)
                    .frame(width: size.width, height: size.width * 3 / 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.ignoresSafeArea())
            }
        }
    }

    // MARK: 手势层

    /// 点一下显隐控件；双击**暂停/播放**。
    /// 2026-11-26 用户定稿：快进/快退（含双击左右、横滑 seek、中间两个按钮）全部移除，
    /// 双击改回最通用的「暂停/继续」。**只有这一层吃手势**，控件层不受影响。
    private func interactionLayer(in size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                TapGesture(count: 2)
                    .onEnded {
                        guard !host.isPreparingPlayback else { return }
                        host.togglePlay()
                        scheduleHide()
                    }
                    .exclusively(
                        before: TapGesture(count: 1)
                            .onEnded { toggleControls() }
                    )
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard host.duration > 0 else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > abs(dy) * 1.4 else { return }
                        if dragSeekStart == nil {
                            dragSeekStart = scrubbing ? scrubValue : host.position
                            seekHoldTask?.cancel()
                            seekHold = nil
                            scrubbing = true
                            hideTask?.cancel()
                            controlsVisible = true
                        }
                        guard let start = dragSeekStart else { return }
                        let ratio = Double(dx / max(1, size.width))
                        scrubValue = min(host.duration, max(0, start + ratio * host.duration))
                        requestPreview(at: scrubValue)
                    }
                    .onEnded { value in
                        guard let start = dragSeekStart else { return }
                        dragSeekStart = nil
                        let dx = value.translation.width
                        guard abs(dx) >= 24 else { return }
                        scrubValue = min(host.duration, max(0, start + Double(dx / max(1, size.width)) * host.duration))
                        finishScrubbing()
                    }
            )
    }

    // MARK: 控件

    private func controls(padTop: CGFloat, padBottom: CGFloat, padSide: CGFloat) -> some View {
        VStack(spacing: 0) {
            // 状态行是 ZStack 里唯一常驻的实例；这里只留等高占位，避免控件显隐时重建导致闪烁。
            Color.clear
                .frame(height: Self.statusRowHeight)

            topBar
                .padding(.horizontal, padSide)

            Spacer(minLength: 0)

            centerControls

            Spacer(minLength: 0)

            // 下方只留进度条（时间标签附在它下面）；设置/倍速都搬到右上角。
            scrubBar
                .padding(.horizontal, padSide)
                .padding(.bottom, padBottom)
        }
        .padding(.top, padTop)
        .background(
            LinearGradient(stops: [
                .init(color: .black.opacity(0.62), location: 0),
                .init(color: .clear, location: 0.20),
                .init(color: .clear, location: 0.70),
                .init(color: .black.opacity(0.80), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
    }

    /// 顶栏（2026-11-26 用户定稿）：
    /// 左**返回**，中间标题；右上角从右到左依次是**设置 / AirPlay / 画中画 / 倍速**。
    /// 所有顶栏按钮都用 iOS 26 的系统 Liquid Glass（低版本回退黑圈）。
    private var topBar: some View {
        HStack(spacing: 8) {
            Button {
                exitPlayback()
            } label: {
                iconCircle("chevron.left", size: 16)
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-back")
            .accessibilityLabel("返回")

            VStack(alignment: .leading, spacing: 1) {
                Text(host.title)
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !host.episodeTitle.isEmpty {
                        Text(host.episodeTitle)
                            .font(.system(size: AppTheme.fsCaption))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    // 当前片源分辨率（解析出片源并出画后回填），一眼知道清晰度。
                    if !host.resolution.isEmpty {
                        Text(host.resolution)
                            .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                }
            }
            .allowsHitTesting(false)
            .layoutPriority(1)

            Spacer(minLength: 8)

            speedButton

            Button {
                togglePiP()
            } label: {
                iconCircle("pip.enter", size: 15, dimmed: host.engineKind != .av,
                           symbol: host.isPiPActive ? "pip.exit" : "pip.enter")
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-pip")
            .accessibilityLabel(host.isPiPActive ? "退出画中画" : "画中画")

            // 投屏入口（2026-12-01）：一个按钮，打开原生投屏菜单（AirPlay / DLNA 两种方式）。
            // 用 **popover** 而不是 sheet：只遮按钮旁一小块，不挡画面。
            // DLNA 与内核无关，VLC 也能用；AirPlay 需要原生内核，菜单里会说明。
            Button {
                showCastSheet = true
                hideTask?.cancel()
            } label: {
                iconCircle("airplayvideo", size: 15,
                           dimmed: host.engineKind != .av && !host.isDLNACasting)
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-airplay")
            .accessibilityLabel("投屏")
            .popover(isPresented: $showCastSheet, arrowEdge: .top) {
                CastMenu()
                    .compatPresentationPopoverAdaptation()
            }

            Button {
                showPanel = true
                hideTask?.cancel()
            } label: {
                iconCircle("slider.horizontal.3", size: 15)
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-settings")
            .accessibilityLabel("播放设置")
        }
    }

    private func iconCircle(_ fallback: String, size: CGFloat,
                            dimmed: Bool = false, symbol: String? = nil) -> some View {
        Image(systemName: symbol ?? fallback)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(dimmed ? Color.white.opacity(0.35) : Color.white)
            .frame(width: 44, height: 44)
            .modifier(PlayerGlassCircle())
            .contentShape(Circle())
    }

    private let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    private func rateLabel(_ rate: Float) -> String {
        rate == 1.0 ? "1×" : String(format: "%g×", rate)
    }

    /// 倍速从设置面板里独立出来，直接放在右上角。
    private var speedButton: some View {
        Menu {
            Picker("播放速度", selection: Binding(
                get: { host.rate },
                set: { rate in
                    host.setRate(rate)
                    store.settings.preferredRate = rate
                    store.saveSettings()
                }
            )) {
                ForEach(speeds, id: \.self) { rate in
                    Text(rateLabel(rate)).tag(rate)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(rateLabel(host.rate))
                .font(.system(size: 10, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .modifier(PlayerGlassCircle())
                .contentShape(Circle())
        }
        .compatMenuOrderFixed()
        .accessibilityIdentifier("player-speed")
        .accessibilityLabel("播放速度 \(rateLabel(host.rate))")
    }

    /// 中间只留播放/暂停。快进快退按钮已按 2026-11-26 定稿移除。
    private var centerControls: some View {
        VStack(spacing: 9) {
            playPauseButton
            if host.isBuffering, slowBuffering {
                Text("正在缓冲…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            }
        }
    }

    private var playPauseButton: some View {
        Button {
            guard !host.isPreparingPlayback else { return }
            host.togglePlay()
            scheduleHide()
        } label: {
            // 三态：解析/换源/换集/缓冲中显示系统转圈；就绪后按播放/暂停切换图标。
            if host.isPreparingPlayback {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .frame(width: 66, height: 66)
                    .modifier(PlayerGlassCircle())
                    .contentShape(Circle())
            } else {
                Image(systemName: host.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 66)
                    .modifier(PlayerGlassCircle())
                    .contentShape(Circle())
            }
        }
        .pressable(0.9)
        .accessibilityIdentifier("player-playpause")
        .accessibilityLabel(host.isPreparingPlayback ? "加载中" : (host.isPlaying ? "暂停" : "播放"))
    }

    /// 底部只剩进度条。用系统 `Slider`（iOS 原生控件）而不是自绘轨道，
    /// 拖动/无障碍/触感都交给 UIKit；上方仍保留 2 秒一档的拖动预览。
    private var scrubBar: some View {
        VStack(spacing: 2) {
            if host.duration > 0 {
                GeometryReader { geo in
                    let progress = host.duration > 0
                        ? min(1, max(0, displayedPosition / host.duration)) : 0

                    ZStack {
                        if scrubbing, let previewImage {
                            Image(uiImage: previewImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 160, height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                                .position(x: min(max(80, geo.size.width * progress),
                                                max(80, geo.size.width - 80)),
                                          y: -78)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }

                        // 拖动时在滑块正上方固定显示「当前 / 总时长」；位置跟着滑块走。
                        if scrubbing {
                            Text("\(TitleMeta.durationText(scrubValue)) / \(TitleMeta.durationText(host.duration))")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.black.opacity(0.78)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                                .position(x: min(max(58, geo.size.width * progress),
                                                max(58, geo.size.width - 58)),
                                          y: -14)
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }

                        Slider(
                            value: scrubBinding,
                            in: 0...max(0.1, host.duration),
                            onEditingChanged: handleScrubEditing
                        )
                        .tint(.white)
                        .frame(width: geo.size.width, height: 26)
                        .accessibilityLabel("播放进度")
                        .accessibilityValue("\(TitleMeta.durationText(displayedPosition))，共 \(TitleMeta.durationText(host.duration))")
                    }
                }
                .frame(height: 26)
            } else {
                HStack {
                    ProgressView().controlSize(.small).tint(.white)
                    Spacer()
                }
                .frame(height: 26)
            }

            HStack {
                Text(TitleMeta.durationText(displayedPosition))
                Spacer()
                Text("-\(TitleMeta.durationText(max(0, host.duration - displayedPosition)))")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.62))
            .allowsHitTesting(false)
        }
    }

    private var displayedPosition: Double {
        if let seekHold { return seekHold }
        return scrubbing ? scrubValue : host.position
    }

    private var scrubBinding: Binding<Double> {
        Binding(
            get: { displayedPosition },
            set: { value in
                if !scrubbing {
                    seekHoldTask?.cancel()
                    seekHold = nil
                    scrubbing = true
                    hideTask?.cancel()
                    host.adSkip.setUserSeeking(true)
                }
                scrubValue = value
                requestPreview(at: value)
            }
        )
    }

    private func handleScrubEditing(_ editing: Bool) {
        if editing {
            if !scrubbing {
                scrubbing = true
                scrubValue = host.position
                hideTask?.cancel()
                host.adSkip.setUserSeeking(true)
            }
            return
        }
        finishScrubbing()
    }

    /// 松手：先保持目标位置显示 1s，seek 成功就停在那里；失败/超时才退回真实进度。
    private func finishScrubbing() {
        let target = scrubValue
        host.seek(to: target)
        scrubbing = false
        seekHold = target
        seekHoldTask?.cancel()
        seekHoldTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                seekHold = nil
            }
        }
        host.adSkip.setUserSeeking(false)
        previewTask?.cancel()
        previewImage = nil
        previewBucket = nil
        scheduleHide()
    }

    // MARK: 交互

    /// 左上「返回」= **直接退出播放**（2026-11-26 用户定稿）：
    /// 停止内核、清空 request、收起全屏，不再回到 MiniPlayer/后台继续播。
    /// 投屏遥控页（2026-12-01 定稿）：手机只当遥控器 ——
    ///   · 顶栏：返回 / 标题 / 路由选择器 / **设置**（与正常播放同一个入口、同一个面板）；
    ///   · 中央：播放暂停键（三态），**下方**一句话说明「正在通过 AirPlay 播放」（不再要图标）；
    ///   · 底部：进度条回到本机播放的位置（时间标签随进度条），其上为广告跳过胶囊；
    ///   · 不再有「断开投屏」按钮 —— 断开/换设备统一走顶栏系统路由选择器。
    /// 投屏时可显示：时间、电量、实时网速、标题/剧集/分辨率、进度与总时长、广告跳过提示；
    /// 可设置（复用播放设置面板）：选集/线路、定时关闭、连播/续播/跳过广告/过滤代理、
    ///   保持屏幕常亮、常驻时间与电量。「画幅」在面板里对投屏隐藏（画面由电视端决定）。
    private func castScreen(padTop: CGFloat, padBottom: CGFloat, padSide: CGFloat) -> some View {
        VStack(spacing: 0) {
            // 投屏遥控页也常驻时间 + 电量 + 网速（投屏时最关心接收端拉流是否顺畅）。
            PlayerStatusRow(speed: host.speedText)
                .padding(.top, padTop)
                .padding(.bottom, 4)

            HStack(spacing: 8) {
                Button {
                    exitPlayback()
                } label: {
                    iconCircle("chevron.left", size: 16)
                }
                .pressable(0.9)
                .accessibilityIdentifier("player-back")
                .accessibilityLabel("结束播放")

                VStack(alignment: .leading, spacing: 2) {
                    Text(host.title)
                        .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if !host.episodeTitle.isEmpty {
                            Text(host.episodeTitle)
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                        if !host.resolution.isEmpty {
                            Text(host.resolution)
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                        }
                    }
                }
                .allowsHitTesting(false)
                .layoutPriority(1)

                Spacer(minLength: 8)

                // 投屏菜单入口：换设备 / 断开 AirPlay / 停止 DLNA 都从这里走。
                Button {
                    showCastSheet = true
                } label: {
                    iconCircle("airplayvideo", size: 15)
                }
                .pressable(0.9)
                .accessibilityIdentifier("cast-route")
                .accessibilityLabel("投屏设备")
                .popover(isPresented: $showCastSheet, arrowEdge: .top) {
                    CastMenu()
                        .compatPresentationPopoverAdaptation()
                }

                // 设置：与正常播放同一个按钮、同一个面板（2026-12-01 用户要求复用入口）。
                Button {
                    showPanel = true
                } label: {
                    iconCircle("slider.horizontal.3", size: 15)
                }
                .pressable(0.9)
                .accessibilityIdentifier("player-settings")
                .accessibilityLabel("播放设置")
            }
            .padding(.horizontal, padSide)

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                Button {
                    guard !host.isPreparingPlayback else { return }
                    host.togglePlay()
                } label: {
                    if host.isPreparingPlayback {
                        ProgressView()
                            .controlSize(.large)
                            .tint(.white)
                            .frame(width: 76, height: 76)
                            .modifier(PlayerGlassCircle())
                    } else {
                        Image(systemName: host.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 76, height: 76)
                            .modifier(PlayerGlassCircle())
                    }
                }
                .pressable(0.92)
                .accessibilityIdentifier("cast-playpause")
                .accessibilityLabel(host.isPreparingPlayback ? "加载中" : (host.isPlaying ? "暂停" : "播放"))

                // 仅一句文字，放在播放键正下方（2026-12-01 用户定稿；去掉原来的大图标）。
                Text(host.isDLNACasting
                     ? "正在通过 DLNA 播放到「\(host.dlnaDeviceName)」"
                     : "正在通过 AirPlay 播放")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(.white.opacity(0.55))
                    .allowsHitTesting(false)
            }

            Spacer(minLength: 0)

            // 进度条回到本机播放的位置：贴底、时间标签随它（用户 2026-12-01 定稿）。
            if host.duration > 0 {
                castSlider
                    .padding(.horizontal, padSide)
                    .padding(.bottom, padBottom)
            } else {
                Color.clear.frame(height: padBottom)
            }
        }
        // 顶部提示与广告胶囊：与本机播放同一条线（浮层，不参与布局，
        // 否则出现/消失会把播放键顶来顶去）。
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let hint = hintText {
                    ToastView(text: hint, level: hintLevel)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
                AdSkipTipPill(engine: host.adSkip)
            }
            .padding(.top, padTop + 44)
        }
        .animation(.easeInOut(duration: 0.2), value: hintText)
        .onAppear {
            castScrubValue = host.position
        }
    }

    /// 遥控页进度条：原生 Slider，拖动中只更新本地值，松手才 seek（接收端跟随）。
    private var castSlider: some View {
        VStack(spacing: 6) {
            Slider(
                value: $castScrubValue,
                in: 0...max(0.1, host.duration)
            ) { editing in
                castScrubbing = editing
                if !editing {
                    host.seek(to: castScrubValue)
                }
            }
            .tint(.white)
            .accessibilityLabel("播放进度")
            .onChangeCompat(of: host.position) { value in
                if !castScrubbing {
                    castScrubValue = value
                }
            }

            HStack {
                Text(TitleMeta.durationText(castScrubValue))
                Spacer()
                Text(TitleMeta.durationText(host.duration))
            }
            .font(.system(size: AppTheme.fsCaption).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private func exitPlayback() {
        host.stop()
    }

    private func togglePiP() {
        RLog.playback.info("""
            togglePiP: isPiPActive=\(self.host.isPiPActive, privacy: .public) \
            engine=\(String(describing: host.engineKind), privacy: .public) \
            supported=\(PiPPresenter.isSupported, privacy: .public)
            """)
        if host.isPiPActive {
            PiPPresenter.shared.stop()
            return
        }
        guard host.engineKind == .av else {
            showHint("当前为 VLC 内核，系统画中画只支持 AVPlayer", level: .warning)
            return
        }
        guard PiPPresenter.isSupported else {
            showHint("此设备不支持系统画中画", level: .warning)
            return
        }
        Task { await PiPPresenter.shared.start() }
        // 失败原因是异步回调，等一拍再读
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            if let error = PiPPresenter.shared.lastError, !PiPPresenter.shared.isActive {
                showHint(error, level: .warning)
            }
        }
    }

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible { scheduleHide() } else { hideTask?.cancel() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        // 投屏菜单开着时不能自动收控件 —— 按钮消失会把 popover 一起带没。
        guard host.isPlaying, !host.isPreparingPlayback,
              !showPanel, !showCastSheet, !scrubbing,
              !UIAccessibility.isVoiceOverRunning else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard host.isPlaying, !host.isPreparingPlayback,
                      !showPanel, !showCastSheet, !scrubbing,
                      !UIAccessibility.isVoiceOverRunning else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    controlsVisible = false
                }
            }
        }
    }

    private func refreshInsets(stage: String) {
        let fresh = OrientationManager.shared.windowInsets
        if fresh != safeInsets {
            safeInsets = fresh
        }
        RLog.playback.info("""
            insets[\(stage, privacy: .public)] t=\(Int(fresh.top), privacy: .public) \
            b=\(Int(fresh.bottom), privacy: .public) l=\(Int(fresh.left), privacy: .public) \
            r=\(Int(fresh.right), privacy: .public)
            """)
    }

    /// 2 秒一档取帧并缓存，拖动时不会每一帧都生成缩略图。
    private func requestPreview(at seconds: Double) {
        let bucket = max(0, Int(seconds / 2))
        guard bucket != previewBucket else { return }
        previewBucket = bucket
        if let cached = previewCache[bucket] {
            previewImage = cached
            return
        }
        previewTask?.cancel()
        previewTask = Task {
            let image = await host.previewImage(at: seconds)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard scrubbing, self.previewBucket == bucket else { return }
                guard let image else { return }
                previewCache[bucket] = image
                if previewCache.count > 12, let oldest = previewCache.keys.min() {
                    previewCache.removeValue(forKey: oldest)
                }
                previewImage = image
            }
        }
    }

    private func showHint(_ text: String, level: ToastLevel = .info) {
        hintTask?.cancel()
        hintLevel = level
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { hintText = text }
        hintTask = Task {
            // 2s：toast 里常有「已切换到「线路2」」这类要看清的信息，0.65s 读不完。
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(reduceMotion ? nil : .easeIn(duration: 0.15)) { hintText = nil }
            }
        }
    }
}

// MARK: - 顶栏玻璃外观

/// 播放器顶栏按钮 = iOS 26 系统 Liquid Glass；低版本回退原来的黑圈。
/// 只作用于顶栏（返回 / 倍速 / PiP / 转屏 / AirPlay / 设置），中间播放键保持原有大圆钮。
private struct PlayerGlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(Circle().fill(Color.black.opacity(0.35)))
        }
    }
}


// MARK: - 播放设置（横屏右侧栏）

/// 设置面板的呈现层：横屏从右侧滑出侧边栏，竖屏从中间弹出独立弹窗。
/// 不再使用 `.sheet`，因为 iPhone 横屏的系统 sheet 会整屏盖住视频，用户明确要求
/// 「尽量减少对主界面的占用」。
private struct PlayerSettingsLayer: View {
    var insets: UIEdgeInsets
    var onClose: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)

                // 播放器只允许横屏（2026-11-26 五改）：设置固定从右侧滑出。
                PlayerSettingsPanel(onClose: onClose)
                    .frame(width: min(400, max(320, geo.size.width * 0.44)))
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
                    .shadow(color: .black.opacity(0.45), radius: 24, x: -8, y: 0)
                    .padding(.vertical, 8)
                    .padding(.trailing, max(8, max(insets.left, insets.right)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }
}

/// 所有设置统一成系统 `Form`：单选项用 `.menu` Picker，开关用 Toggle。
/// 不再自绘一排排胶囊 —— 与 iOS 设置页保持同一套交互和视觉。
private struct PlayerSettingsPanel: View {
    @EnvironmentObject private var host: PlaybackHost
    @EnvironmentObject private var store: AppStore
    var onClose: () -> Void

    @State private var sleepMinutes = 0
    @State private var audioIndex: Int32 = -1
    @State private var subtitleIndex: Int32 = -1

    private var episodes: [Episode] {
        host.request?.currentGroup?.episodes ?? []
    }

    private var groupBinding: Binding<Int> {
        Binding(get: { host.request?.groupIndex ?? 0 },
                set: { host.select(groupIndex: $0, episodeIndex: 0) })
    }

    private var episodeBinding: Binding<Int> {
        Binding(get: { host.request?.episodeIndex ?? 0 },
                set: { index in
                    guard let req = host.request else { return }
                    host.select(groupIndex: req.groupIndex, episodeIndex: index)
                })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("播放设置")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                Spacer()
                Button("完成", action: onClose)
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 8)

            Form {
                Section {
                    if let req = host.request {
                        if req.groups.count > 1 {
                            Picker("线路", selection: groupBinding) {
                                ForEach(Array(req.groups.enumerated()), id: \.offset) { index, group in
                                    Text(group.from).tag(index)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        Picker("剧集", selection: episodeBinding) {
                            ForEach(Array(episodes.enumerated()), id: \.offset) { index, episode in
                                Text(episode.name).tag(index)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(episodes.isEmpty)
                    } else {
                        Text("当前没有可切换的剧集")
                            .foregroundStyle(AppTheme.tertiary)
                    }
                } header: {
                    Text("选集")
                }

                // 投屏时画面由电视端决定，画幅选择没有任何意义 —— 直接不显示（2026-12-01）。
                if !host.isCasting {
                    Section {
                        Picker("画幅", selection: $host.aspectMode) {
                            ForEach(PlaybackHost.AspectMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(host.engineKind == .vlc)
                    } header: {
                        Text("画面")
                    } footer: {
                        if host.engineKind == .vlc {
                            Text("VLC 内核按完整画面显示")
                        }
                    }
                }

                if host.engineKind == .vlc {
                    Section {
                        Picker("音轨", selection: $audioIndex) {
                            ForEach(host.audioTracks, id: \.index) { track in
                                Text(track.name).tag(track.index)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(host.audioTracks.isEmpty)
                        .onChangeCompat(of: audioIndex) { index in
                            if index >= 0 { host.selectAudioTrack(index) }
                        }

                        Picker("字幕", selection: $subtitleIndex) {
                            Text("关闭").tag(Int32(-1))
                            ForEach(host.subtitleTracks, id: \.index) { track in
                                Text(track.name).tag(track.index)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(host.subtitleTracks.isEmpty)
                        .onChangeCompat(of: subtitleIndex) { index in
                            host.selectSubtitleTrack(index)
                        }
                    } header: {
                        Text("声音与字幕")
                    }
                }

                Section {
                    Picker("关闭时间", selection: $sleepMinutes) {
                        Text("关闭").tag(0)
                        ForEach([15, 30, 45, 60], id: \.self) { minutes in
                            Text("\(minutes) 分钟").tag(minutes)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChangeCompat(of: sleepMinutes) { minutes in
                        if minutes == 0 {
                            host.cancelSleepTimer()
                        } else {
                            host.setSleepTimer(minutes: minutes)
                        }
                    }
                    if let deadline = host.sleepDeadline {
                        HStack {
                            Text("剩余时间")
                            Spacer()
                            Text(TitleMeta.durationText(deadline.timeIntervalSinceNow))
                        }
                            .foregroundStyle(AppTheme.tertiary)
                        Button("取消定时关闭", role: .destructive) {
                            host.cancelSleepTimer()
                            sleepMinutes = 0
                        }
                    }
                } header: {
                    Text("定时关闭")
                }

                Section {
                    Toggle("自动连播", isOn: $store.settings.autoNext)
                    Toggle("自动续播", isOn: $store.settings.autoResume)
                    Toggle("自动跳过广告", isOn: $store.settings.skipAd)
                    if store.settings.skipAd {
                        Toggle("本机过滤代理", isOn: $store.settings.adFilterProxy)
                    }
                } header: {
                    Text("播放行为")
                } footer: {
                    Text("连播、续播与跳过广告立即生效；广告过滤代理的改动从下一次起播开始生效。")
                }

                Section {
                    Toggle("保持屏幕常亮", isOn: $store.settings.keepAwake)
                    // 投屏遥控页的状态行本来就常驻，这个开关在投屏下没有作用对象 —— 隐藏。
                    if !host.isCasting {
                        Toggle("常驻时间与电量", isOn: $store.settings.playerStatusPersistent)
                    }
                } header: {
                    Text("显示")
                } footer: {
                    if host.isCasting {
                        Text("投屏时状态行常驻显示。")
                    } else {
                        Text("常驻时间与电量：控件隐藏后，顶部仍显示时间、电量与网速。")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .compatScrollContentBackgroundHidden()
            .background(AppTheme.background)
            .tint(AppTheme.accent)
        }
        .background(AppTheme.background)
        .onAppear {
            audioIndex = host.audioTracks.first?.index ?? -1
            subtitleIndex = -1
            sleepMinutes = 0
        }
        .onChangeCompat(of: host.sleepDeadline) { deadline in
            if deadline == nil { sleepMinutes = 0 }
        }
        .onChangeCompat(of: store.settings.keepAwake) { enabled in
            // 播放中切换要立刻生效，不能等下一次播放。
            guard host.isPlaying else { return }
            UIApplication.shared.isIdleTimerDisabled = enabled
        }
        .onChangeCompat(of: store.settings) { _ in store.saveSettings() }
    }
}

// MARK: - 广告跳过胶囊

/// 「已跳过广告 12s · 撤销」。
/// 单独成视图而不是直接内联在播放器里：`PlaybackHost` 是 `EnvironmentObject`，
/// 嵌套的 `AdSkipEngine` 变化不会让播放器整屏重算 —— 这里用 `@ObservedObject`
/// 只让这颗胶囊自己刷新，避免全屏播放器每跳一次广告就重建一次。
private struct AdSkipTipPill: View {
    @ObservedObject var engine: AdSkipEngine

    var body: some View {
        if let tip = engine.tip {
            HStack(spacing: 10) {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.85))
                Text("已跳过广告 \(tip.seconds)s")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.9))
                Button {
                    engine.undo()
                } label: {
                    Text("撤销")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.62)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .transition(.opacity.combined(with: .move(edge: .top)))
            .animation(.easeOut(duration: 0.2), value: tip.id)
        }
    }
}

// MARK: - 播放器常驻状态行（时间 + 电量 + 网速）

/// 播放器最上方的状态行（2026-11-29 用户要求）：
/// - 时间 + 电量**始终**在顶部中央显示（播放器里系统状态栏已隐藏，这里是唯一的状态来源）；
/// - **网速只在传入 `speed` 时显示** —— 由调用方决定时机（控件激活 / 加载卡缓冲），
///   正常播放且控件隐藏时不传，就不会打扰。
/// 用 `TimelineView` 每 30 秒刷新一次时间；电量变化走系统通知，不需要常驻计时器。
struct PlayerStatusRow: View {
    /// 网速文案（"1.2 MB/s"）。空串 = 不显示。
    var speed: String = ""

    @State private var batteryLevel: Float = -1
    @State private var batteryState: UIDevice.BatteryState = .unknown

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 10) {
                Text(Self.timeFormatter.string(from: context.date))
                    .monospacedDigit()
                if batteryLevel >= 0 {
                    HStack(spacing: 3) {
                        Image(systemName: batterySymbol)
                            .font(.system(size: 14, weight: .medium))
                        Text("\(Int((batteryLevel * 100).rounded()))%")
                            .monospacedDigit()
                    }
                }
                if !speed.isEmpty {
                    Text(speed)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .font(.system(size: AppTheme.fsBadge, weight: .medium))
            .foregroundStyle(.white.opacity(0.78))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.black.opacity(0.38)))
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            refreshBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            refreshBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            refreshBattery()
        }
    }

    private var batterySymbol: String {
        if batteryState == .charging || batteryState == .full { return "battery.100.bolt" }
        switch batteryLevel {
        case ..<0.13: return "battery.0"
        case ..<0.38: return "battery.25"
        case ..<0.63: return "battery.50"
        case ..<0.88: return "battery.75"
        default: return "battery.100"
        }
    }

    private func refreshBattery() {
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
    }
}
