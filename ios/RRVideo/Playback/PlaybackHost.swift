import SwiftUI
import AVFoundation
import AVKit
import Combine
import MediaPlayer

/// 全局播放会话：唯一 AVPlayer，实例在全屏播放器与系统画中画之间共享。
/// 后续 VLC 兜底会以同一套状态接口接入（PlaybackEngine）。
@MainActor
final class PlaybackHost: ObservableObject {
    @Published private(set) var request: PlaybackRequest?
    @Published var isFullPlayerPresented = false
    /// 进入播放器的转场遮罩：先盖住详情页完成横屏，再让播放器上屏。
    @Published private(set) var isPlayerTransitioning = false
    /// 转屏超时导致播放器无法入场时，交给 RootView 统一弹窗。
    @Published private(set) var presentationError: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Float = 1.0
    @Published private(set) var errorText: String?
    @Published private(set) var episodeTitle: String = ""
    @Published private(set) var title: String = ""
    @Published var aspectMode: AspectMode = .fit
    @Published var sleepDeadline: Date?
    @Published private(set) var sleepRemaining: TimeInterval = 0
    /// 画中画是否在跑。由 `PiPPresenter.onChange` 回写，UI 据此换图标。
    @Published private(set) var isPiPActive = false
    /// 正在通过 AirPlay/外部屏幕播放。由 `isExternalPlaybackActive` KVO 驱动；
    /// UI 据此切换到**投屏专属控件**（遥控器页，不复用普通播放器，用户 2026-11-29 定稿）。
    @Published private(set) var isExternalPlayback = false
    /// 正在通过 DLNA 投屏（2026-12-01 新增）。与 AirPlay 的本质区别：
    /// 电视自己拉流，手机只发指令 —— 手机不被播放占用，可以听歌/刷抖音。
    @Published private(set) var isDLNACasting = false
    /// 当前 DLNA 接收端的名字（投屏遥控页展示用）。
    @Published private(set) var dlnaDeviceName = ""

    /// 任一投屏（AirPlay 或 DLNA）进行中。UI 据此切投屏遥控页。
    var isCasting: Bool { isExternalPlayback || isDLNACasting }
    /// 当前片源的分辨率（如「1920×1080」）。解析出片源并出画后由内核回填，
    /// 播放器顶栏展示，让用户一眼知道清晰度。
    @Published private(set) var resolution: String = ""
    /// 实时网速（"1.2 MB/s"）。只在「加载中 / 卡住缓冲 / 播放器控件激活」时由 UI 展示。
    @Published private(set) var speedText: String = ""
    /// 播放器正在等数据（卡住缓冲）。与 `isLoading`（起播解析/加载）分开：
    /// 卡缓冲时也要显示网速，用户才知道是网络慢还是卡死。
    @Published private(set) var isBuffering = false

    /// UI 中央键的唯一「加载态」口径：解析/换源/换集重载，或内核正在缓冲。
    var isPreparingPlayback: Bool { isLoading || isBuffering }

    let player = AVPlayer()
    let vlc = VLCBridge()
    /// 广告跳过第二层（兜底 seek）。第一层是本机 HLS 代理。
    let adSkip = AdSkipEngine()
    @Published private(set) var engineKind: EngineKind = .av

    enum EngineKind {
        case av
        case vlc
    }

    /// 自检源标记：`debugStart` 用它区分验证起播，此类起播不写观看历史/续播。
    private static let debugSiteKey = "debug"

    private weak var store: AppStore?
    private var forceVLC = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var sleepTimer: Timer?
    private var lastSavedAt = Date.distantPast
    /// 本次加载开始时刻：watchdog 用它兜底「一直不出 ready/playing」的死等。
    private var loadingStartedAt = Date.distantPast
    private var didApplyInitialSeek = false
    private var loadToken = 0
    /// 本次播放是否真的走了广告过滤代理
    private var proxyActive = false
    /// 代理把播放打死时，已用上游直连重试过（每集一次）
    private var adRetried = false
    /// 当前集的上游真实地址（代理失败降级重试用）
    private var upstreamURL: URL?

    // MARK: 播放恢复
    /// 失败/断流恢复提示。播放页 `onChange` 消费后调用 `consumeRecoveryNotice()`。
    @Published private(set) var recoveryNotice: String?
    private let recoveryPolicy = PlaybackRecoveryPolicy()
    private var recoveryRetries = 0
    private var lineSwitches = 0
    private var recoveryInFlight = false
    private var lastProgressAt = Date()
    private var lastObservedPosition: Double = -1
    private var didObservePlayback = false
    private var watchdogTimer: Timer?
    private var playerPresentationTask: Task<Void, Never>?
    private var audioObservers: [NSObjectProtocol] = []
    /// 音频会话使用 AVAudioSession。
    private var wasPlayingBeforeInterruption = false
    private var externalObservation: NSKeyValueObservation?
    /// AirPlay 投送期间临时挂起的代理（Apple TV 访问不到 127.0.0.1）；断开后自动恢复广告过滤。
    private var airplaySuspendedProxy = false
    /// AirPlay 触发的换源重载进行中：丢弃期间 `isExternalPlaybackActive` 的抖动，防止重载环路。
    private var airplayReloading = false

    // MARK: DLNA 投屏（2026-12-01）
    /// 正在投的接收端。
    private var dlnaDevice: DLNADevice?
    /// 进度轮询：电视自己播，位置/时长只能问它。
    private var dlnaTimer: Timer?
    /// 起投时要把本机进度同步到电视：**待执行的 Seek 目标**。
    /// ★不能投完立刻 Seek —— 多数电视这时还在 TRANSITIONING，会回 UPnP 701（Transition not available），
    ///   表现为「进度没同步、从头播」。必须等轮询看到 PLAYING / PAUSED_PLAYBACK 再补 Seek。
    private var dlnaPendingSeek: Double?
    private var dlnaPendingSince = Date.distantPast
    private var dlnaSeekAttempts = 0
    /// Seek 成功后的落地窗口：电视从收命令到真正跳过去有 1–3 拍延迟，
    /// 期间它回报的仍是旧位置。窗口内「明显小于目标」的回包不写回 UI，避免进度条先跳回 0 再跳过去。
    private var dlnaSeekFloor: Double = 0
    private var dlnaSeekSyncUntil: Date = .distantPast
    /// 静音保活：DLNA + 局域网广告代理时，手机要留在后台给电视供流。
    private let silentKeepAlive = SilentAudioKeepAlive()

    // MARK: Now Playing（锁屏/控制中心）
    /// 封面缓存：同一海报 URL 只下载一次，避免每次刷新都发请求、换集串图。
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var artworkTask: URLSessionDataTask?
    /// 在途封面请求对应的 key（海报 URL）；换集时据此丢弃过期回包。
    private var artworkInFlightKey: String?
    /// 锁屏时间字段上次刷新时刻。1 秒一拍局部 merge，替代全量重建字典。
    private var lastNowPlayingTick = Date.distantPast
    /// 网速上次采样时刻（1 秒一拍）。
    private var lastSpeedSampleAt = Date.distantPast
    /// 上次采样时 AV 已下载的媒体字节数（accessLog 累计值），用于差分算真实视频速度。
    private var lastSpeedBytes: Int64 = 0
    /// 后台读 `accessLog` 的那一拍还没回来。IPC 卡住时防止每 0.5 秒叠一个阻塞任务把线程池耗干。
    private var speedSamplePending = false
    /// 后台读「缓冲/时长/分辨率」的那一拍还没回来，同上。
    private var itemStatsPending = false

    /// 远程命令回调线程不在主线程；「有没有会话」用这个主线程维护的快照判断。
    nonisolated(unsafe) private var remoteHasSession = false

    enum AspectMode: String, CaseIterable {
        case fit = "适应"
        case fill = "填充"
        case sixteenNine = "16:9"
        case fourThree = "4:3"

        var videoGravity: AVLayerVideoGravity {
            switch self {
            case .fit, .sixteenNine, .fourThree: return .resizeAspect
            case .fill: return .resizeAspectFill
            }
        }
    }

    init() {
        player.actionAtItemEnd = .pause
        configureAudioSession()
        installTimeObserver()
        installEndObserver()
        installRemoteCommands()
        installVLCBridge()
        installAudioObservers()
        installExternalPlaybackObserver()
        installWatchdog()
        adSkip.onSeek = { [weak self] target in
            self?.seek(to: target, precise: true)
        }
        PiPPresenter.shared.onChange = { [weak self] in
            Task { @MainActor in self?.isPiPActive = PiPPresenter.shared.isActive }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        sleepTimer?.invalidate()
        watchdogTimer?.invalidate()
        audioObservers.forEach { NotificationCenter.default.removeObserver($0) }
        externalObservation?.invalidate()
        artworkTask?.cancel()
    }

    func attach(store: AppStore) {
        self.store = store
    }

    // MARK: - 对外控制

    func start(request: PlaybackRequest, resumeAt: Double? = nil) {
        if !isFullPlayerPresented {
            isPlayerTransitioning = true
        }
        OrientationManager.shared.enterPlayer()
        // PiP 的常驻源图层绑在这个全局 AVPlayer 上（不是全屏播放页那块视图）：
        // 播放页收起后图层还在，悬浮窗才能继续放。
        PiPPresenter.shared.bind(player: player)
        self.request = request
        resetRecoveryState()
        title = request.movie.name
        episodeTitle = request.currentEpisode?.name ?? ""
        rate = store?.settings.preferredRate ?? 1.0
        didApplyInitialSeek = false
        forceVLC = false
        engineKind = .av
        errorText = nil
        position = 0
        duration = 0
        proxyActive = false
        adRetried = false
        airplaySuspendedProxy = false
        airplayReloading = false
        isExternalPlayback = false
        resolution = ""
        speedText = ""
        isBuffering = false
        isLoading = true
        loadingStartedAt = Date()
        lastSpeedBytes = -1
        lastSpeedSampleAt = .distantPast
        configureAudioSession()
        adSkip.reset()
        presentPlayerAfterLandscape()
        Task { await loadCurrentEpisode(autoPlay: true, resumeAt: resumeAt) }
    }

    #if DEBUG
    /// 开发期播放自检：`--args -autoplayURL <直链>` 直接起播一个公开 HLS，
    /// 用来验证「播放器独立窗口 + 内核 + 控件」整条链路而不依赖片源订阅。
    func debugStart(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        var movie = Movie()
        movie.vodId = "debug"
        movie.name = "播放器自检"
        movie.siteKey = Self.debugSiteKey
        let episode = Episode(name: "测试片段", url: url.absoluteString)
        let group = PlayGroup(from: "自检线路", episodes: [episode])
        var site = Site()
        site.key = Self.debugSiteKey
        site.name = "自检源"
        let request = PlaybackRequest(movie: movie, site: site, groups: [group],
                                      groupIndex: 0, episodeIndex: 0)
        start(request: request)
    }
    #endif

    func presentFull() {
        guard request != nil, !isFullPlayerPresented else { return }
        isPlayerTransitioning = true
        OrientationManager.shared.enterPlayer()
        presentPlayerAfterLandscape()
    }

    func collapse() {
        playerPresentationTask?.cancel()
        playerPresentationTask = nil
        isPlayerTransitioning = false
        isFullPlayerPresented = false
        OrientationManager.shared.exitPlayer()
    }

    /// 播放器已经上屏，撤掉入场遮罩。
    func finishPlayerPresentationTransition() {
        isPlayerTransitioning = false
    }

    func consumePresentationError() {
        presentationError = nil
    }

    /// 先把窗口转成横屏，再让 `fullScreenCover` 上屏；顺序反过来会得到竖屏播放器。
    @MainActor
    private func presentPlayerAfterLandscape() {
        playerPresentationTask?.cancel()
        playerPresentationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let landed = await OrientationManager.shared.waitForLandscape(timeout: 3.0)
            guard !Task.isCancelled, self.request != nil else { return }
            guard landed else {
                // 宁可回到详情页，也不把竖屏容器当成播放器上屏。
                self.stop()
                self.presentationError = "设备未完成横屏旋转，请重试"
                return
            }
            self.isFullPlayerPresented = true
            OrientationManager.shared.ensurePlayerLandscape()
            self.playerPresentationTask = nil
        }
    }

    func togglePlay() {
        // DLNA：控制电视，不动本机内核（2026-12-01）。
        if isDLNACasting, let device = dlnaDevice {
            let next = !isPlaying
            isPlaying = next
            DLNACaster.shared.setPlayback(device: device, playing: next)
            updateNowPlaying()
            return
        }
        if engineKind == .vlc {
            if isPlaying {
                vlc.pause()
                isPlaying = false
                saveProgress(force: true)
            } else {
                ensureAudioSessionActive()
                vlc.play()
                isPlaying = true
                UIApplication.shared.isIdleTimerDisabled = store?.settings.keepAwake ?? true
            }
            updateNowPlaying()
            return
        }
        guard player.currentItem != nil else { return }
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
            saveProgress(force: true)
        } else {
            if player.currentItem?.status == .readyToPlay {
                // 可能是「投屏结束/空闲」时释放过会话，续播前先激活。
                ensureAudioSessionActive()
                player.playImmediately(atRate: rate)
                isPlaying = true
                UIApplication.shared.isIdleTimerDisabled = store?.settings.keepAwake ?? true
            }
        }
        updateNowPlaying()
    }

    func seek(to seconds: Double, precise: Bool = false) {
        guard seconds.isFinite else { return }
        let clamped = max(0, min(seconds, duration > 0 ? duration - 0.2 : seconds))
        if isDLNACasting, let device = dlnaDevice {
            position = clamped
            DLNACaster.shared.seek(device: device, to: clamped)
            refreshNowPlayingTime()
            return
        }
        if engineKind == .vlc {
            vlc.seek(to: clamped)
            position = clamped
            return
        }
        let tolerance = precise ? CMTime.zero : CMTime(seconds: 0.4, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
        position = clamped
        // 锁屏/控制中心的进度条要立刻回正，不能等下一拍。
        refreshNowPlayingTime()
    }

    func skip(_ delta: Double) {
        seek(to: position + delta)
    }

    func setRate(_ value: Float) {
        // DLNA：倍速由电视端决定，控制中心调倍速没有作用对象。
        guard !isDLNACasting else { return }
        rate = value
        if engineKind == .vlc {
            vlc.setRate(value)
        } else if player.timeControlStatus == .playing {
            player.rate = value
        }
        updateNowPlaying()
    }

    func select(groupIndex: Int, episodeIndex: Int) {
        guard var req = request, req.groups.indices.contains(groupIndex),
              req.groups[groupIndex].episodes.indices.contains(episodeIndex) else { return }
        // Picker 菜单打开/刷新时可能重复写同一个 selection；不拦会反复重载整集并导致菜单闪烁。
        guard groupIndex != req.groupIndex || episodeIndex != req.episodeIndex else { return }
        req.groupIndex = groupIndex
        req.episodeIndex = episodeIndex
        request = req
        episodeTitle = req.currentEpisode?.name ?? ""
        didApplyInitialSeek = false
        position = 0
        duration = 0
        resetRecoveryState()
        beginEpisodeLoad()
        Task { await loadCurrentEpisode(autoPlay: true) }
    }

    var canNext: Bool {
        guard let req = request, let group = req.currentGroup else { return false }
        return req.episodeIndex + 1 < group.episodes.count
    }

    var audioTracks: [VLCBridge.Track] {
        engineKind == .vlc ? vlc.audioTracks : []
    }

    var subtitleTracks: [VLCBridge.Track] {
        engineKind == .vlc ? vlc.subtitleTracks : []
    }

    func selectAudioTrack(_ index: Int32) {
        guard engineKind == .vlc else { return }
        vlc.selectAudio(index)
    }

    func selectSubtitleTrack(_ index: Int32) {
        guard engineKind == .vlc else { return }
        vlc.selectSubtitle(index)
    }

    var canPrevious: Bool {
        guard let req = request else { return false }
        return req.episodeIndex > 0
    }

    func nextEpisode(auto: Bool = false) {
        guard canNext, var req = request else { return }
        saveProgress(force: true)
        req.episodeIndex += 1
        request = req
        episodeTitle = req.currentEpisode?.name ?? ""
        didApplyInitialSeek = false
        resetRecoveryState()
        beginEpisodeLoad()
        Task { await loadCurrentEpisode(autoPlay: auto || isPlaying) }
    }

    func previousEpisode() {
        guard canPrevious, var req = request else { return }
        saveProgress(force: true)
        req.episodeIndex -= 1
        request = req
        episodeTitle = req.currentEpisode?.name ?? ""
        didApplyInitialSeek = false
        resetRecoveryState()
        beginEpisodeLoad()
        Task { await loadCurrentEpisode(autoPlay: true) }
    }

    func stop() {
        // 旧解析、代理或资产创建可在 stop() 后返回，不能再装回已退出的会话。
        loadToken += 1
        saveProgress(force: true)
        // DLNA：先让电视停下，再拆本地状态（2026-12-01）。
        if isDLNACasting {
            dlnaTimer?.invalidate()
            dlnaTimer = nil
            if let device = dlnaDevice { DLNACaster.shared.stop(device: device) }
            silentKeepAlive.stop()
            isDLNACasting = false
            dlnaDevice = nil
            dlnaDeviceName = ""
            dlnaPendingSeek = nil
            dlnaSeekAttempts = 0
            dlnaSeekFloor = 0
            dlnaSeekSyncUntil = .distantPast
        }
        PiPPresenter.shared.stop()
        PiPPresenter.shared.bind(player: nil)
        player.pause()
        player.replaceCurrentItem(with: nil)
        vlc.stop()
        request = nil
        playerPresentationTask?.cancel()
        playerPresentationTask = nil
        isPlayerTransitioning = false
        isFullPlayerPresented = false
        OrientationManager.shared.exitPlayer()
        isPlaying = false
        position = 0
        duration = 0
        episodeTitle = ""
        title = ""
        proxyActive = false
        adRetried = false
        upstreamURL = nil
        airplaySuspendedProxy = false
        airplayReloading = false
        isExternalPlayback = false
        resolution = ""
        speedText = ""
        lastSpeedBytes = -1
        lastSpeedSampleAt = .distantPast
        speedSamplePending = false
        itemStatsPending = false
        isBuffering = false
        isLoading = false
        adSkip.reset()
        UIApplication.shared.isIdleTimerDisabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        refreshRemoteCommandAvailability()
        // 释放音频会话，让其它 App（音乐/播客）恢复播放。
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setSleepTimer(minutes: Int?) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard let minutes, minutes > 0 else {
            sleepDeadline = nil
            sleepRemaining = 0
            return
        }
        let deadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepDeadline = deadline
        sleepRemaining = TimeInterval(minutes * 60)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self else { timer.invalidate(); return }
                let remaining = deadline.timeIntervalSinceNow
                self.sleepRemaining = max(0, remaining)
                if remaining <= 0 {
                    timer.invalidate()
                    self.sleepDeadline = nil
                    self.pauseForSleep()
                }
            }
        }
    }

    func cancelSleepTimer() {
        setSleepTimer(minutes: nil)
    }

    // MARK: - 加载

    /// 换集时重置广告相关状态（代理是否生效、是否已降级重试、区间是否已标定）。
    /// 同时重置 `forceVLC`：一次内核失败只影响当前集，换集/换线给 AVPlayer 新的机会，
    /// 否则「一集失败 → 整个会话全走 VLC → AirPlay 全废」。
    private func beginEpisodeLoad() {
        forceVLC = false
        proxyActive = false
        adRetried = false
        resolution = ""
        speedText = ""
        lastSpeedBytes = -1
        lastSpeedSampleAt = .distantPast
        isBuffering = false
        // 换集/换线从这一刻起就算「加载中」，中央键立刻转圈，等新 item 就绪再落回。
        isLoading = true
        loadingStartedAt = Date()
        adSkip.reset()
        lastProgressAt = Date()
        lastObservedPosition = -1
        didObservePlayback = false
    }

    private func loadCurrentEpisode(autoPlay: Bool, resumeAt: Double? = nil,
                                    preferLANProxy: Bool = false) async {
        // DLNA 投屏中换集/换线：继续推给电视，绝不在本机偷偷起播（2026-12-01）。
        // 换集从 0 开始，不能把上一集的进度带过去。
        if isDLNACasting, let device = dlnaDevice {
            startDLNACast(device: device, resumeAt: 0)
            return
        }
        guard let req = request, let episode = req.currentEpisode else {
            errorText = "没有可播放的剧集"
            return
        }
        // 新一次加载开始：允许后续失败再次进入恢复流程。
        recoveryInFlight = false
        loadToken += 1
        let token = loadToken
        isLoading = true
        isBuffering = false
        loadingStartedAt = Date()
        errorText = nil
        // 换 item（恢复/换线/换集）后累计字节从头算，避免差分沿用上一条 item 的基线。
        lastSpeedBytes = -1
        lastSpeedSampleAt = .distantPast
        speedSamplePending = false
        itemStatsPending = false

        do {
            let source = try await resolveSource(request: req, episode: episode)
            guard token == loadToken else { return }
            upstreamURL = source.url
            let settings = store?.settings
            let skipAd = settings?.skipAd ?? true

            // ---- 第一层：本机 HLS 代理（清单层剔除广告分片，播放器看不到广告）----
            // ★AirPlay 投送期间挂起：接收端（Apple TV）访问不到本机 127.0.0.1 回环地址，
            //   带代理地址投屏必然失败（见 handleExternalPlaybackChanged）。
            var playURL = source.url
            // ★投屏（局域网代理）：airplaySuspendedProxy 为 true 表示「刚发起投送」，
            //   此时若还能拿到局域网 IP 就走 LAN 代理（广告过滤继续生效）；
            //   拿不到就保持原来的直连行为（airplaySuspendedProxy 本身就是直连标记）。
            // ★2026-12-01：投屏中**换集/换线**（`select` / `nextEpisode` 走的也是这里，
            //   preferLANProxy 传的都是默认 false）同样要维持 LAN 代理，否则一换集就悄悄
            //   丢掉广告过滤。`isExternalPlayback` 为真时一并走 LAN；拿不到 IP 会自动回退直连。
            let wantLAN = (preferLANProxy || isExternalPlayback)
                && skipAd && (settings?.adFilterProxy ?? true) && !adRetried
            if skipAd, settings?.adFilterProxy ?? true, !adRetried, wantLAN || !airplaySuspendedProxy,
               AdFilter.looksHls(source.url.absoluteString) {
                // 建监听要等 NWListener 就绪，不能占着主线程等（最坏几百毫秒会肉眼可见）
                let remote = source.url.absoluteString
                let headers = source.headers
                let useLAN = wantLAN
                let proxied = await Task.detached(priority: .userInitiated) {
                    HLSAdProxy.shared.localURL(for: remote, headers: headers, lan: useLAN)
                }.value
                guard token == loadToken else { return }
                if let proxied, let localURL = URL(string: proxied) {
                    playURL = localURL
                    proxyActive = true
                } else {
                    proxyActive = false
                }
            } else {
                proxyActive = false
            }

            let resumeMs = settings?.autoResume == true
                ? (store?.resume(movie: req.movie, episodeIndex: req.episodeIndex)?.positionMs ?? 0) : 0
            var startAt = resumeAt ?? (resumeMs > 5000 ? resumeMs / 1000 : 0)
            // 恢复流程传的是秒；过小的值没有意义，直接从头开始。
            if let resumeAt, resumeAt < 3 { startAt = 0 }
            // 起播点若正好落在广告区间内，直接改到区间尾（需要先拿到区间，见下方 prepare）
            // 注意：判断内核类型必须用**上游地址**的扩展名 —— 代理地址是 /p/<base64>，没有扩展名。
            let ext = source.url.pathExtension.lowercased()
            let nativeExtensions: Set<String> = ["m3u8", "mp4", "m4v", "mov"]
            let useVLC = VLCBridge.isAvailable && (forceVLC || !nativeExtensions.contains(ext))
            // ★诊断（2026-11-30）：真机「什么都不能播」时，这条日志是唯一能看出
            //   走了哪个内核、为什么的线索（RLog 走 os_log，Console/idevicesyslog 可抓）。
            RLog.playback.info("load: ext=\(ext, privacy: .public) vlcAvailable=\(VLCBridge.isAvailable, privacy: .public) forceVLC=\(self.forceVLC, privacy: .public) useVLC=\(useVLC, privacy: .public) proxy=\(self.proxyActive, privacy: .public) host=\(source.url.host ?? "", privacy: .public)")

            if !proxyActive, skipAd, AdFilter.looksHls(source.url.absoluteString) {
                // ---- 第二层：自己抓清单算区间，播放中前跳 ----
                // ★投屏时不要走这一层：它靠对发送端 seek 实现，会让电视重缓冲。
                //   有 LAN 代理时第一层已经生效；没有 LAN 代理时宁可让广告播完。
                if !isExternalPlayback {
                    await adSkip.prepare(url: source.url.absoluteString, site: req.site, now: startAt)
                    guard token == loadToken else { return }
                    if startAt > 0 { startAt = adSkip.startPosition(startAt) }
                }
            }

            if useVLC {
                engineKind = .vlc
                // PiP 的常驻图层绑在 AVPlayer 上，内核一换悬浮窗就会冻结在最后一帧，必须收尾。
                if PiPPresenter.shared.isActive {
                    PiPPresenter.shared.stop()
                    recoveryNotice = "此格式需切换内核播放，画中画已退出"
                }
                player.pause()
                player.replaceCurrentItem(with: nil)
                duration = 0
                position = startAt
                vlc.load(url: playURL, headers: source.headers, rate: rate,
                         startAt: startAt, autoPlay: autoPlay)
                // 不要在这里清 isLoading：VLC 还在 opening/buffering，
                // 等 onPlayingChanged(true) 或 buffering 回调再把加载态交还给播放键。
                isPlaying = autoPlay
                if autoPlay {
                    UIApplication.shared.isIdleTimerDisabled = store?.settings.keepAwake ?? true
                }
                // ★自检起播（siteKey == "debug"）不写观看历史与续播，避免验证污染真实数据。
                if req.site.key != Self.debugSiteKey {
                    store?.recordOpen(movie: req.movie, episodeIndex: req.episodeIndex,
                                      episodeName: episode.name)
                }
                updateNowPlaying()
                return
            }

            engineKind = .av
            vlc.stop()
            // ★★2026-12-13 主线程卡死实锤（真机崩溃日志 stack）：
            //   `AVURLAsset(url:options:)` 的 init 里会同步建 XPC 连接到 media 守护进程
            //   （`FigAssetRemoteCreateWithURL` → `xpc_connection_send_message_with_reply_sync`）。
            //   源站连不上/内核抖动时这一步能阻塞超过 10 秒，而它当时跑在主线程
            //   （`start(request:)` 的 Task 继承了 MainActor）→ 系统判 scene-update 超时
            //   （`0x8BADF00D`）强杀。表现就是「卡在播放器加载界面、点任何按钮都没反应」。
            //   所以资产创建放后台，主线程只接管结果并安装到 player。
            let options = assetOptions(for: source)
            let asset = await Task.detached(priority: .userInitiated) {
                AVURLAsset(url: playURL, options: options)
            }.value
            guard token == loadToken else { return }
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 8
            player.replaceCurrentItem(with: item)
            observeStatus(item)
            // 不要在这里清 isLoading：item.status 还没到 readyToPlay，
            // 起播/恢复真实等待由 observeStatus + isBuffering 接管。

            if startAt > 0 {
                position = startAt
                didApplyInitialSeek = true
                player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                            toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            }

            if autoPlay {
                player.playImmediately(atRate: rate)
                isPlaying = true
                UIApplication.shared.isIdleTimerDisabled = store?.settings.keepAwake ?? true
            }
            if req.site.key != Self.debugSiteKey {
                store?.recordOpen(movie: req.movie, episodeIndex: req.episodeIndex,
                                  episodeName: episode.name)
            }
            updateNowPlaying()
        } catch {
            guard token == loadToken else { return }
            isLoading = false
            isPlaying = false
            RLog.playback.error("load failed: \(error.localizedDescription, privacy: .public) site=\(req.site.key, privacy: .public) kind=\(String(describing: req.site.kind), privacy: .public) episode=\(episode.url, privacy: .public)")
            handlePlaybackFailure(error.localizedDescription)
        }
    }

    /// CMS/Emby 直接定位播放地址；type3 先调用蜘蛛的 play()，再按 parses 规则处理。
    private func resolveSource(request req: PlaybackRequest,
                               episode: Episode) async throws -> PlaybackSource {
        guard req.site.kind == .jsSpider else {
            return try await PlaybackResolver().resolve(episode.url, site: req.site)
        }
        let play = try await JSSpider.shared.play(
            site: req.site,
            flag: req.currentGroup?.from ?? "",
            id: episode.url
        )
        guard !play.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RRVideoError.noPlayableURL
        }

        var target = play.url
        if play.parse == 1 {
            let rules = store?.parseRules(for: req.site) ?? []
            if let parsed = try? await ParseRuleResolver().resolve(
                jx: play.jx, rawURL: play.url, rules: rules, site: req.site
            ) {
                target = parsed.absoluteString
            }
        }

        var source = try await PlaybackResolver().resolve(target, site: req.site)
        for (key, value) in play.headers {
            source.headers[key] = value
        }
        return source
    }

    private func assetOptions(for source: PlaybackSource) -> [String: Any] {
        var options: [String: Any] = ["AVURLAssetHTTPHeaderFieldsKey": source.headers]
        if source.url.pathExtension.lowercased() == "m3u8" {
            options["AVURLAssetOutOfBandMIMETypeKey"] = "application/vnd.apple.mpegurl"
        }
        return options
    }

    private func observeStatus(_ item: AVPlayerItem) {        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            // ★2026-12-13 主线程卡死实锤：`AVPlayerItem.duration` / `presentationSize` 与
            //   `accessLog()` 一样，内部会同步 IPC 到 media 守护进程（栈里是
            //   `itemasync_CopyProperty` → `_dispatch_sync_f_slow`）。播放器/片源异常时
            //   这个同步调用可以阻塞十几秒，主线程等它 → `0x8BADF00D` scene-update 看门狗强杀。
            //   所以所有 AVPlayerItem 的属性读取一律挪到后台，只在主线程写 UI 状态。
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.isLoading = false
                    let duration = await Self.readItemDuration(item)
                    if self.duration <= 0, duration.isFinite, duration > 0 {
                        self.duration = duration
                        // 时长刚拿到：全量刷一次锁屏（IsLiveStream 从 true 纠正为 false，
                        // 进度条从此有起点），不点这一下锁屏会按“直播”显示到下一次节流。
                        self.updateNowPlaying()
                    }
                    self.updateResolutionIfNeeded(from: await Self.readPresentationSize(item))
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    // ★安全网 ①：广告代理把播放打死 → 立刻用上游原始地址直连重试一次。
                    //   代理这一层任何异常都不能让片子播不了。
                    if self.proxyActive, !self.adRetried {
                        self.adRetried = true
                        self.proxyActive = false
                        self.adSkip.reset()
                        self.errorText = nil
                        self.isLoading = true
                        Task { await self.loadCurrentEpisode(autoPlay: true) }
                        return
                    }
                    // ★安全网 ②：AVPlayer 不支持该容器 → 换 VLC 内核
                    if VLCBridge.isAvailable && !self.forceVLC {
                        self.forceVLC = true
                        self.errorText = nil
                        self.isLoading = true
                        Task { await self.loadCurrentEpisode(autoPlay: true,
                                                             resumeAt: self.position) }
                    } else {
                        // `item.error` 也是同步 IPC 的一类属性，同样放后台取。
                        let reason = await Self.readItemError(item)
                        self.handlePlaybackFailure(reason ?? "视频解码失败")
                    }
                default:
                    break
                }
            }
        }
    }

    // MARK: - 进度

    private func installTimeObserver() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                // DLNA 投屏中：本机内核是暂停的，位置/时长/播放态一律以电视端轮询为准，
                // 这里不能回写（否则会把轮询来的状态冲掉）。
                guard let self, !self.isDLNACasting, let item = self.player.currentItem else { return }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.position = max(0, seconds)
                    self.noteProgress(seconds)
                }
                // 卡缓冲（等数据）时 UI 要显示网速，让用户区分「网络慢」还是「卡死」。
                let status = self.player.timeControlStatus
                let playing = status == .playing
                let buffering = status == .waitingToPlayAtSpecifiedRate
                if playing != self.isPlaying { self.isPlaying = playing }
                if buffering != self.isBuffering { self.isBuffering = buffering }
                // ★2026-11-30 卡 loading 兜底：timeControlStatus 已经在 playing、时间也在走，
                //   说明画面确实在播。若 readyToPlay 的 KVO 因时序丢失没送达，
                //   isLoading 会永远留着，中央键就一直转圈（用户实测偶现）。
                if self.isLoading, self.isPlaying, seconds > 0.3 {
                    self.isLoading = false
                }
                // 广告兜底 seek：命中区间就前跳（内部有 1.5s 冷却与次数上限，不会打风暴）。
                // 运行时读开关：用户播到一半关掉「自动跳过广告」要立刻撤防。
                let skipAd = self.store?.settings.skipAd ?? true
                // ★2026-11-30 投屏修复：AirPlay 外放时**禁止运行时兜底 seek**。
                //   原因：代理已在投屏时挂起（接收端拿不到 127.0.0.1），这里的 seek 只作用于
                //   发送端的 AVPlayer，会让接收端重缓冲 —— 电视上表现为音画不同步、
                //   进度条短暂回 0、以及广告都播完了才弹出「已跳过广告」。
                //   （广告过滤在投屏时本来就没有生效，这里再补跳只是副作用。）
                if skipAd, !self.proxyActive, self.isPlaying, !self.isExternalPlayback,
                   let target = self.adSkip.maybeSkip(current: self.position) {
                    self.seek(to: target, precise: true)
                } else if !skipAd, self.adSkip.intervalCount > 0 {
                    self.adSkip.reset()
                }
                if Date().timeIntervalSince(self.lastSavedAt) > 12 {
                    self.saveProgress()
                }
                // 锁屏/控制中心进度条实时跟随：1 秒一拍只 merge 时间与倍速两个字段。
                if Date().timeIntervalSince(self.lastNowPlayingTick) > 1 {
                    self.lastNowPlayingTick = Date()
                    self.refreshNowPlayingTime()
                }
                // 网速：1 秒一拍（AV 走 AccessLog 媒体字节差分，VLC 走 media 统计）。
                if Date().timeIntervalSince(self.lastSpeedSampleAt) > 1 {
                    self.sampleAVSpeed()
                }
                // iOS 没有缓冲条读者，时长和分辨率齐全后不再每半秒发起媒体 IPC。
                // 必须放在进度、跳过广告、续播落盘及锁屏更新之后。
                guard self.duration <= 0 || self.resolution.isEmpty else { return }
                if !self.itemStatsPending {
                    self.itemStatsPending = true
                    if self.duration <= 0 {
                        let duration = await Self.readItemDuration(item)
                        if duration.isFinite, duration > 0 { self.duration = duration }
                    }
                    // presentationSize 常要等首帧才非零（HLS 尤其），readyToPlay 那次往往拿不到，逐拍兜底。
                    if self.resolution.isEmpty {
                        self.updateResolutionIfNeeded(from: await Self.readPresentationSize(item))
                    }
                    self.itemStatsPending = false
                }
            }
        }
    }

    private func installVLCBridge() {
        vlc.onProgress = { [weak self] pos, dur in
            Task { @MainActor in
                guard let self, self.engineKind == .vlc else { return }
                self.position = pos
                self.noteProgress(pos)
                if dur > 0 { self.duration = dur }
                // VLC 的 videoSize 要等解码器出画才有值，在进度回调里逐拍兜底。
                let size = self.vlc.videoSize
                if size.width > 0, size.height > 0 {
                    self.updateResolutionIfNeeded(from: size)
                }
                // 缓冲态由 VLCBridge 的 opening/buffering/playing 状态回调驱动，
                // 不能在进度回调里无条件清零（否则缓冲中会被一帧进度覆盖）。
                // ★2026-11-30 卡 loading 兜底：VLC 的 timeChanged 在真正出画后才稳定回调，
                //   若状态回调因时序丢失没送达，这里按「有进度且正在播」清掉加载态，
                //   避免中央键永久转圈（用户实测：视频正常播着，按钮还卡在 loading）。
                if self.isLoading, self.isPlaying, pos > 0, dur > 0 {
                    self.isLoading = false
                }
                // VLC 网速：media.statistics 的输入码率（字节/秒）。
                if Date().timeIntervalSince(self.lastSpeedSampleAt) > 1 {
                    self.lastSpeedSampleAt = Date()
                    self.speedText = self.vlc.statisticsSpeedText
                }
                let skipAd = self.store?.settings.skipAd ?? true
                if skipAd, !self.proxyActive, self.isPlaying,
                   let target = self.adSkip.maybeSkip(current: pos) {
                    self.vlc.seek(to: target)
                } else if !skipAd, self.adSkip.intervalCount > 0 {
                    self.adSkip.reset()
                }
                if Date().timeIntervalSince(self.lastSavedAt) > 12 {
                    self.saveProgress()
                }
                if Date().timeIntervalSince(self.lastNowPlayingTick) > 1 {
                    self.lastNowPlayingTick = Date()
                    self.refreshNowPlayingTime()
                }
            }
        }
        vlc.onPlayingChanged = { [weak self] playing in
            Task { @MainActor in
                guard let self, self.engineKind == .vlc else { return }
                self.isPlaying = playing
                if playing { self.isLoading = false }
                // 卡顿/恢复会改变倍速语义（暂停=0），锁屏要立刻跟上。
                self.refreshNowPlayingTime()
            }
        }
        vlc.onBufferingChanged = { [weak self] buffering in
            Task { @MainActor in
                guard let self, self.engineKind == .vlc else { return }
                self.isBuffering = buffering
            }
        }
        vlc.onEnded = { [weak self] in
            Task { @MainActor in
                guard let self, self.engineKind == .vlc else { return }
                self.saveProgress(force: true, completed: true)
                if self.store?.settings.autoNext == true, self.canNext {
                    self.nextEpisode(auto: true)
                } else {
                    self.isPlaying = false
                    self.position = self.duration
                    // 锁屏刷成 rate=0 + 终值，避免「播完了进度条还在走」。
                    self.updateNowPlaying()
                }
            }
        }
        vlc.onError = { [weak self] message in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
                self.isLoading = false
                self.handlePlaybackFailure(message)
            }
        }
    }

    private func installEndObserver() {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.saveProgress(force: true, completed: true)
                if self.store?.settings.autoNext == true, self.canNext {
                    self.nextEpisode(auto: true)
                } else {
                    self.isPlaying = false
                    self.position = self.duration
                    self.updateNowPlaying()
                }
            }
        }
    }

    func saveProgress(force: Bool = false, completed: Bool = false) {
        guard let req = request, duration > 0 else { return }
        if !force, Date().timeIntervalSince(lastSavedAt) < 10 { return }
        lastSavedAt = Date()
        store?.updateProgress(movie: req.movie, episodeIndex: req.episodeIndex,
                              position: completed ? 0 : position,
                              duration: duration)
        updateNowPlaying()
    }

    private func pauseForSleep() {
        // DLNA：定时关闭也要让电视停（2026-12-01）。
        if isDLNACasting, let device = dlnaDevice {
            DLNACaster.shared.setPlayback(device: device, playing: false)
            isPlaying = false
            saveProgress(force: true)
            updateNowPlaying()
            return
        }
        // 两个内核都要暂停：只停 AVPlayer 时 VLC 会继续出画面，
        // 而 isPlaying 已被置 false，按钮状态与实际相反。
        if engineKind == .vlc {
            vlc.pause()
        } else {
            player.pause()
        }
        isPlaying = false
        saveProgress(force: true)
    }

    // MARK: - 播放恢复（自动换线路 / 断流 watchdog）

    func consumeRecoveryNotice() {
        recoveryNotice = nil
    }

    private func resetRecoveryState() {
        recoveryRetries = 0
        lineSwitches = 0
        recoveryInFlight = false
        lastProgressAt = Date()
        lastObservedPosition = -1
        didObservePlayback = false
    }

    /// 只有时间真的前进才算“有进展”。KVO 的 periodic observer 在卡住时也会照常回调，
    /// 不能拿回调次数当存活依据。
    private func noteProgress(_ seconds: Double) {
        guard seconds.isFinite else { return }
        if abs(seconds - lastObservedPosition) > 0.2 {
            lastObservedPosition = seconds
            lastProgressAt = Date()
            if seconds > 0.2 { didObservePlayback = true }
        }
    }

    private func installWatchdog() {
        watchdogTimer?.invalidate()
        // 2 秒一拍：除了卡死看门狗，也兜底采样网速 —— 起播解析阶段 time observer
        // 还没有时间进度可回调，仍要让用户看到当前视频的真实下载速度。
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.request != nil else { return }
                // DLNA 投屏中本机内核是暂停的，不采样本机网速（测的是 0 或旧值）。
                if !self.isDLNACasting,
                   Date().timeIntervalSince(self.lastSpeedSampleAt) > 1,
                   self.engineKind == .av {
                    self.sampleAVSpeed()
                }
                self.checkForStall()
            }
        }
    }

    private func checkForStall() {
        // 加载态不能无限转圈：45 秒还没 ready/playing 视为失败，走恢复策略（重试/换线/报错）。
        if isLoading, request != nil, errorText == nil,
           Date().timeIntervalSince(loadingStartedAt) > 45 {
            RLog.playback.error("load watchdog: >45s without ready, recovering")
            isLoading = false
            // 超时说明上一次恢复没有自己收尾，清掉闸门强制再走一轮策略。
            recoveryInFlight = false
            handlePlaybackFailure("加载超时")
            return
        }
        guard request != nil, isPlaying, !isLoading, errorText == nil,
              didObservePlayback,
              Date().timeIntervalSince(lastProgressAt) > 8 else { return }

        switch engineKind {
        case .av:
            guard player.currentItem?.status == .readyToPlay,
                  player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        case .vlc:
            guard vlc.isPlaying else { return }
        }

        RLog.playback.info("stall watchdog: >8s without progress, recovering")
        handlePlaybackFailure("播放已停滞超过 8 秒")
    }

    /// 所有失败最终都从这里走：先原地重试，仍失败再换下一条线路，达到上限才报错。
    /// `recoveryInFlight` 防同一轮里 KVO、VLC delegate、watchdog 各自重载。
    private func handlePlaybackFailure(_ message: String) {
        guard request != nil, !recoveryInFlight else { return }
        let canSwitch = (request?.groupIndex ?? 0) + 1 < (request?.groups.count ?? 0)
        let action = recoveryPolicy.action(retries: recoveryRetries,
                                           lineSwitches: lineSwitches,
                                           canSwitchLine: canSwitch)
        switch action {
        case .retrySameEpisode:
            recoveryRetries += 1
            recoveryInFlight = true
            // 失败→重载之间也要保持加载态，避免中央键闪回「播放」。
            isLoading = true
            recoveryNotice = "播放中断，正在重试（\(recoveryRetries)/\(recoveryPolicy.maxRetriesPerLine)）"
            RLog.playback.info("recovery: retry \(self.recoveryRetries) reason=\(message, privacy: .public)")
            let resume = position
            lastProgressAt = Date()
            Task { await loadCurrentEpisode(autoPlay: true,
                                            resumeAt: resume > 3 ? resume : nil) }
        case .switchLine:
            recoveryInFlight = true
            if switchToNextLine() {
                lineSwitches += 1
                recoveryRetries = 0
            } else {
                recoveryInFlight = false
                isLoading = false
                errorText = message
                isPlaying = false
            }
        case .giveUp:
            RLog.playback.error("recovery give up: \(message, privacy: .public)")
            isLoading = false
            isPlaying = false
            errorText = message
        }
    }

    /// 自动切到下一条播放线路（仍属同一片源、保持同一集号/进度）。
    /// 跨源换片需要重新拉详情，不在自动恢复范围内。
    private func switchToNextLine() -> Bool {
        guard var req = request, req.groupIndex + 1 < req.groups.count else { return false }
        let resume = position
        req.groupIndex += 1
        let group = req.groups[req.groupIndex]
        guard !group.episodes.isEmpty else { return false }
        req.episodeIndex = min(req.episodeIndex, group.episodes.count - 1)
        request = req
        episodeTitle = req.currentEpisode?.name ?? ""
        didApplyInitialSeek = false
        beginEpisodeLoad()
        isLoading = true
        recoveryNotice = "当前线路播放失败，已切换到「\(group.from)」"
        RLog.playback.info("recovery: switch to line \(group.from, privacy: .public)")
        Task { await loadCurrentEpisode(autoPlay: true, resumeAt: resume > 3 ? resume : nil) }
        return true
    }

    // MARK: - 音频中断 / 路由变化

    private func installAudioObservers() {
        let center = NotificationCenter.default
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handleAudioInterruption(note) }
        })
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handleAudioRouteChange(note) }
        })
        // 媒体服务被系统强杀/重置：会话配置失效、AVPlayerItem 可能报废，要整链重建。
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesReset() }
        })
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesLost() }
        })
        // ★2026-12-01：退到后台且**没有在播**时释放音频会话。
        //   否则会话一直挂着 AirPlay 路由，用户关掉 App 后电视那边仍连着，
        //   别的 App 的声音会被继续送到电视上（用户实测反馈）。
        audioObservers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.isPlaying { self.releaseAudioSessionIfIdle() }
            }
        })
        // App 被系统/用户终止：先让 DLNA 电视停下，再释放会话。
        audioObservers.append(center.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isDLNACasting, let device = self.dlnaDevice {
                    DLNACaster.shared.stop(device: device)
                }
                self.silentKeepAlive.stop()
                try? AVAudioSession.sharedInstance()
                    .setActive(false, options: .notifyOthersOnDeactivation)
            }
        })
    }

    private func handleAudioInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        // ★DLNA 投屏（2026-12-01）：音频中断跟电视播放无关。
        //   · .began（用户开始放歌/抖音）：让出音频会话 —— 停掉独占静音保活，别跟它抢；
        //     电视继续播，不 pause（以前会 togglePlay 把电视也按暂停，是错的）。
        //   · .ended（别的音频停了）：若还在投屏，把保活拉回来，重新拿回控制中心。
        if isDLNACasting {
            switch type {
            case .began:
                silentKeepAlive.start(exclusive: false)
            case .ended:
                let otherAudio = AVAudioSession.sharedInstance().isOtherAudioPlaying
                silentKeepAlive.start(exclusive: !otherAudio)
            @unknown default:
                break
            }
            return
        }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying { togglePlay() }
        case .ended:
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            if wasPlayingBeforeInterruption, options.contains(.shouldResume), !isPlaying {
                togglePlay()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    private func handleAudioRouteChange(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        switch reason {
        case .oldDeviceUnavailable:
            // 耳机拔出：系统不会自动暂停，必须自己停，否则会突然外放。
            // 但 AirPlay 断开也是这个 reason —— 那种情况不能暂停，本机要无缝续播
            // （恢复逻辑在 isExternalPlaybackActive KVO 里），所以先看上一条路由。
            let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                as? AVAudioSessionRouteDescription
            let wasAirPlay = previous?.outputs.contains { $0.portType == .airPlay } ?? false
            if !wasAirPlay, isPlaying {
                togglePlay()
            }
        case .newDeviceAvailable, .categoryChange, .override, .routeConfigurationChange:
            // AirPlay 接入/断开的主判定在 isExternalPlaybackActive KVO（见下方），
            // 这里只把锁屏时间同步一次，让新设备上的信息立即就位。
            refreshNowPlayingTime()
        default:
            break
        }
    }

    /// 媒体服务被系统重置：session 配置全部失效，AVPlayerItem 大概率报废。
    /// 重建会话 → 重发锁屏信息 → 用上游地址重载当前集（保位置续播）。
    private func handleMediaServicesReset() {
        configureAudioSession()
        updateNowPlaying()
        guard request != nil else { return }
        let resume = position
        recoveryNotice = "系统音频服务已重置，正在恢复播放"
        RLog.playback.info("media services reset: reloading current episode")
        isLoading = true
        Task { await loadCurrentEpisode(autoPlay: true,
                                        resumeAt: resume > 3 ? resume : nil) }
    }

    /// 媒体服务丢失：此刻什么都播不了，暂停并提示；等服务恢复（reset 通知）后走上面的重建。
    private func handleMediaServicesLost() {
        guard request != nil else { return }
        wasPlayingBeforeInterruption = isPlaying
        if isPlaying {
            pauseForSleep()  // 复用「两个内核都暂停 + 强制存进度」的路径
        }
        recoveryNotice = "系统音频服务异常，已暂停播放"
    }

    // MARK: - 拖动预览

    /// 取播放位置附近的画面用于进度条拖动预览。VLC 是自绘 CVPixelBuffer，
    /// 没有可用的 AVAssetImageGenerator，返回 nil，UI 只显示时间。
    /// AirPlay 外放时也退化：接收端画面由它自己的缓冲驱动，本机截帧会误导。
    func previewImage(at seconds: Double) async -> UIImage? {
        guard engineKind == .av, !isExternalPlayback,
              let item = player.currentItem else { return nil }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        guard let image = await previewCGImage(from: generator, at: time) else { return nil }
        return UIImage(cgImage: image)
    }

    private func previewCGImage(
        from generator: AVAssetImageGenerator,
        at time: CMTime
    ) async -> CGImage? {
        if #available(iOS 16.0, *) {
            guard let result = try? await generator.image(at: time) else { return nil }
            return result.image
        }

        let lock = NSLock()
        var resumed = false
        return await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) {
                _, image, _, _, _ in
                lock.lock()
                guard !resumed else {
                    lock.unlock()
                    return
                }
                resumed = true
                lock.unlock()
                continuation.resume(returning: image)
            }
        }
    }

    // MARK: - AirPlay 外放

    /// 回填分辨率标签：只在还空着时写一次（换集会先清空）。
    private func updateResolutionIfNeeded(from size: CGSize) {
        guard resolution.isEmpty, size.width > 0, size.height > 0 else { return }
        resolution = Self.resolutionLabel(from: size)
    }

    /// 直接显示分辨率数字（用户 2026-11-29：不要 1080P 这类标签，给「1920×1080」）。
    static func resolutionLabel(from size: CGSize) -> String {
        let w = Int(size.width)
        let h = Int(size.height)
        guard w > 0, h > 0 else { return "" }
        return "\(w)×\(h)"
    }

    /// 真实“当前视频下载速度”（不是手机全局网速）：
    /// 取 AVPlayerItem 自己的 accessLog 统计的媒体字节数 / 时间窗，单位字节/秒。
    /// `observedBitrate` 是单个分片下载瞬间的峰值，缓冲结束/事件稀疏时会卡住旧值或归零，
    /// 所以这里按累计字节做差分，能覆盖起播、卡顿恢复、正常播放各阶段。
    ///
    /// ★★2026-12-13 主线程卡死实锤（真机崩溃日志）：
    /// `item.accessLog()` 内部是 `itemasync_CopyProperty` → `_dispatch_sync_f_slow`，
    /// 同步 IPC 到 media 守护进程。片源/内核异常时这一步能阻塞十几秒——
    /// 主线程栈就死死卡在 `sampleAVSpeed` → `accessLog` → `itemasync_CopyProperty`，
    /// 系统判定 scene-update 超时（`0x8BADF00D`）直接强杀，表现正是
    /// 「播放器一直转圈、点任何按钮都没反应」。
    /// 所以读取放到后台队列，主线程只负责拿回结果后写 `@Published`。
    private func sampleAVSpeed() {
        guard let item = player.currentItem else {
            speedText = ""
            lastSpeedBytes = 0
            lastSpeedSampleAt = .distantPast
            return
        }
        guard !speedSamplePending else { return }
        speedSamplePending = true
        let firstSample = lastSpeedSampleAt == .distantPast
        // 先占住时间戳，保证后台读完之前下一拍不会重复排队。
        lastSpeedSampleAt = Date()
        Task { @MainActor [weak self] in
            let stats = await Self.readAccessLogStats(item)
            guard let self else { return }
            self.speedSamplePending = false
            guard self.player.currentItem === item else { return }
            let bytes = stats?.bytes ?? -1
            if firstSample {
                // 第一拍还没差分基准：先用媒体自身的实测吞吐（仍是该视频的下载速率）。
                let bitrate = stats?.bitrate ?? -1
                self.speedText = SpeedText.format(bytesPerSecond: bitrate > 0 ? bitrate / 8 : 0)
            } else if bytes >= 0, self.lastSpeedBytes >= 0, bytes >= self.lastSpeedBytes {
                // 后续按累计媒体字节差分：缓冲完成/事件稀疏时也能持续显示真实速度。
                let interval = Date().timeIntervalSince(self.lastSpeedSampleAt)
                if interval > 0 {
                    let label = SpeedText.format(bytesPerSecond: Double(bytes - self.lastSpeedBytes) / interval)
                    if !label.isEmpty { self.speedText = label }
                }
            }
            self.lastSpeedBytes = bytes
        }
    }

    // MARK: - AVPlayerItem 后台读取

    /// `accessLog()` 的统计值。`nonisolated` 静态方法，在后台队列上跑。
    struct AccessLogStats: Sendable {
        var bytes: Int64
        var bitrate: Double
    }

    nonisolated static func readAccessLogStats(_ item: AVPlayerItem) async -> AccessLogStats? {
        await Task.detached(priority: .utility) {
            guard let event = item.accessLog()?.events.last else { return nil }
            return AccessLogStats(bytes: event.numberOfBytesTransferred, bitrate: event.observedBitrate)
        }.value
    }

    /// `AVPlayerItem.duration`（内部同样是同步 IPC）。
    nonisolated static func readItemDuration(_ item: AVPlayerItem) async -> Double {
        await Task.detached(priority: .utility) { item.duration.seconds }.value
    }

    /// `AVPlayerItem.presentationSize`。
    nonisolated static func readPresentationSize(_ item: AVPlayerItem) async -> CGSize {
        await Task.detached(priority: .utility) { item.presentationSize }.value
    }


    /// `AVPlayerItem.error` 的文案（失败分支用）。
    nonisolated static func readItemError(_ item: AVPlayerItem) async -> String? {
        await Task.detached(priority: .utility) { item.error?.localizedDescription }.value
    }

    /// 外放状态的主判定：`isExternalPlaybackActive` KVO。
    /// route change 通知只说明音频路由变了，视频是否真的在往接收端推以这个为准。
    private func installExternalPlaybackObserver() {
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isExternalPlayback = player.isExternalPlaybackActive
                self.handleExternalPlaybackChanged(active: player.isExternalPlaybackActive)
            }
        }
    }

    /// 当前 AVPlayerItem 的地址是不是本机代理地址（回环）。用 item 实际地址兜底，
    /// 防止 proxyActive 标志与真实状态脱节。
    private var isProxyPlaybackURL: Bool {
        guard let asset = player.currentItem?.asset as? AVURLAsset else { return false }
        return HLSAdProxy.isProxyURL(asset.url.absoluteString)
    }

    private func handleExternalPlaybackChanged(active: Bool) {
        guard request != nil, engineKind == .av else { return }
        if active {
            // PiP 与 AirPlay 系统层级互斥，先收 PiP。
            if PiPPresenter.shared.isActive {
                PiPPresenter.shared.stop()
                recoveryNotice = "画中画已关闭：当前正在通过 AirPlay 播放"
            }
            // ★2026-11-30 方案 C：优先切换成「局域网代理」，投屏时**保留广告过滤**。
            //   接收端拿不到 127.0.0.1，但能拿到手机 Wi-Fi IP；把监听改绑 0.0.0.0、
            //   清单与分片地址统一用局域网 IP 重写，电视拉到的就是已剔除广告的流。
            //   拿不到局域网 IP（未连 Wi-Fi / 路由器开 AP 隔离）时自动退回原来的直连模式。
            guard proxyActive || isProxyPlaybackURL, !airplayReloading, !airplaySuspendedProxy else { return }
            let lanAvailable = HLSAdProxy.shared.prepareLANMode()
            airplaySuspendedProxy = true
            airplayReloading = true
            let resume = position
            recoveryNotice = lanAvailable ? "投屏中继续使用广告过滤" : "已为投屏关闭广告过滤"
            RLog.playback.info("airplay active: lanProxy=\(lanAvailable, privacy: .public)")
            isLoading = true
            Task {
                await loadCurrentEpisode(autoPlay: true, resumeAt: resume > 3 ? resume : nil,
                                         preferLANProxy: lanAvailable)
                self.airplayReloading = false
            }
        } else {
            // ★2026-12-01 用户反馈修复：从电视端结束投屏（或投送通道被系统收回）后，
            //   以前会立刻在本机外放续播 —— 用户听到的是「手机突然出声」，同时音频会话
            //   继续挂在 AirPlay 路由上，其它 App 的声音也会被送到电视。
            //   现在：回到本机但**保持暂停**，并主动释放音频会话，AirPlay 连接随之断开。
            airplaySuspendedProxy = false
            airplayReloading = true
            let resume = position
            recoveryNotice = "投屏已结束，已在本机暂停"
            RLog.playback.info("airplay ended: pause locally + release session")
            // 立即释放音频会话：AirPlay 路由跟着会话走，晚放一秒，其它 App 的声音
            // 就会被继续送到电视上（用户实测反馈）。续播时 togglePlay 会重新激活。
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            isLoading = true
            Task {
                // preferLANProxy = false：localURL 会因模式不一致自动重建回环监听。
                await loadCurrentEpisode(autoPlay: false,
                                         resumeAt: resume > 3 ? resume : nil,
                                         preferLANProxy: false)
                self.airplayReloading = false
                // 回到本机且暂停：释放音频会话，让系统解除 AirPlay 路由。
                self.releaseAudioSessionIfIdle()
            }
        }
    }

    // MARK: - DLNA 投屏（2026-12-01）

    /// 把当前集推给 DLNA 接收端。与 AirPlay 的本质区别：电视自己拉流，手机只当遥控器，
    /// 不占播放器、不占音频路由（用户目标：投屏后能听歌/刷抖音）。
    /// - parameter resumeAt: 起播位置（秒）。nil = 用本机当前进度（用户点投屏按钮的场景）；
    ///   投屏中换集传 0（新一集从头播，不能沿用上一集的进度）。
    func startDLNACast(device: DLNADevice, resumeAt: Double? = nil) {
        guard let req = request, let episode = req.currentEpisode else { return }
        // AirPlay 还连着时不要叠加第二种投屏（音频路由会打架）。
        guard !isExternalPlayback else {
            recoveryNotice = "请先在系统 AirPlay 里断开，再使用 DLNA 投屏"
            return
        }
        // 已经投在另一台 DLNA 设备上：先让旧设备停。
        if isDLNACasting, let previous = dlnaDevice, previous.id != device.id {
            DLNACaster.shared.stop(device: previous)
            dlnaTimer?.invalidate()
            dlnaTimer = nil
            silentKeepAlive.stop()
        }
        // 起投位置的三级取值：
        //   ① 调用方明确指定（如换集传 0）；
        //   ② 本机当前进度（用户看了一半点投屏——主场景）；
        //   ③ 还在加载中（刚进播放页就点投屏）：用历史续播点。
        // 已加载完但进度是 0，视为用户自己拉回了开头，不拿历史覆盖。
        let storedResume = (store?.resume(movie: req.movie, episodeIndex: req.episodeIndex)?.positionMs ?? 0) / 1000
        let resume: Double
        if let resumeAt {
            resume = resumeAt
        } else if position > 3 {
            resume = position
        } else if isLoading {
            resume = storedResume
        } else {
            resume = 0
        }
        isLoading = true
        errorText = nil
        Task {
            do {
                let source = try await resolveSource(request: req, episode: episode)
                var mediaURL = source.url.absoluteString
                var usingProxy = false
                // 广告过滤：把上游地址包进局域网代理，电视拉到的是已剔除广告的清单。
                if (store?.settings.skipAd ?? true), (store?.settings.adFilterProxy ?? true),
                   AdFilter.looksHls(mediaURL) {
                    let remote = mediaURL
                    let headers = source.headers
                    let proxied = await Task.detached(priority: .userInitiated) {
                        HLSAdProxy.shared.localURL(for: remote, headers: headers, lan: true)
                    }.value
                    if let proxied {
                        mediaURL = proxied
                        usingProxy = true
                    }
                }
                // 手机本地播放让位（保留 item，投屏结束后可续播）。
                player.pause()
                isPlaying = false
                let title = episode.name.isEmpty ? req.movie.name : "\(req.movie.name) · \(episode.name)"
                DLNACaster.shared.cast(device: device, mediaURL: mediaURL, title: title) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success:
                        self.dlnaDevice = device
                        self.isDLNACasting = true
                        self.dlnaDeviceName = device.name
                        self.isLoading = false
                        self.isPlaying = true
                        self.position = resume > 3 ? resume : 0
                        self.duration = 0
                        self.proxyActive = usingProxy
                        // ★静音保活对 DLNA 是**常驻**的，不只代理时：
                        //   ① 代理模式：App 要在后台给电视供流；
                        //   ② 要让控制中心/锁屏出现本 App 的「正在播放」卡片并持续可控制
                        //      （远程命令只投递给有活动音频会话的 App）；
                        //   ③ 无代理时也要活着才能轮询电视状态、接收远程命令。
                        //   会话模式按「手机上有没有别的音频在放」自动选：
                        //     · 没有 → **独占**（非混音）。只有非混音会话才能成为系统 Now Playing
                        //       App，控制中心才会出现本 App 的卡片、远程命令才能路由过来；
                        //     · 有（用户正在听歌/刷抖音）→ 混音保活，绝不打断它们。
                        //       此时控制中心归音乐 App 管，本 App 的遥控在播放器页里照样可用。
                        let otherAudio = AVAudioSession.sharedInstance().isOtherAudioPlaying
                        self.silentKeepAlive.start(exclusive: !otherAudio)
                        self.startDLNAPolling()
                        self.updateNowPlaying()
                        // 从中间起投：把本机进度记成「待 Seek」。
                        // ★不能这时立刻发 Seek：电视刚拿到地址还在 TRANSITIONING，
                        //   多数机型会回 UPnP 701 直接拒掉（表现就是「进度没同步、从头播」）。
                        //   由轮询在 PLAYING/PAUSED 状态下补发，并带重试。
                        self.dlnaPendingSeek = resume > 3 ? resume : nil
                        self.dlnaPendingSince = Date()
                        self.dlnaSeekAttempts = 0
                        self.dlnaSeekFloor = 0
                        self.dlnaSeekSyncUntil = .distantPast
                        self.recoveryNotice = "已投屏到「\(device.name)」"
                    case .failure(let error):
                        self.isLoading = false
                        self.recoveryNotice = "DLNA 投屏失败：\(error.localizedDescription)"
                    }
                }
            } catch {
                isLoading = false
                recoveryNotice = "DLNA 投屏失败：\(error.localizedDescription)"
            }
        }
    }

    /// 结束 DLNA 投屏。`resumeLocally` = 回到本机暂停态（默认），false 时直接停播。
    func stopDLNACast(resumeLocally: Bool = true) {
        dlnaTimer?.invalidate()
        dlnaTimer = nil
        if let device = dlnaDevice {
            DLNACaster.shared.stop(device: device)
        }
        silentKeepAlive.stop()
        let resume = position
        isDLNACasting = false
        dlnaDevice = nil
        dlnaDeviceName = ""
        dlnaPendingSeek = nil
        dlnaSeekAttempts = 0
        dlnaSeekFloor = 0
        dlnaSeekSyncUntil = .distantPast
        isPlaying = false
        if resumeLocally, request != nil {
            isLoading = true
            Task {
                await loadCurrentEpisode(autoPlay: false,
                                         resumeAt: resume > 3 ? resume : nil,
                                         preferLANProxy: false)
                self.releaseAudioSessionIfIdle()
            }
        }
    }

    /// 2 秒一问电视：位置/时长/播放态。电视端停止 → 结束投屏并回到本机暂停。
    private func startDLNAPolling() {
        dlnaTimer?.invalidate()
        dlnaTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isDLNACasting, let device = self.dlnaDevice else { return }
                DLNACaster.shared.status(device: device) { state, position, duration in
                    guard self.isDLNACasting else { return }
                    // 保活自愈：被中断/抢会话停掉过就拉回来（保持后台供流与控制中心在位）。
                    self.silentKeepAlive.restartIfNeeded()
                    if duration > 0, abs(duration - self.duration) > 0.5 {
                        let firstKnown = self.duration <= 0
                        self.duration = duration
                        // 时长第一次拿到：控制中心的拖动进度条依赖它（isEnabled = duration > 0），
                        // 全量刷一次信息，让锁屏马上能拖。
                        if firstKnown { self.updateNowPlaying() }
                    }
                    // ★进度同步（2026-12-01 补齐）：本机已有进度 → 等电视进入可 Seek 的状态
                    //   （PLAYING / PAUSED_PLAYBACK）再补 Seek，最多试 4 次。
                    //   一旦同步完，位置就以电视回报为准。
                    // 一直等不到可 Seek 状态（个别机型一直 TRANSITIONING / 不回状态）：
                    // 20 秒后放弃，让位置恢复跟电视走，别把 UI 冻在目标位置上。
                    if self.dlnaPendingSeek != nil,
                       Date().timeIntervalSince(self.dlnaPendingSince) > 20 {
                        self.dlnaPendingSeek = nil
                        self.dlnaSeekAttempts = 0
                        self.recoveryNotice = "电视端不支持跳转进度，已从头播放"
                    }
                    if let target = self.dlnaPendingSeek, let state {
                        let seekable = state == "PLAYING" || state == "PAUSED_PLAYBACK" || state == "PAUSED"
                        if seekable {
                            self.dlnaPendingSeek = nil
                            self.dlnaSeekAttempts += 1
                            let attempt = self.dlnaSeekAttempts
                            RLog.playback.info("dlna seek: target=\(Int(target), privacy: .public)s attempt=\(attempt, privacy: .public)")
                            DLNACaster.shared.seek(device: device, to: target) { result in
                                if case .failure(let error) = result {
                                    RLog.playback.error("dlna seek failed: \(error.localizedDescription, privacy: .public)")
                                    // 失败则放回去重试（换下一个 2s 拍），超过 4 次放弃。
                                    if self.dlnaSeekAttempts < 4, self.isDLNACasting {
                                        self.dlnaPendingSeek = target
                                    } else {
                                        self.recoveryNotice = "电视端不支持跳转进度，已从头播放"
                                        self.dlnaSeekAttempts = 0
                                    }
                                } else {
                                    self.position = target
                                    self.dlnaSeekAttempts = 0
                                    self.dlnaSeekFloor = target
                                    self.dlnaSeekSyncUntil = Date().addingTimeInterval(8)
                                    self.refreshNowPlayingTime()
                                }
                            }
                            // 这一拍先不拿电视的旧位置覆盖 UI（等 Seek 落地）。
                            return
                        }
                    }
                    if position >= 0, self.dlnaPendingSeek == nil {
                        // Seek 落地窗口内，电视可能还在报旧位置（多数会先报回 0）。
                        // 目标线以下的回包不写回，避免进度条「先掉回 0 再跳上去」。
                        let syncing = Date() < self.dlnaSeekSyncUntil
                        if !syncing || position >= self.dlnaSeekFloor - 3 {
                            self.position = position
                            if syncing { self.dlnaSeekSyncUntil = .distantPast }
                            // 控制中心/锁屏进度跟着电视走（远程播控本身靠这套信息）。
                            self.refreshNowPlayingTime()
                        }
                    }
                    // 断点续播：电视在播时按本机同样的节奏存进度（12s 一拍）。
                    if self.isPlaying, Date().timeIntervalSince(self.lastSavedAt) > 12 {
                        self.saveProgress()
                    }
                    if let state {
                        let wasPlaying = self.isPlaying
                        switch state {
                        case "PLAYING":
                            if !self.isPlaying { self.isPlaying = true }
                        case "PAUSED_PLAYBACK", "PAUSED":
                            if self.isPlaying { self.isPlaying = false }
                        case "STOPPED":
                            // 电视端停止（播完或被遥控器停掉）：存进度、结束投屏，本机保持暂停。
                            self.saveProgress(force: true, completed: false)
                            self.recoveryNotice = "电视端已停止播放"
                            self.stopDLNACast(resumeLocally: true)
                        default:
                            break
                        }
                        // 电视端暂停/继续：锁屏卡片的播放态立刻跟上。
                        if wasPlaying != self.isPlaying {
                            self.refreshNowPlayingTime()
                        }
                    }
                }
            }
        }
    }

    /// 有播放任务才占音频会话；空闲时释放，让系统解除 AirPlay 路由。
    private func releaseAudioSessionIfIdle() {
        guard !isPlaying, !isLoading, !isDLNACasting else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 播放前确保会话是激活的（可能是上面释放过）。
    private func ensureAudioSessionActive() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
        try? session.setActive(true)
    }


    /// PlayerScreen 上 AirPlay 置灰提示里的「用原生内核重试」：
    /// 清掉 VLC 强制位重新按扩展名判定。格式确实不支持 AVPlayer 时会走失败安全网换回 VLC。
    func retryWithNativeEngine() {
        forceVLC = false
        guard request != nil else { return }
        let resume = position
        isLoading = true
        Task { await loadCurrentEpisode(autoPlay: true,
                                        resumeAt: resume > 3 ? resume : nil) }
    }

    // MARK: - 失败后的手动恢复（系统弹窗按钮）

    var canSwitchLineManually: Bool {
        guard let req = request else { return false }
        return req.groupIndex + 1 < req.groups.count
    }

    /// 播放失败弹窗的「重试」：原地重载当前集（保留位置）。
    func retryAfterFailure() {
        errorText = nil
        guard request != nil else { return }
        let resume = position
        isLoading = true
        Task { await loadCurrentEpisode(autoPlay: true,
                                        resumeAt: resume > 3 ? resume : nil) }
    }

    /// 播放失败弹窗的「切换线路」：手动换下一条线路（自动恢复用尽后给用户的出口）。
    func switchLineAfterFailure() {
        errorText = nil
        if !switchToNextLine() {
            isLoading = false
            errorText = "没有可切换的线路"
        }
    }

    // MARK: - 系统集成

    private func configureAudioSession() {
        // .allowAirPlay：视频走 AirPlay 外放必需；不声明时部分场景路由选择器根本不出 TV。
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
        try? session.setActive(true)
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in
                if !self.isPlaying { self.togglePlay() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in
                if self.isPlaying { self.togglePlay() }
            }
            return .success
        }
        // 耳机单击的标准通道（部分耳机只发 toggle 不发 play/pause）。
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in self.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in
                guard self.canNext else { return }
                self.nextEpisode()
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in
                guard self.canPrevious else { return }
                self.previousEpisode()
            }
            return .success
        }
        // 快进/快退：用设置里的秒数（默认 ±10s）。skip* 带 interval，seek* 是纯按键，
        // 部分车型/耳机只走后者，两条都注册。设置值在 handler 内现读（store 晚于 init 挂载）。
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: 10.0)]
        center.skipForwardCommand.addTarget { [weak self] event in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            let eventInterval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 0
            Task { @MainActor in
                let fallback = TimeInterval(self.store?.settings.seekForward ?? 10)
                self.skip(eventInterval > 0 ? eventInterval : fallback)
            }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: 10.0)]
        center.skipBackwardCommand.addTarget { [weak self] event in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            let eventInterval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 0
            Task { @MainActor in
                let fallback = TimeInterval(self.store?.settings.seekBackward ?? 10)
                self.skip(eventInterval > 0 ? -eventInterval : -fallback)
            }
            return .success
        }
        center.seekForwardCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in self.skip(TimeInterval(self.store?.settings.seekForward ?? 10)) }
            return .success
        }
        center.seekBackwardCommand.addTarget { [weak self] _ in
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in self.skip(-TimeInterval(self.store?.settings.seekBackward ?? 10)) }
            return .success
        }
        // 倍速：控制中心/锁屏直接可调，两内核都支持（VLC setRate 有实现）。
        center.changePlaybackRateCommand.supportedPlaybackRates =
            [0.5, 0.75, 1.0, 1.25, 1.5, 2.0].map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in self.setRate(event.playbackRate) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            guard let self, self.remoteHasSession else { return .noSuchContent }
            Task { @MainActor in self.seek(to: event.positionTime) }
            return .success
        }
        refreshRemoteCommandAvailability()
    }

    /// 远程命令可用态：没有会话/没有上下一集时如实置灰，
    /// 而不是「返回成功但什么都没发生」。跟随 updateNowPlaying 的调用点刷新。
    private func refreshRemoteCommandAvailability() {
        let center = MPRemoteCommandCenter.shared()
        let hasSession = request != nil
        remoteHasSession = hasSession
        center.playCommand.isEnabled = hasSession
        center.pauseCommand.isEnabled = hasSession
        center.togglePlayPauseCommand.isEnabled = hasSession
        center.nextTrackCommand.isEnabled = hasSession && canNext
        center.previousTrackCommand.isEnabled = hasSession && canPrevious
        center.skipForwardCommand.isEnabled = hasSession
        center.skipBackwardCommand.isEnabled = hasSession
        // 快进键的候选间隔跟随用户设置（handler 内也会按设置现读）。
        center.skipForwardCommand.preferredIntervals =
            [NSNumber(value: Double(store?.settings.seekForward ?? 10))]
        center.skipBackwardCommand.preferredIntervals =
            [NSNumber(value: Double(store?.settings.seekBackward ?? 10))]
        center.seekForwardCommand.isEnabled = hasSession
        center.seekBackwardCommand.isEnabled = hasSession
        center.changePlaybackPositionCommand.isEnabled = hasSession && duration > 0
        // 倍速：DLNA 由电视端决定，控制中心不给调。
        center.changePlaybackRateCommand.isEnabled = hasSession && !isDLNACasting
    }

    /// 锁屏/控制中心显示的播放倍速：DLNA 由电视端决定，恒为 1。
    private var nowPlayingRate: Float { isDLNACasting ? 1 : rate }

    private func updateNowPlaying() {
        refreshRemoteCommandAvailability()
        guard let req = request else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            // 剧集卡片的三段语义：Title=剧名，Artist=集名，Album=片源名。
            MPMediaItemPropertyArtist: episodeTitle,
            MPMediaItemPropertyAlbumTitle: req.site.presentableName,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? nowPlayingRate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(nowPlayingRate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            // duration 拿不到（HLS 直播流/元数据缺失）按直播处理，锁屏不显示进度条。
            MPNowPlayingInfoPropertyIsLiveStream: duration <= 0
        ]
        // 控制中心/锁屏的播放态（暂停时进度条不再自己走）。
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyPlaybackProgress] = min(1, max(0, position / duration))
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        loadArtworkIfNeeded(for: req.movie)
    }

    /// 只刷锁屏上的「已播时长 / 倍速 / 进度百分比」三个字段。
    /// 局部 merge 现有字典，不重发全量信息（也绝不触发封面重新下载）。
    private func refreshNowPlayingTime() {
        guard request != nil else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        guard info != nil else {
            // 全量信息还没写入过（比如刚起播第一拍），交给完整路径。
            updateNowPlaying()
            return
        }
        info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info?[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? nowPlayingRate : 0
        if duration > 0 {
            info?[MPNowPlayingInfoPropertyPlaybackProgress] = min(1, max(0, position / duration))
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    /// 封面：同一部片只下载一次（缓存按海报 URL）；换集时取消在途请求，
    /// 回包用 movie id 校验，避免旧图覆盖新集。
    private func loadArtworkIfNeeded(for movie: Movie) {
        let poster = movie.pic
        guard !poster.isEmpty else { return }
        if let cached = artworkCache[poster] {
            applyArtwork(cached)
            return
        }
        // 这张图已经在下载中：不重复发请求
        guard artworkInFlightKey != poster else { return }
        guard let url = URL(string: poster) else { return }
        artworkTask?.cancel()
        artworkInFlightKey = poster
        let movieID = movie.id
        artworkTask = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.artworkTask = nil
                self.artworkInFlightKey = nil
                guard let data, let image = UIImage(data: data) else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                if self.artworkCache.count > 30 { self.artworkCache.removeAll(keepingCapacity: true) }
                self.artworkCache[poster] = artwork
                // 回包时可能已经换到下一集了：只有还是这部片才套用。
                if self.request?.movie.id == movieID {
                    self.applyArtwork(artwork)
                }
            }
        }
        artworkTask?.resume()
    }

    /// 把封面合进当前锁屏字典（保留其余字段，不整包覆盖）。
    private func applyArtwork(_ artwork: MPMediaItemArtwork) {
        var current = MPNowPlayingInfoCenter.default().nowPlayingInfo
        guard current != nil else { return }  // 会话已清空，无需再套
        current?[MPMediaItemPropertyArtwork] = artwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = current
    }
}
