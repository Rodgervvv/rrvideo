import SwiftUI
import AVKit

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

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(AppTheme.accent)
        view.prioritizesVideoDevices = true
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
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
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showPanel = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    /// 松手后的 seek 目标：seek 完成前保持滑块显示，避免「先弹回旧位置再跳过去」。
    @State private var seekHold: Double?
    @State private var seekHoldTask: Task<Void, Never>?
    @State private var dragSeekStart: Double?
    @State private var hintText: String?
    @State private var hintTask: Task<Void, Never>?
    @State private var previewImage: UIImage?
    @State private var previewTask: Task<Void, Never>?
    @State private var previewCache: [Int: UIImage] = [:]
    @State private var previewBucket: Int?
    /// ★窗口安全区必须是 `@State`，不能在 body 里现读 `OrientationManager.shared.windowInsets`。
    /// 原因：旋转瞬间 SwiftUI 会按**旧窗口**的安全区算一次布局，而 window 的 insets 要等
    /// 转场结束才更新；body 不会因此重算，于是横屏一直沿用竖屏的 l/r=0 →
    /// 左上返回键压在刘海下面（2026-11-26 截图实测：padSide 实际只有 16pt，应为 70pt）。
    @State private var safeInsets = UIEdgeInsets.zero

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

                videoSurface(in: screen)

                // ★手势层：**最底下**那层透明视图，只它吃点按/双击/横滑。
                //   控件层在它上面，按钮因此不会被容器手势抢走。
                interactionLayer(in: screen)
                    .ignoresSafeArea()

                if host.isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }

                if let error = host.errorText {
                    errorOverlay(error)
                }

                if let hint = hintText {
                    Text(hint)
                        .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                        .transition(.opacity)
                }

                if controlsVisible {
                    controls(padTop: padTop, padBottom: padBottom, padSide: padSide)
                        .transition(.opacity)
                }

                // 广告跳过胶囊：与控件显隐无关，跳过就必须让人看得见（且能撤销）。
                // 只占顶部一条，不整屏吃点击。
                AdSkipTipPill(engine: host.adSkip)
                    .padding(.top, padTop + 46)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                // 设置：固定横屏右侧侧边栏（2026-11-26 用户定稿）。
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
            // ★2026-11-26 用户定稿：**系统栏跟播放器控件同步显隐**。
            //   控件出现 → 状态栏 + Home 指示条一起出现；控件隐藏 → 一起隐藏。
            //   这样横屏也能看到时间/电量，不会在暂停时只剩一块黑。
            .statusBarHidden(!controlsVisible)
            .persistentSystemOverlays(controlsVisible ? .visible : .hidden)
            .onChange(of: controlsVisible) { _, _ in
                // 状态栏出现/消失会改变 top inset；等系统栏落地后重读一次。
                refreshInsets(stage: "controls")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    refreshInsets(stage: "controls settled")
                }
            }
            .onChange(of: host.recoveryNotice) { _, notice in
            guard let notice else { return }
            showHint(notice)
            host.consumeRecoveryNotice()
        }
        .onChange(of: geo.size) { _, newValue in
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
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .animation(.easeInOut(duration: 0.22), value: showPanel)
        .onAppear {
            scheduleHide()
            host.saveProgress(force: true)
            // ★默认横屏的请求必须在**播放页已经上屏之后**发。`start()` 里发的那次
            //   会被系统拒绝（topmost VC 还是一级页面），日志原文「所有已请求的方向均不受
            //   视图控制器支持。已请求：landscapeRight；受支持：portrait」。
            OrientationManager.shared.ensurePlayerLandscape()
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
            topBar
                .padding(.horizontal, padSide)
                .padding(.top, padTop)

            Spacer(minLength: 0)

            centerControls

            Spacer(minLength: 0)

            // 下方只留进度条（时间标签附在它下面）；设置/倍速都搬到右上角。
            scrubBar
                .padding(.horizontal, padSide)
                .padding(.bottom, padBottom)
        }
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
                if !host.episodeTitle.isEmpty {
                    Text(host.episodeTitle)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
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

            if host.engineKind == .av {
                AirPlayButton()
                    .frame(width: 44, height: 44)
                    .modifier(PlayerGlassCircle())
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
        .menuOrder(.fixed)
        .accessibilityIdentifier("player-speed")
        .accessibilityLabel("播放速度 \(rateLabel(host.rate))")
    }

    /// 中间只留播放/暂停。快进快退按钮已按 2026-11-26 定稿移除。
    private var centerControls: some View {
        playPauseButton
    }

    private var playPauseButton: some View {
        Button {
            host.togglePlay()
            scheduleHide()
        } label: {
            Image(systemName: host.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 27, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 66, height: 66)
                .modifier(PlayerGlassCircle())
                .contentShape(Circle())
        }
        .pressable(0.9)
        .accessibilityIdentifier("player-playpause")
        .accessibilityLabel(host.isPlaying ? "暂停" : "播放")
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
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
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
            .font(.system(size: AppTheme.fsBadge, weight: .medium))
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

    private func errorOverlay(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.7))
            Text("播放失败")
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                .foregroundStyle(.white)
            Text(message)
                .font(.system(size: AppTheme.fsLabel))
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            HStack(spacing: 10) {
                Button("重试") {
                    if let req = host.request { host.start(request: req) }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Capsule().fill(AppTheme.accent))
                Button("返回") { exitPlayback() }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
            }
            .pressable(0.94)
        }
        .padding(24)
    }

    // MARK: 交互

    /// 左上「返回」= **直接退出播放**（2026-11-26 用户定稿）：
    /// 停止内核、清空 request、收起全屏，不再回到 MiniPlayer/后台继续播。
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
            dialogs.showToast("当前为 VLC 内核，系统画中画只支持 AVPlayer")
            return
        }
        guard PiPPresenter.isSupported else {
            dialogs.showToast("此设备不支持系统画中画")
            return
        }
        PiPPresenter.shared.start()
        // 失败原因是异步回调，等一拍再读
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let error = PiPPresenter.shared.lastError, !PiPPresenter.shared.isActive {
                dialogs.showToast(error)
            }
        }
    }

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible { scheduleHide() } else { hideTask?.cancel() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard host.isPlaying, !showPanel, !scrubbing else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.25)) { controlsVisible = false }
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

    private func showHint(_ text: String) {
        hintTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { hintText = text }
        hintTask = Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.15)) { hintText = nil }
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

                if host.engineKind == .vlc {
                    Section {
                        Picker("音轨", selection: $audioIndex) {
                            ForEach(host.audioTracks, id: \.index) { track in
                                Text(track.name).tag(track.index)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(host.audioTracks.isEmpty)
                        .onChange(of: audioIndex) { _, index in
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
                        .onChange(of: subtitleIndex) { _, index in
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
                    .onChange(of: sleepMinutes) { _, minutes in
                        if minutes == 0 {
                            host.cancelSleepTimer()
                        } else {
                            host.setSleepTimer(minutes: minutes)
                        }
                    }
                    if let deadline = host.sleepDeadline {
                        LabeledContent("剩余时间",
                                       value: TitleMeta.durationText(deadline.timeIntervalSinceNow))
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
                    Toggle("保持屏幕常亮", isOn: $store.settings.keepAwake)
                } header: {
                    Text("播放")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .tint(AppTheme.accent)
        }
        .background(AppTheme.background)
        .onAppear {
            audioIndex = host.audioTracks.first?.index ?? -1
            subtitleIndex = -1
            sleepMinutes = 0
        }
        .onChange(of: host.sleepDeadline) { _, deadline in
            if deadline == nil { sleepMinutes = 0 }
        }
        .onChange(of: store.settings) { _, _ in store.saveSettings() }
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
