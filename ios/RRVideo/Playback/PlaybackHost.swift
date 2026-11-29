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
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var buffered: Double = 0
    @Published private(set) var rate: Float = 1.0
    @Published private(set) var errorText: String?
    @Published private(set) var episodeTitle: String = ""
    @Published private(set) var title: String = ""
    @Published var aspectMode: AspectMode = .fit
    @Published var sleepDeadline: Date?
    @Published private(set) var sleepRemaining: TimeInterval = 0
    /// 画中画是否在跑。由 `PiPPresenter.onChange` 回写，UI 据此换图标。
    @Published private(set) var isPiPActive = false

    let player = AVPlayer()
    let vlc = VLCBridge()
    /// 广告跳过第二层（兜底 seek）。第一层是本机 HLS 代理。
    let adSkip = AdSkipEngine()
    @Published private(set) var engineKind: EngineKind = .av

    enum EngineKind {
        case av
        case vlc
    }

    private weak var store: AppStore?
    private var forceVLC = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var sleepTimer: Timer?
    private var lastSavedAt = Date.distantPast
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
    private var audioObservers: [NSObjectProtocol] = []
    private var wasPlayingBeforeInterruption = false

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
    }

    func attach(store: AppStore) {
        self.store = store
    }

    // MARK: - 对外控制

    func start(request: PlaybackRequest) {
        OrientationManager.shared.enterPlayer()
        // PiP 的常驻源图层绑在这个全局 AVPlayer 上（不是全屏播放页那块视图）：
        // 播放页收起后图层还在，悬浮窗才能继续放。
        PiPPresenter.shared.bind(player: player)
        self.request = request
        resetRecoveryState()
        title = request.movie.name
        episodeTitle = request.currentEpisode?.name ?? ""
        isFullPlayerPresented = true
        rate = store?.settings.preferredRate ?? 1.0
        didApplyInitialSeek = false
        forceVLC = false
        engineKind = .av
        errorText = nil
        position = 0
        duration = 0
        proxyActive = false
        adRetried = false
        adSkip.reset()
        Task { await loadCurrentEpisode(autoPlay: true) }
    }

    func presentFull() {
        guard request != nil else { return }
        OrientationManager.shared.enterPlayer()
        isFullPlayerPresented = true
    }

    func collapse() {
        isFullPlayerPresented = false
        OrientationManager.shared.exitPlayer()
    }

    func togglePlay() {
        if engineKind == .vlc {
            if isPlaying {
                vlc.pause()
                isPlaying = false
                saveProgress(force: true)
            } else {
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
        if engineKind == .vlc {
            vlc.seek(to: clamped)
            position = clamped
            return
        }
        let tolerance = precise ? CMTime.zero : CMTime(seconds: 0.4, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
        position = clamped
    }

    func skip(_ delta: Double) {
        seek(to: position + delta)
    }

    func setRate(_ value: Float) {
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
        saveProgress(force: true)
        PiPPresenter.shared.stop()
        PiPPresenter.shared.bind(player: nil)
        player.pause()
        player.replaceCurrentItem(with: nil)
        vlc.stop()
        request = nil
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
        adSkip.reset()
        UIApplication.shared.isIdleTimerDisabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
    private func beginEpisodeLoad() {
        proxyActive = false
        adRetried = false
        adSkip.reset()
        lastProgressAt = Date()
        lastObservedPosition = -1
        didObservePlayback = false
    }

    private func loadCurrentEpisode(autoPlay: Bool, resumeAt: Double? = nil) async {
        guard let req = request, let episode = req.currentEpisode else {
            errorText = "没有可播放的剧集"
            return
        }
        // 新一次加载开始：允许后续失败再次进入恢复流程。
        recoveryInFlight = false
        loadToken += 1
        let token = loadToken
        isLoading = true
        errorText = nil

        do {
            let source = try await resolveSource(request: req, episode: episode)
            guard token == loadToken else { return }
            upstreamURL = source.url
            let settings = store?.settings
            let skipAd = settings?.skipAd ?? true

            // ---- 第一层：本机 HLS 代理（清单层剔除广告分片，播放器看不到广告）----
            var playURL = source.url
            if skipAd, settings?.adFilterProxy ?? true, !adRetried,
               AdFilter.looksHls(source.url.absoluteString) {
                // 建监听要等 NWListener 就绪，不能占着主线程等（最坏几百毫秒会肉眼可见）
                let remote = source.url.absoluteString
                let headers = source.headers
                let proxied = await Task.detached(priority: .userInitiated) {
                    HLSAdProxy.shared.localURL(for: remote, headers: headers)
                }.value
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

            if !proxyActive, skipAd, AdFilter.looksHls(source.url.absoluteString) {
                // ---- 第二层：自己抓清单算区间，播放中前跳 ----
                await adSkip.prepare(url: source.url.absoluteString, site: req.site, now: startAt)
                guard token == loadToken else { return }
                if startAt > 0 { startAt = adSkip.startPosition(startAt) }
            }

            if useVLC {
                engineKind = .vlc
                player.pause()
                player.replaceCurrentItem(with: nil)
                duration = 0
                position = startAt
                vlc.load(url: playURL, headers: source.headers, rate: rate,
                         startAt: startAt, autoPlay: autoPlay)
                isLoading = false
                isPlaying = autoPlay
                if autoPlay {
                    UIApplication.shared.isIdleTimerDisabled = store?.settings.keepAwake ?? true
                }
                store?.recordOpen(movie: req.movie, episodeIndex: req.episodeIndex,
                                  episodeName: episode.name)
                updateNowPlaying()
                return
            }

            engineKind = .av
            vlc.stop()
            let asset = AVURLAsset(url: playURL, options: assetOptions(for: source))
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 8
            player.replaceCurrentItem(with: item)
            observeStatus(item)
            isLoading = false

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
            store?.recordOpen(movie: req.movie, episodeIndex: req.episodeIndex,
                              episodeName: episode.name)
            updateNowPlaying()
        } catch {
            guard token == loadToken else { return }
            isLoading = false
            isPlaying = false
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
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    self.isLoading = false
                    if self.duration <= 0 {
                        let seconds = item.duration.seconds
                        if seconds.isFinite, seconds > 0 { self.duration = seconds }
                    }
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
                        Task { await self.loadCurrentEpisode(autoPlay: true) }
                        return
                    }
                    // ★安全网 ②：AVPlayer 不支持该容器 → 换 VLC 内核
                    if VLCBridge.isAvailable && !self.forceVLC {
                        self.forceVLC = true
                        self.errorText = nil
                        Task { await self.loadCurrentEpisode(autoPlay: true,
                                                             resumeAt: self.position) }
                    } else {
                        self.handlePlaybackFailure(item.error?.localizedDescription ?? "视频解码失败")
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
                guard let self, let item = self.player.currentItem else { return }
                if self.duration <= 0 {
                    let seconds = item.duration.seconds
                    if seconds.isFinite, seconds > 0 { self.duration = seconds }
                }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.position = max(0, seconds)
                    self.noteProgress(seconds)
                }
                if let range = item.loadedTimeRanges.first?.timeRangeValue {
                    self.buffered = range.start.seconds + range.duration.seconds
                }
                self.isPlaying = self.player.timeControlStatus == .playing
                // 广告兜底 seek：命中区间就前跳（内部有 1.5s 冷却与次数上限，不会打风暴）。
                // 运行时读开关：用户播到一半关掉「自动跳过广告」要立刻撤防。
                let skipAd = self.store?.settings.skipAd ?? true
                if skipAd, !self.proxyActive, self.isPlaying,
                   let target = self.adSkip.maybeSkip(current: self.position) {
                    self.seek(to: target, precise: true)
                } else if !skipAd, self.adSkip.intervalCount > 0 {
                    self.adSkip.reset()
                }
                if Date().timeIntervalSince(self.lastSavedAt) > 12 {
                    self.saveProgress()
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
            }
        }
        vlc.onPlayingChanged = { [weak self] playing in
            Task { @MainActor in
                guard let self, self.engineKind == .vlc else { return }
                self.isPlaying = playing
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
                }
            }
        }
        vlc.onError = { [weak self] message in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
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
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForStall() }
        }
    }

    private func checkForStall() {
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
    }

    private func handleAudioInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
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
        // 耳机拔出：系统不会自动暂停，必须自己停，否则会突然外放。
        if reason == .oldDeviceUnavailable, isPlaying {
            togglePlay()
        }
    }

    // MARK: - 拖动预览

    /// 取播放位置附近的画面用于进度条拖动预览。VLC 是自绘 CVPixelBuffer，
    /// 没有可用的 AVAssetImageGenerator，返回 nil，UI 只显示时间。
    func previewImage(at seconds: Double) async -> UIImage? {
        guard engineKind == .av,
              let item = player.currentItem else { return nil }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 180)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        guard let (image, _) = try? await generator.image(at: time) else { return nil }
        return UIImage(cgImage: image)
    }

    // MARK: - 系统集成

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.togglePlay()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.togglePlay()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextEpisode() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousEpisode() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let req = request else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: episodeTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let url = URL(string: req.movie.pic) {
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let data, let image = UIImage(data: data) else { return }
                DispatchQueue.main.async {
                    var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
                    current[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = current
                }
            }.resume()
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
