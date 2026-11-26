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
/// ★2026-11-26 第二批改版（用户要求「UI 大调」「杂项全进右下角设置」「横竖屏都要适配系统栏」）：
/// 1. **控件只剩最常用的四项**：返回、播放/暂停、进度、右下角设置。
///    选集 / 倍速 / 画幅 / 音轨 / 字幕 / 定时关闭 / 播放选项 全部搬进 `PlayerPanelSheet`。
/// 2. **手势与按钮彻底分层**：点按、双击、横滑只挂在最底下那层透明 `interactionLayer` 上，
///    控件层不挂任何容器手势。旧实现把 `.onTapGesture` / `.gesture(DragGesture)` 直接挂在
///    ZStack 上，控件在同一个容器里 → 按钮点击经常被容器手势吃掉，表现就是「点不出来」。
/// 3. **安全区手动让位**：根部 `.ignoresSafeArea()` 拿到整屏尺寸，再用
///    `OrientationManager.windowInsets`（keyWindow 的真实 insets）自己算 padding。
///    竖屏让开状态栏与 Home 指示条，横屏让开刘海与底部指示条，两套值分开算。
struct PlayerScreen: View {
    @EnvironmentObject private var host: PlaybackHost
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showPanel = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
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
                    controls(landscape: landscape,
                             padTop: padTop, padBottom: padBottom, padSide: padSide)
                        .transition(.opacity)
                }

                // 广告跳过胶囊：与控件显隐无关，跳过就必须让人看得见（且能撤销）。
                // 只占顶部一条，不整屏吃点击。
                AdSkipTipPill(engine: host.adSkip)
                    .padding(.top, padTop + 46)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            // ★竖屏显示系统状态栏 / 横屏隐藏（用户 2026-11-26 定稿）。
            //   Home 指示条一律保留并靠 padding 让位 —— 用户要求「适配系统导航条与菜单栏」，
            //   藏起来既不美观也会让底部控件贴着屏幕物理边缘。
            .statusBarHidden(landscape)
            .persistentSystemOverlays(.visible)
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
        .sheet(isPresented: $showPanel) {
            PlayerPanelSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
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

    /// 点一下显隐控件；双击左右快进快退；横滑按屏宽映射总时长的 ±30%。
    /// **只有这一层吃手势** —— 它铺在最底下，控件层不受影响。
    private func interactionLayer(in size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { toggleControls() }
            .onTapGesture(count: 2, coordinateSpace: .local) { location in
                guard store.settings.doubleTapSeek, host.duration > 0 else { return }
                let forward = location.x > size.width / 2
                let delta = Double(forward ? store.settings.seekForward : -store.settings.seekBackward)
                host.skip(delta)
                showHint(forward ? "快进 \(Int(delta)) 秒" : "快退 \(Int(-delta)) 秒")
            }
            .gesture(
                DragGesture(minimumDistance: 44)
                    .onEnded { value in
                        guard host.duration > 0 else { return }
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.6 else { return }
                        let ratio = value.translation.width / max(1, size.width)
                        host.skip(Double(ratio) * 0.3 * host.duration)
                    }
            )
    }

    // MARK: 控件

    private func controls(landscape: Bool,
                          padTop: CGFloat, padBottom: CGFloat, padSide: CGFloat) -> some View {
        VStack(spacing: 0) {
            topBar(landscape: landscape)
                .padding(.horizontal, padSide)
                .padding(.top, padTop)

            Spacer(minLength: 0)

            centerControls

            Spacer(minLength: 0)

            bottomBar(landscape: landscape)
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

    /// 顶栏：左**返回**（只收起全屏，不进小窗）、中间标题、右**画中画 / 横竖屏 / AirPlay**。
    private func topBar(landscape: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                collapseToApp()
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

            Spacer(minLength: 8)

            Button {
                togglePiP()
            } label: {
                iconCircle("pip.enter", size: 15, dimmed: host.engineKind != .av,
                           symbol: host.isPiPActive ? "pip.exit" : "pip.enter")
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-pip")
            .accessibilityLabel(host.isPiPActive ? "退出画中画" : "画中画")

            Button {
                OrientationManager.shared.togglePlayer(currentlyLandscape: landscape)
                scheduleHide()
            } label: {
                iconCircle(landscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate",
                           size: 15)
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-rotate")
            .accessibilityLabel(landscape ? "切到竖屏" : "切到横屏")

            if host.engineKind == .av {
                AirPlayButton()
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }
        }
    }

    private func iconCircle(_ fallback: String, size: CGFloat,
                            dimmed: Bool = false, symbol: String? = nil) -> some View {
        Image(systemName: symbol ?? fallback)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(dimmed ? Color.white.opacity(0.35) : Color.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(Color.black.opacity(0.35)))
            .contentShape(Circle())
    }

    /// 中间只留三个：快退 / 播放暂停 / 快进。其余全在右下角设置里。
    private var centerControls: some View {
        HStack(spacing: landscapeSpacing) {
            seekButton(forward: false)
            playPauseButton
            seekButton(forward: true)
        }
    }

    private var landscapeSpacing: CGFloat { 48 }

    private func seekButton(forward: Bool) -> some View {
        let seconds = forward ? store.settings.seekForward : store.settings.seekBackward
        return Button {
            host.skip(Double(forward ? seconds : -seconds))
            showHint(forward ? "快进 \(seconds) 秒" : "快退 \(seconds) 秒")
            scheduleHide()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: forward ? "goforward" : "gobackward")
                    .font(.system(size: 21, weight: .medium))
                Text("\(seconds)s").font(.system(size: 9, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: 52, height: 52)
            .contentShape(Rectangle())
        }
        .pressable(0.9)
        .accessibilityIdentifier(forward ? "player-forward" : "player-backward")
        .accessibilityLabel(forward ? "快进 \(seconds) 秒" : "快退 \(seconds) 秒")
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
                .background(Circle().fill(Color.black.opacity(0.34)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .pressable(0.9)
        .accessibilityIdentifier("player-playpause")
        .accessibilityLabel(host.isPlaying ? "暂停" : "播放")
    }

    /// 底栏：时间 + 进度条 + 右下角**设置**（所有杂项的唯一入口）。
    private func bottomBar(landscape: Bool) -> some View {
        VStack(spacing: landscape ? 6 : 8) {
            if host.duration > 0 {
                scrubBar
            } else {
                HStack {
                    ProgressView().controlSize(.small).tint(.white)
                    Spacer()
                }
                .frame(height: 24)
            }

            HStack(spacing: 10) {
                if let deadline = host.sleepDeadline {
                    Button {
                        host.cancelSleepTimer()
                        dialogs.showToast("已取消定时关闭")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "moon.zzz.fill").font(.system(size: 10))
                            Text(TitleMeta.durationText(deadline.timeIntervalSinceNow))
                                .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                    }
                    .pressable(0.92)
                    .accessibilityLabel("取消定时关闭")
                }

                Spacer(minLength: 0)

                Button {
                    showPanel = true
                    hideTask?.cancel()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                        Text("设置")
                            .font(.system(size: AppTheme.fsLabel, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                    .contentShape(Capsule())
                }
                .pressable(0.92)
                .accessibilityIdentifier("player-settings")
                .accessibilityLabel("播放设置")
            }
        }
    }

    private var scrubBar: some View {
        VStack(spacing: 1) {
            GeometryReader { geo in
                let progress = host.duration > 0
                    ? min(1, max(0, (scrubbing ? scrubValue : host.position) / host.duration)) : 0
                let bufferProgress = host.duration > 0
                    ? min(1, max(0, host.buffered / host.duration)) : 0

                // 拖动时在进度条上方浮出画面预览；VLC 没有帧生成器，取不到就不显示空框。
                if scrubbing, let previewImage {
                    Image(uiImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 160, height: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                        .position(x: min(max(80, geo.size.width * progress), max(80, geo.size.width - 80)),
                                  y: -36)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2)).frame(height: 3)
                    Capsule().fill(Color.white.opacity(0.32))
                        .frame(width: geo.size.width * bufferProgress, height: 3)
                    Capsule().fill(AppTheme.accent)
                        .frame(width: geo.size.width * progress, height: 3)
                    Circle()
                        .fill(AppTheme.accent)
                        .frame(width: scrubbing ? 14 : 10, height: scrubbing ? 14 : 10)
                        .offset(x: geo.size.width * progress - (scrubbing ? 7 : 5))
                }
                .frame(height: 26)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            scrubbing = true
                            hideTask?.cancel()
                            let ratio = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            scrubValue = ratio * host.duration
                            requestPreview(at: scrubValue)
                        }
                        .onEnded { value in
                            let ratio = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            host.seek(to: ratio * host.duration)
                            scrubbing = false
                            previewTask?.cancel()
                            previewImage = nil
                            previewBucket = nil
                            scheduleHide()
                        }
                )
            }
            .frame(height: 26)

            HStack {
                Text(TitleMeta.durationText(scrubbing ? scrubValue : host.position))
                Spacer()
                Text("-\(TitleMeta.durationText(max(0, host.duration - (scrubbing ? scrubValue : host.position))))")
            }
            .font(.system(size: AppTheme.fsBadge, weight: .medium))
            .foregroundStyle(.white.opacity(0.62))
            .allowsHitTesting(false)
        }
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
                Button("返回") { host.collapse() }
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

    /// 左上「返回」= 只收起全屏，**不进画中画**（用户 2026-11-26 明确要求两者分开）。
    private func collapseToApp() {
        // 从 PiP 里返回时，先把悬浮窗收掉，否则会出现「App 里一个、悬浮窗里还一个」。
        if host.isPiPActive { PiPPresenter.shared.stop() }
        host.collapse()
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

// MARK: - 播放设置面板（所有杂项的唯一入口）

/// 右下角「设置」弹出的面板：选集 / 倍速 / 画幅 / 音轨 / 字幕 / 定时关闭 / 播放选项。
/// ★用户 2026-11-26 要求：「杂七杂八的东西都在右下角设置里切换，别的不要显示在播放器控件上」。
struct PlayerPanelSheet: View {
    @EnvironmentObject private var host: PlaybackHost
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    private let sleeps = [15, 30, 45, 60]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    episodeSection
                    section("播放速度") { speedRow }
                    section("画幅") { aspectRow }
                    if host.engineKind == .vlc {
                        audioSection
                        subtitleSection
                    }
                    section("定时关闭") { sleepRow }
                    section("播放") {
                        VStack(spacing: 0) {
                            SettingRow(icon: "forward.end", title: "自动连播",
                                       accessory: .toggle($store.settings.autoNext))
                            RowDivider()
                            SettingRow(icon: "clock.arrow.circlepath", title: "自动续播",
                                       accessory: .toggle($store.settings.autoResume))
                            RowDivider()
                            SettingRow(icon: "moon.zzz", title: "保持屏幕常亮",
                                       accessory: .toggle($store.settings.keepAwake))
                        }
                        .background(RoundedRectangle(cornerRadius: AppTheme.radius).fill(AppTheme.surface))
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle("播放设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(AppTheme.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                }
            }
            .onChange(of: store.settings) { _, _ in store.saveSettings() }
        }
    }

    // MARK: 选集

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("选集")
                    .font(.system(size: AppTheme.fsCaption, weight: .medium))
                    .foregroundStyle(AppTheme.tertiary)
                Spacer()
                if let group = host.request?.currentGroup {
                    Text("共 \(group.episodes.count) 集")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                }
            }

            if let req = host.request {
                VStack(alignment: .leading, spacing: 12) {
                    // 线路（多组时才有）
                    if req.groups.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(req.groups.enumerated()), id: \.offset) { index, group in
                                    ChipView(title: group.from, isSelected: req.groupIndex == index) {
                                        host.select(groupIndex: index, episodeIndex: 0)
                                    }
                                }
                            }
                            .padding(.horizontal, 1)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 68, maximum: 100), spacing: 8)],
                              spacing: 8) {
                        if let group = req.currentGroup {
                            ForEach(Array(group.episodes.enumerated()), id: \.element.id) { index, episode in
                                let selected = req.episodeIndex == index
                                Button {
                                    host.select(groupIndex: req.groupIndex, episodeIndex: index)
                                    dismiss()
                                } label: {
                                    Text(episode.name)
                                        .font(.system(size: AppTheme.fsLabel,
                                                      weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? Color.white : AppTheme.text)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(RoundedRectangle(cornerRadius: 7)
                                            .fill(selected ? AppTheme.accent : AppTheme.surface))
                                }
                                .pressable(0.94)
                                .accessibilityIdentifier("panel-episode-\(index)")
                                .accessibilityLabel(episode.name)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: AppTheme.radius).fill(AppTheme.surfaceRaised))
            } else {
                Text("当前没有可切换的剧集")
                    .font(.system(size: AppTheme.fsLabel))
                    .foregroundStyle(AppTheme.tertiary)
            }
        }
        .accessibilityIdentifier("panel-episodes")
    }

    // MARK: 倍速

    private var speedRow: some View {
        HStack(spacing: 8) {
            ForEach(rates, id: \.self) { rate in
                let selected = abs(host.rate - rate) < 0.001
                Button {
                    host.setRate(rate)
                    store.settings.preferredRate = rate
                    store.saveSettings()
                } label: {
                    Text(rate == 1.0 ? "1×" : String(format: "%g×", rate))
                        .font(.system(size: AppTheme.fsLabel, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .white : AppTheme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(selected ? AppTheme.accent : AppTheme.surfaceRaised))
                }
                .pressable(0.92)
                .accessibilityLabel("倍速 \(rate == 1.0 ? "1" : String(format: "%g", rate)) 倍")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: 画幅

    private var aspectRow: some View {
        HStack(spacing: 8) {
            ForEach(PlaybackHost.AspectMode.allCases, id: \.self) { mode in
                let selected = host.aspectMode == mode
                Button {
                    host.aspectMode = mode
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: AppTheme.fsLabel, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .white : AppTheme.secondary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(selected ? AppTheme.accent : AppTheme.surfaceRaised))
                }
                .pressable(0.92)
                .disabled(host.engineKind == .vlc)
                .opacity(host.engineKind == .vlc ? 0.4 : 1)
                .accessibilityLabel("画幅 \(mode.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if host.engineKind == .vlc {
                Text("VLC 内核按完整画面显示")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: 音轨 / 字幕（仅 VLC）

    private var audioSection: some View {
        section("音轨") {
            HStack(spacing: 8) {
                ForEach(host.audioTracks, id: \.index) { track in
                    Button {
                        host.selectAudioTrack(track.index)
                    } label: {
                        Text(track.name)
                            .font(.system(size: AppTheme.fsLabel))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(AppTheme.surfaceRaised))
                    }
                    .pressable(0.92)
                    .accessibilityLabel("音轨 \(track.name)")
                }
            }
        }
    }

    private var subtitleSection: some View {
        section("字幕") {
            HStack(spacing: 8) {
                Button {
                    host.selectSubtitleTrack(-1)
                } label: {
                    Text("关闭")
                        .font(.system(size: AppTheme.fsLabel))
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(AppTheme.surfaceRaised))
                }
                .pressable(0.92)
                .accessibilityLabel("关闭字幕")
                ForEach(host.subtitleTracks, id: \.index) { track in
                    Button {
                        host.selectSubtitleTrack(track.index)
                    } label: {
                        Text(track.name)
                            .font(.system(size: AppTheme.fsLabel))
                            .foregroundStyle(AppTheme.text)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(AppTheme.surfaceRaised))
                    }
                    .pressable(0.92)
                    .accessibilityLabel("字幕 \(track.name)")
                }
            }
        }
    }

    // MARK: 定时关闭

    private var sleepRow: some View {
        HStack(spacing: 8) {
            ForEach(sleeps, id: \.self) { minutes in
                Button {
                    host.setSleepTimer(minutes: minutes)
                    dismiss()
                } label: {
                    Text("\(minutes) 分")
                        .font(.system(size: AppTheme.fsLabel))
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(AppTheme.surfaceRaised))
                }
                .pressable(0.92)
                .accessibilityLabel("定时关闭 \(minutes) 分钟")
            }
            if let deadline = host.sleepDeadline {
                Text("剩余 \(TitleMeta.durationText(deadline.timeIntervalSinceNow))")
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.accent)
                Button("取消") { host.cancelSleepTimer() }
                    .font(.system(size: AppTheme.fsLabel))
                    .foregroundStyle(AppTheme.red)
            }
        }
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
            content()
        }
    }
}

// MARK: - 迷你播放条

struct MiniPlayerBar: View {
    @EnvironmentObject private var host: PlaybackHost

    var body: some View {
        if let req = host.request {
            HStack(spacing: 10) {
                Button {
                    host.presentFull()
                } label: {
                    HStack(spacing: 10) {
                        PosterImage(urlString: req.movie.pic, cornerRadius: 6)
                            .frame(width: 42, height: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.title)
                                .font(.system(size: AppTheme.fsBody, weight: .semibold))
                                .foregroundStyle(AppTheme.text)
                                .lineLimit(1)
                            Text(host.episodeTitle.isEmpty ? "继续播放" : host.episodeTitle)
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开播放器，\(host.title)，\(host.episodeTitle.isEmpty ? "继续播放" : host.episodeTitle)")

                Button {
                    host.togglePlay()
                } label: {
                    Image(systemName: host.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .frame(width: 36, height: 36)
                }
                .pressable(0.9)
                .accessibilityLabel(host.isPlaying ? "暂停" : "播放")

                Button {
                    host.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiary)
                        .frame(width: 32, height: 32)
                }
                .pressable(0.9)
                .accessibilityLabel("关闭播放")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) {
                Rectangle().fill(AppTheme.divider).frame(height: 0.5)
            }
        }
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
