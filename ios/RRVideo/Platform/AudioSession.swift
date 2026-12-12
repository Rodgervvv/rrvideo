import AVFoundation

// MARK: - 音频会话能力
//
// iOS 上大量语义挂在 `AVAudioSession` 上（分类、激活、中断、路由变化）。
// macOS **没有** AVAudioSession（`API_UNAVAILABLE(macos)`），也没有「音频中断」
// 与「耳机拔出」这套通知。共用播放宿主不能整段 `#if os(iOS)`：
// 中断恢复逻辑是有价值的（macOS 上表现为「系统切换输出设备」），
// 所以这里把「会话」与「事件」拆成两个小块，Mac 实现为空操作 / 设备变化监听。

/// 会话配置：iOS 直接映射 AVAudioSession 的 category/mode/options。
struct AudioSessionConfiguration {
    /// iOS 的 `AVAudioSession.Category`；Mac 上忽略。
    enum Category {
        case playback
        case ambient
    }
    /// iOS 的 `AVAudioSession.Mode`；Mac 上忽略。
    enum Mode {
        case `default`
        case moviePlayback
    }

    var category: Category = .playback
    var mode: Mode = .moviePlayback
    /// 视频投 AirPlay 需要 `.allowAirPlay`，其它 App 的音频要共存时用 `.mixWithOthers`。
    var allowAirPlay = false
    var mixWithOthers = false
    var duckOthers = false

    static let movie = AudioSessionConfiguration(category: .playback, mode: .moviePlayback, allowAirPlay: true)
    static let mixing = AudioSessionConfiguration(category: .playback, mode: .default, mixWithOthers: true)
}

/// 音频会话：只有 setCategory / setActive / isOtherAudioPlaying 三个面。
@MainActor
protocol AudioSessionProviding {
    func configure(_ configuration: AudioSessionConfiguration)
    func activate()
    func deactivate()
    /// 是否有其它 App 正在出声（决定中断结束后要不要自动续播 / 保活是否独占）。
    var isOtherAudioPlaying: Bool { get }
}

// MARK: - iOS 实现：语义与旧代码逐条对应

#if os(iOS)
@MainActor
final class SystemAudioSession: AudioSessionProviding {
    func configure(_ configuration: AudioSessionConfiguration) {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = []
        if configuration.allowAirPlay { options.insert(.allowAirPlay) }
        if configuration.mixWithOthers { options.insert(.mixWithOthers) }
        if configuration.duckOthers { options.insert(.duckOthers) }
        let category: AVAudioSession.Category = configuration.category == .ambient ? .ambient : .playback
        let mode: AVAudioSession.Mode = configuration.mode == .moviePlayback ? .moviePlayback : .default
        try? session.setCategory(category, mode: mode, options: options)
    }

    func activate() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    var isOtherAudioPlaying: Bool {
        AVAudioSession.sharedInstance().isOtherAudioPlaying
    }
}
#endif

// MARK: - macOS 实现：没有会话，激活/释放是空操作

#if os(macOS)
@MainActor
final class SystemAudioSession: AudioSessionProviding {
    func configure(_ configuration: AudioSessionConfiguration) {
        // macOS 没有 AVAudioSession：输出设备由系统设置决定，App 无法独占。
        // 即将播放时保留「防休眠」交给 AppRuntime.setIdleTimerDisabled。
    }

    func activate() {}
    func deactivate() {}

    var isOtherAudioPlaying: Bool { false }
}
#endif

// MARK: - 音频事件
//
// iOS：中断 / 路由变化 / 媒体服务重置，四个系统通知，语义完整保留。
// macOS：没有中断通知；路由变化由 `AVAudioEngine` 的配置变更通知近似替代，
// 监听 `AVAudioEngineConfigurationChange` 以在「用户切换输出设备」时刷新一次状态。

/// 播放宿主关心的音频事件。
enum AudioEvent {
    /// 代表「被别的音频打断」→ 暂停。
    case interruptedBegan
    /// 打断结束；`shouldResume` = 系统建议恢复播放。
    case interruptedEnded(shouldResume: Bool)
    /// 原本的输出设备被拔掉/断开（非 AirPlay）→ 需要暂停，避免突然外放。
    case oldDeviceUnavailable(wasAirPlay: Bool)
    /// 新输出设备接入 / 输出配置变化 → 只需刷新展示，不打断。
    case outputChanged
    /// 媒体服务被系统重置 → 整链重建。
    case mediaServicesReset
    /// 媒体服务丢失 → 此刻什么都播不了，先暂停。
    case mediaServicesLost
}

/// 音频通知的安装器：宿主在 init 里装一次，用返回的 token 数组在 deinit 里拆掉。
@MainActor
protocol AudioEventObserving {
    /// 注册监听；回调固定派发到主线程。
    func install(handler: @escaping (AudioEvent) -> Void) -> [NSObjectProtocol]
}

#if os(iOS)
@MainActor
final class SystemAudioEvents: AudioEventObserving {
    func install(handler: @escaping (AudioEvent) -> Void) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []

        tokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                handler(.interruptedBegan)
            case .ended:
                let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                handler(.interruptedEnded(shouldResume: options.contains(.shouldResume)))
            @unknown default:
                break
            }
        })

        tokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            switch reason {
            case .oldDeviceUnavailable:
                let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                    as? AVAudioSessionRouteDescription
                let wasAirPlay = previous?.outputs.contains { $0.portType == .airPlay } ?? false
                handler(.oldDeviceUnavailable(wasAirPlay: wasAirPlay))
            default:
                handler(.outputChanged)
            }
        })

        // 媒体服务被系统强杀/重置：会话配置失效、AVPlayerItem 可能报废。
        tokens.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { _ in
            handler(.mediaServicesReset)
        })
        tokens.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: .main
        ) { _ in
            handler(.mediaServicesLost)
        })
        return tokens
    }
}
#endif

#if os(macOS)
@MainActor
final class SystemAudioEvents: AudioEventObserving {
    func install(handler: @escaping (AudioEvent) -> Void) -> [NSObjectProtocol] {
        // macOS 没有 AVAudioSession 中断/路由通知。切换输出设备时 CoreAudio 会发
        // AVAudioEngineConfigurationChange，这里只做一件有意义的事：
        // 把「输出配置变了」报给宿主刷新展示，不打断播放。
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { _ in
            handler(.outputChanged)
        }
        return [token]
    }
}
#endif
