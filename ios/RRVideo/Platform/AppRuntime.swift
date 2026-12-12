import SwiftUI

// MARK: - 应用通知名
//
// `rrOpenPlayer` 原本定义在 RootView（iOS 专用）里，Mac 的 PiP 回调也要用。
extension Notification.Name {
    static let rrOpenPlayer = Notification.Name("rr.openPlayer")
}

// MARK: - 应用运行时能力：常亮、设备信息、剪贴板、分享、状态栏
//
// 这些在 iOS 上是 `UIApplication` / `UIDevice` / `UIPasteboard` 的直接调用；
// macOS 上分别换成 `ProcessInfo.beginActivity` / `ProcessInfo` / `NSPasteboard`。
// 统一收口后，PlaybackHost、PlayerScreen、MineView 里的调用点不再出现 `#if`。

@MainActor
enum AppRuntime {

    // MARK: 常亮（播放中禁止休眠）

    /// 等价于 `UIApplication.shared.isIdleTimerDisabled`。
    /// iOS：系统空闲计时器；macOS：`ProcessInfo` 活动断言（idleSystemSleepDisabled）。
    /// 仍然是幂等的：重复置同一值不会叠加断言。
    static func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #else
        struct Token { static var activity: NSObjectProtocol? }
        if disabled {
            guard Token.activity == nil else { return }
            Token.activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "RR 影视正在播放视频"
            )
        } else {
            if let activity = Token.activity {
                ProcessInfo.processInfo.endActivity(activity)
                Token.activity = nil
            }
        }
        #endif
    }

    // MARK: 设备信息（诊断用）

    static var deviceSummary: String {
        #if os(iOS)
        return "\(UIDevice.current.model) / iOS \(UIDevice.current.systemVersion)"
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(machineModel) / macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #endif
    }

    #if os(macOS)
    /// 从 `hw.model` 读机型标识（MacBookPro18,3 之类），读不到就退回 hostName。
    private static var machineModel: String {
        var value: String?
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
        process.arguments = ["-n", "hw.model"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let text, !text.isEmpty { value = text }
        }
        return value ?? ProcessInfo.processInfo.hostName
    }
    #endif

    // MARK: 剪贴板

    static func copyToPasteboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    // MARK: 分享文件

    /// 系统分享面板：iOS = `UIActivityViewController`，macOS = `NSSharingServicePicker`。
    /// `anchor` 在 macOS 上需要一块视图来锚定气泡；给 nil 时用主窗口内容视图。
    #if os(iOS)
    static func share(url: URL) {
        presentActivitySheet(url: url)
    }
    #else
    static func share(url: URL, anchor: NSView? = nil) {
        let picker = NSSharingServicePicker(items: [url])
        let anchorView = anchor ?? NSApp.keyWindow?.contentView
        if let anchorView {
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        }
    }
    #endif

    #if os(iOS)
    private static func presentActivitySheet(url: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad/分屏需要锚点；iPhone 上是底部 sheet，传 popover 配置也无害。
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
    #endif

    // MARK: 退出前收尾

    /// App 即将终止时的收尾通知（iOS `willTerminate`；macOS `NSApplication.willTerminate`）。
    static var willTerminateNotification: Notification.Name {
        #if os(iOS)
        UIApplication.willTerminateNotification
        #else
        NSApplication.willTerminateNotification
        #endif
    }

    /// 进入后台（iOS）；macOS 关闭窗口/失活时没有完全等价的通知，投屏释放由
    /// `PlaybackHost` 的播放状态变化兜底，因此这里返回一个永不触发的名字。
    static var didEnterBackgroundNotification: Notification.Name {
        #if os(iOS)
        UIApplication.didEnterBackgroundNotification
        #else
        Notification.Name("rr.mac.appDidDeactivate")
        #endif
    }
}
