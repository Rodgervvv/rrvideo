import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import SwiftUI

#if canImport(MobileVLCKit)
// iOS 的模块名是 MobileVLCKit
import MobileVLCKit
#elseif canImport(VLCKit)
// macOS 的模块名是 VLCKit（同为 3.x 版本族，API 面一致）
import VLCKit
#endif

#if canImport(MobileVLCKit) || canImport(VLCKit)

/// MobileVLCKit 桥：只暴露播放宿主需要的最小面，AVPlayer 与 VLC 共用同一套状态。
final class VLCBridge: NSObject, VLCMediaPlayerDelegate {
    static let isAvailable = true

    private let player = VLCMediaPlayer()
    /// 当前 media 引用：`player.media` 在播放中可能被内核置空，统计要用我们自己这份。
    private var currentMedia: VLCMedia?

    var onProgress: ((Double, Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    /// 打开/缓冲状态：起播与卡顿恢复时播放器中央键要显示加载态。
    var onBufferingChanged: ((Bool) -> Void)?
    var onEnded: (() -> Void)?
    var onError: ((String) -> Void)?

    override init() {
        super.init()
        player.delegate = self
    }

    func load(url: URL, headers: [String: String], rate: Float, startAt: Double, autoPlay: Bool) {
        player.stop()
        let media = VLCMedia(url: url)
        if let ua = headers["User-Agent"], !ua.isEmpty {
            media.addOption(":http-user-agent=\(ua)")
        }
        if let referer = headers["Referer"], !referer.isEmpty {
            media.addOption(":http-referrer=\(referer)")
        }
        if let origin = headers["Origin"], !origin.isEmpty {
            media.addOption(":http-origin=\(origin)")
        }
        media.addOption(":network-caching=1500")
        media.addOption(":http-reconnect=true")
        if startAt > 3 {
            media.addOption(":start-time=\(Int(startAt))")
        }
        player.media = media
        currentMedia = media
        player.rate = rate
        if autoPlay { player.play() }
    }

    func play() { player.play() }
    func pause() { player.pause() }
    func stop() { player.stop() }

    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        player.time = VLCTime(int: Int32(seconds * 1000))
    }

    func setRate(_ value: Float) {
        player.rate = value
    }

    var isPlaying: Bool { player.isPlaying }

    /// 当前视频分辨率（解码器出画后才有值；未出画时为 .zero）。
    /// 播放宿主用它生成清晰度标签（4K / 1080P …）。
    var videoSize: CGSize { player.videoSize }

    /// 网速文案：取 libVLC 统计的输入码率（inputBitrate，单位字节/秒）。
    /// 缓冲区满/刚起播时可能为 0，返回空串由 UI 隐藏。
    var statisticsSpeedText: String {
        guard let stats = currentMedia?.statistics else { return "" }
        return SpeedText.format(bytesPerSecond: Double(stats.inputBitrate))
    }

    func attach(_ view: PlatformView) {
        player.drawable = view
    }

    func detach(_ view: PlatformView) {
        if let current = player.drawable as? PlatformView, current === view {
            player.drawable = nil
        }
    }

    // MARK: 轨道

    struct Track {
        var name: String
        var index: Int32
    }

    var audioTracks: [Track] {
        let names = player.audioTrackNames
        let indexes = player.audioTrackIndexes
        var result: [Track] = []
        for (offset, name) in names.enumerated() {
            guard offset < indexes.count, let number = indexes[offset] as? NSNumber else { continue }
            result.append(Track(name: name as? String ?? "音轨", index: number.int32Value))
        }
        return result
    }

    var subtitleTracks: [Track] {
        let names = player.videoSubTitlesNames
        let indexes = player.videoSubTitlesIndexes
        var result: [Track] = []
        for (offset, name) in names.enumerated() {
            guard offset < indexes.count, let number = indexes[offset] as? NSNumber else { continue }
            result.append(Track(name: name as? String ?? "字幕", index: number.int32Value))
        }
        return result
    }

    func selectAudio(_ index: Int32) {
        player.currentAudioTrackIndex = index
    }

    func selectSubtitle(_ index: Int32) {
        player.currentVideoSubTitleIndex = index
    }

    // MARK: VLCMediaPlayerDelegate

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let state = player.state
        switch state {
        case .opening, .buffering:
            onBufferingChanged?(true)
        case .playing:
            onBufferingChanged?(false)
            onPlayingChanged?(true)
        case .paused, .stopped:
            onBufferingChanged?(false)
            onPlayingChanged?(false)
        case .ended:
            onBufferingChanged?(false)
            onPlayingChanged?(false)
            onEnded?()
        case .error:
            onBufferingChanged?(false)
            onPlayingChanged?(false)
            onError?("VLC 内核无法解码该媒体")
        default:
            break
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let position = Double(player.time.intValue) / 1000.0
        let duration = Double(player.media?.length.intValue ?? 0) / 1000.0
        onProgress?(position, duration)
    }
}

#else

/// 未链接 MobileVLCKit 时的空实现：所有调用安全降级，工程仍可编译运行。
final class VLCBridge: NSObject {
    static let isAvailable = false
    struct Track { var name: String; var index: Int32 }

    var onProgress: ((Double, Double) -> Void)?
    var onPlayingChanged: ((Bool) -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onEnded: (() -> Void)?
    var onError: ((String) -> Void)?

    func load(url: URL, headers: [String: String], rate: Float, startAt: Double, autoPlay: Bool) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(to seconds: Double) {}
    func setRate(_ value: Float) {}
    var isPlaying: Bool { false }
    /// 未链接 VLCKit 时（如 iOS 工程没跑 fetch-vlckit.sh）没有分辨率可报。
    var videoSize: CGSize { .zero }
    var statisticsSpeedText: String { "" }
    func attach(_ view: PlatformView) {}
    func detach(_ view: PlatformView) {}
    var audioTracks: [Track] { [] }
    var subtitleTracks: [Track] { [] }
    func selectAudio(_ index: Int32) {}
    func selectSubtitle(_ index: Int32) {}
}

#endif

struct VLCVideoSurface: PlatformViewRepresentable {
    let bridge: VLCBridge

    func makePlatformView(context: Context) -> PlatformView {
        let view = PlatformView()
        #if os(iOS)
        view.backgroundColor = .black
        #else
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        #endif
        bridge.attach(view)
        return view
    }

    func updatePlatformView(_ view: PlatformView, context: Context) {
        bridge.attach(view)
    }

    static func dismantlePlatformView(_ view: PlatformView, coordinator: ()) {
        // drawable 由下次 makePlatformView 覆盖；这里不主动置空，避免收起全屏时黑屏闪烁。
    }
}
