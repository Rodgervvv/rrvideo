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

struct PlayerScreen: View {
    @EnvironmentObject private var host: PlaybackHost
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showEpisodes = false
    @State private var showSettings = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hintText: String?
    @State private var hintTask: Task<Void, Never>?
    @State private var showAudioTracks = false
    @State private var showSubtitleTracks = false
    /// 画中画起停由 `PiPPresenter` 回写，这里只用于换图标与 toast
    @State private var pipError: String?

    var body: some View {
        // ★不再对根部 `.ignoresSafeArea()`（2026-11-26）：竖屏下要显示系统状态栏，
        //   控件必须落在安全区内，否则标题会被状态栏压住。
        //   黑底与画面各自 `.ignoresSafeArea()`，仍然铺满整屏。
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            // GeometryReader（不忽略安全区）拿到的是「扣掉刘海/状态栏」的尺寸，
            // 画幅换算要用真实屏幕尺寸，所以自己补回去。
            let screen = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                                height: geo.size.height + insets.top + insets.bottom)
            let landscape = screen.width > screen.height

            ZStack {
                Color.black.ignoresSafeArea()

                videoSurface(in: screen)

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
                    controls(in: screen, landscape: landscape)
                        .transition(.opacity)
                }

                // 广告跳过胶囊：与控件显隐无关，跳过就必须让人看得见（且能撤销）
                AdSkipTipPill(engine: host.adSkip)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 74)
                    .allowsHitTesting(host.adSkip.tip != nil)
            }
            .contentShape(Rectangle())
            .onTapGesture { toggleControls() }
            .onTapGesture(count: 2, coordinateSpace: .local) { location in
                guard store.settings.doubleTapSeek, host.duration > 0 else { return }
                let forward = location.x > screen.width / 2
                let delta = Double(forward ? store.settings.seekForward : -store.settings.seekBackward)
                host.skip(delta)
                showHint(forward ? "快进 \(Int(delta)) 秒" : "快退 \(Int(-delta)) 秒")
            }
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        guard host.duration > 0 else { return }
                        if abs(value.translation.width) > abs(value.translation.height) {
                            // 横向滑动按屏幕宽度映射为总时长的 ±15%
                            let ratio = value.translation.width / max(1, screen.width)
                            host.skip(Double(ratio) * 0.3 * host.duration)
                        }
                    }
            )
            // ★竖屏显示系统状态栏 / 横屏隐藏（用户 2026-11-26 明确要求）。
            //   用几何判断而不是 OrientationManager，避免旋转动画期间来回跳。
            .statusBarHidden(landscape)
            .persistentSystemOverlays(landscape ? .hidden : .visible)
        }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .onAppear {
            scheduleHide()
            host.saveProgress(force: true)
            // ★默认横屏的请求必须在**播放页已经上屏之后**发。`start()` 里发的那次
            //   会被系统拒绝（topmost VC 还是一级页面），日志原文「所有已请求的方向均不受
            //   视图控制器支持。已请求：landscapeRight；受支持：portrait」。
            //   这里带重试地补发，直到真的转过去。
            OrientationManager.shared.ensurePlayerLandscape()
        }
        .onDisappear {
            host.saveProgress(force: true)
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showEpisodes) {
            EpisodePickerSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSettings) {
            PlayerSettingsSheet()
                .presentationDetents([.height(430), .large])
        }
        .confirmationDialog("选择音轨", isPresented: $showAudioTracks, titleVisibility: .visible) {
            ForEach(host.audioTracks, id: \.index) { track in
                Button(track.name) { host.selectAudioTrack(track.index) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("选择字幕", isPresented: $showSubtitleTracks, titleVisibility: .visible) {
            Button("关闭字幕") { host.selectSubtitleTrack(-1) }
            ForEach(host.subtitleTracks, id: \.index) { track in
                Button(track.name) { host.selectSubtitleTrack(track.index) }
            }
            Button("取消", role: .cancel) {}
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

    // MARK: 控件

    private func controls(in size: CGSize, landscape: Bool) -> some View {
        VStack(spacing: 0) {
            topBar(landscape: landscape)
                .padding(.horizontal, 14)
                .padding(.top, 8)

            Spacer()

            centerControls

            Spacer()

            bottomBar
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .background(
            LinearGradient(stops: [
                .init(color: .black.opacity(0.62), location: 0),
                .init(color: .clear, location: 0.24),
                .init(color: .clear, location: 0.66),
                .init(color: .black.opacity(0.78), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
    }

    /// 顶栏：左上**返回**（收起全屏，回竖屏迷你条），右上**画中画**（系统悬浮窗）+
    /// 方向切换 + AirPlay。
    /// ★2026-11-26 用户要求：「左上角返回默认不启用小窗模式，小窗模式单独在右上角放置 icon」。
    ///   所以「播放」与「悬浮窗」是两个独立动作：返回 = `collapse()`（只回 App），
    ///   悬浮窗 = `PiPPresenter.shared.start()`（离开 App 也是这个视频）。
    private func topBar(landscape: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                collapseToApp()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.black.opacity(0.35)))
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
            Spacer()

            if let deadline = host.sleepDeadline {
                Button {
                    host.cancelSleepTimer()
                    dialogs.showToast("已取消定时关闭")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "moon.zzz.fill").font(.system(size: 10))
                        Text(TitleMeta.durationText(deadline.timeIntervalSinceNow))
                            .font(.system(size: AppTheme.fsBadge, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.4)))
                }
                .pressable(0.92)
            }

            Button {
                togglePiP()
            } label: {
                Image(systemName: host.isPiPActive ? "pip.exit" : "pip.enter")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(host.engineKind == .av ? .white : .white.opacity(0.35))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-pip")
            .accessibilityLabel(host.isPiPActive ? "退出画中画" : "画中画")

            Button {
                OrientationManager.shared.togglePlayer(currentlyLandscape: landscape)
                scheduleHide()
            } label: {
                Image(systemName: landscape ? "rectangle.portrait.rotate"
                                            : "rectangle.landscape.rotate")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }
            .pressable(0.9)
            .accessibilityIdentifier("player-rotate")
            .accessibilityLabel(landscape ? "切到竖屏" : "切到横屏")

            if host.engineKind == .av {
                AirPlayButton()
                    .frame(width: 36, height: 36)
            }
        }
    }

    private var centerControls: some View {
        HStack(spacing: 44) {
            Button {
                host.previousEpisode()
                scheduleHide()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(host.canPrevious ? .white : .white.opacity(0.28))
            }
            .disabled(!host.canPrevious)

            Button {
                host.togglePlay()
                scheduleHide()
            } label: {
                Image(systemName: host.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(Color.black.opacity(0.32)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            }
            .pressable(0.9)

            Button {
                host.nextEpisode()
                scheduleHide()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(host.canNext ? .white : .white.opacity(0.28))
            }
            .disabled(!host.canNext)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if host.duration > 0 {
                scrubBar
            } else {
                HStack { ProgressView().controlSize(.small).tint(.white); Spacer() }
                    .frame(height: 30)
            }

            HStack(spacing: 0) {
                playerButton(icon: "rectangle.stack", title: "选集") {
                    showEpisodes = true
                }
                playerButton(icon: "speedometer", title: rateTitle) {
                    showSettings = true
                }
                playerButton(icon: "waveform", title: "音轨") {
                    if host.engineKind == .vlc {
                        showAudioTracks = true
                    } else {
                        dialogs.showToast("当前为系统内核，音轨由系统自动选择")
                    }
                }
                playerButton(icon: "captions.bubble", title: "字幕") {
                    if host.engineKind == .vlc {
                        showSubtitleTracks = true
                    } else {
                        dialogs.showToast("当前为系统内核，暂不支持外挂字幕")
                    }
                }
                playerButton(icon: "aspectratio", title: host.aspectMode.rawValue) {
                    cycleAspect()
                }
                playerButton(icon: "gearshape", title: "设置") {
                    showSettings = true
                }
            }
        }
    }

    private func playerButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium))
                Text(title).font(.system(size: 9))
            }
            .foregroundStyle(.white.opacity(0.9))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .pressable(0.9)
    }

    private var rateTitle: String {
        host.rate == 1.0 ? "倍速" : String(format: "%g×", host.rate)
    }

    private var scrubBar: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                let progress = host.duration > 0 ? min(1, max(0, (scrubbing ? scrubValue : host.position) / host.duration)) : 0
                let bufferProgress = host.duration > 0 ? min(1, max(0, host.buffered / host.duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2)).frame(height: 3)
                    Capsule().fill(Color.white.opacity(0.32))
                        .frame(width: geo.size.width * bufferProgress, height: 3)
                    Capsule().fill(AppTheme.accent)
                        .frame(width: geo.size.width * progress, height: 3)
                    Circle()
                        .fill(AppTheme.accent)
                        .frame(width: scrubbing ? 13 : 9, height: scrubbing ? 13 : 9)
                        .offset(x: geo.size.width * progress - (scrubbing ? 6.5 : 4.5))
                }
                .frame(height: 26)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            scrubbing = true
                            let ratio = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            scrubValue = ratio * host.duration
                        }
                        .onEnded { value in
                            let ratio = min(1, max(0, value.location.x / max(1, geo.size.width)))
                            host.seek(to: ratio * host.duration)
                            scrubbing = false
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
        if controlsVisible { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard host.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.25)) { controlsVisible = false }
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

    private func cycleAspect() {
        guard host.engineKind == .av else {
            dialogs.showToast("VLC 内核按完整画面显示")
            return
        }
        let modes = PlaybackHost.AspectMode.allCases
        guard let index = modes.firstIndex(of: host.aspectMode) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            host.aspectMode = modes[(index + 1) % modes.count]
        }
        dialogs.showToast("画幅：\(host.aspectMode.rawValue)")
    }
}

// MARK: - 选集

struct EpisodePickerSheet: View {
    @EnvironmentObject private var host: PlaybackHost
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let req = host.request {
                    if req.groups.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(req.groups.enumerated()), id: \.offset) { index, group in
                                    ChipView(title: group.from, isSelected: req.groupIndex == index) {
                                        host.select(groupIndex: index, episodeIndex: 0)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.vertical, 10)
                    }

                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68, maximum: 96), spacing: 8)], spacing: 8) {
                            if let group = host.request?.currentGroup {
                                ForEach(Array(group.episodes.enumerated()), id: \.element.id) { index, episode in
                                    let selected = host.request?.episodeIndex == index
                                    Button {
                                        host.select(groupIndex: host.request?.groupIndex ?? 0, episodeIndex: index)
                                        dismiss()
                                    } label: {
                                        Text(episode.name)
                                            .font(.system(size: AppTheme.fsLabel, weight: selected ? .semibold : .regular))
                                            .foregroundStyle(selected ? Color.white : AppTheme.text)
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 9)
                                            .background(RoundedRectangle(cornerRadius: 7)
                                                .fill(selected ? AppTheme.accent : AppTheme.surface))
                                    }
                                    .pressable(0.94)
                                }
                            }
                        }
                        .padding(16)
                    }
                } else {
                    EmptyStateView(icon: "list.bullet", title: "没有选集", message: "当前没有可切换的剧集")
                }
            }
            .background(AppTheme.background)
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } }
            }
        }
    }
}

// MARK: - 播放设置侧栏

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var host: PlaybackHost
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    private let rates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    private let sleeps = [15, 30, 45, 60]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    section("倍速") {
                        HStack(spacing: 8) {
                            ForEach(rates, id: \.self) { rate in
                                Button {
                                    host.setRate(rate)
                                    store.settings.preferredRate = rate
                                    store.saveSettings()
                                } label: {
                                    Text(rate == 1.0 ? "1×" : String(format: "%g×", rate))
                                        .font(.system(size: AppTheme.fsLabel, weight: host.rate == rate ? .semibold : .regular))
                                        .foregroundStyle(host.rate == rate ? .white : AppTheme.secondary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(host.rate == rate ? AppTheme.accent : AppTheme.surfaceRaised))
                                }
                                .pressable(0.92)
                            }
                        }
                    }

                    section("画幅") {
                        HStack(spacing: 8) {
                            ForEach(PlaybackHost.AspectMode.allCases, id: \.self) { mode in
                                Button {
                                    host.aspectMode = mode
                                } label: {
                                    Text(mode.rawValue)
                                        .font(.system(size: AppTheme.fsLabel, weight: host.aspectMode == mode ? .semibold : .regular))
                                        .foregroundStyle(host.aspectMode == mode ? .white : AppTheme.secondary)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(host.aspectMode == mode ? AppTheme.accent : AppTheme.surfaceRaised))
                                }
                                .pressable(0.92)
                            }
                        }
                    }

                    section("定时关闭") {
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
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(AppTheme.surfaceRaised))
                                }
                                .pressable(0.92)
                            }
                            if host.sleepDeadline != nil {
                                Button("取消") { host.cancelSleepTimer() }
                                    .font(.system(size: AppTheme.fsLabel))
                                    .foregroundStyle(AppTheme.red)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                            }
                        }
                    }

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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
            .onChange(of: store.settings) { _, _ in store.saveSettings() }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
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

                Button {
                    host.togglePlay()
                } label: {
                    Image(systemName: host.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.text)
                        .frame(width: 36, height: 36)
                }
                .pressable(0.9)

                Button {
                    host.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiary)
                        .frame(width: 32, height: 32)
                }
                .pressable(0.9)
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
