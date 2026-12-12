import SwiftUI

#if os(macOS)

// MARK: - macOS 应用入口
//
// 三个场景：
//   1. `WindowGroup`  —— 主窗口（左侧媒体库侧栏 + 内容），最小 860×560；
//   2. `Window`       —— 播放器独立窗口（按需打开，主窗口保持可浏览）；
//   3. `Settings`     —— 独立设置窗口（⌘, 由系统菜单提供），单页分组 + 子页推送。
//
// 与 iOS 完全共用 AppStore / AppRouter / DialogCenter / PlaybackHost，
// 差异只在壳层（侧栏、窗口、菜单命令）。

@main
struct RRVideoMacApp: App {
    // ★外观必须在 App 起来之前就锁死：`NSApp` 在 `init` 里还是 nil，异步也没保证；
    //   交给 delegate 的 `applicationDidFinishLaunching` 是唯一确定的时机。
    //   否则 NavigationSplitView 的侧栏（系统 NSVisualEffectView .sidebar 材质）
    //   会跟随系统浅色外观 → 「白底 + 白字」不可读（首轮实机截图就是这个现象）。
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()
    @StateObject private var router = AppRouter()
    @StateObject private var dialogs = DialogCenter()
    @StateObject private var playback = PlaybackHost()

    var body: some Scene {
        WindowGroup("RR 影视") {
            MacRootView()
                .environmentObject(store)
                .environmentObject(router)
                .environmentObject(dialogs)
                .environmentObject(playback)
                .environment(\.hdPosterEnabled, store.settings.hdPoster)
                .preferredColorScheme(.dark)
                .tint(AppTheme.accent)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear {
                    playback.attach(store: store)
                    if let window = NSApp.windows.first {
                        window.titlebarAppearsTransparent = true
                        window.styleMask.insert(.fullSizeContentView)
                        window.backgroundColor = .black
                        // 窗口级别再兜一次：侧栏材质读的是窗口外观。
                        window.appearance = NSAppearance(named: .darkAqua)
                    }
                    #if DEBUG
                    MacSnapshot.captureIfRequested()
                    // `--args -autoplayURL <直链>`：直接起播，验证播放器窗口链路。
                    let args = ProcessInfo.processInfo.arguments
                    if let index = args.firstIndex(of: "-autoplayURL"), args.indices.contains(index + 1) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            playback.debugStart(urlString: args[index + 1])
                        }
                    }
                    #endif
                }
        }
        .defaultSize(width: 1280, height: 800)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands { MacCommands(playback: playback, router: router) }

        // 播放器独立窗口：由 PlaybackHost 的 `isFullPlayerPresented` 驱动开关。
        // 用 `Window` 而不是 `WindowGroup`：播放器永远只有一份。
        Window("RR 影视 — 播放", id: MacWindowID.player) {
            PlayerScreen()
                .environmentObject(store)
                .environmentObject(router)
                .environmentObject(dialogs)
                .environmentObject(playback)
                .preferredColorScheme(.dark)
                .tint(AppTheme.accent)
                .onDisappear {
                    // 用户直接关窗口 = 退出播放（与 iOS 的返回行为一致）。
                    if playback.isFullPlayerPresented { playback.stop() }
                }
        }
        .defaultSize(width: 1100, height: 700)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)

        // 独立设置窗口（macOS 惯例：⌘, 由系统 App 菜单自动提供）。
        Settings {
            MacSettingsView()
                .environmentObject(store)
                .environmentObject(router)
                .environmentObject(dialogs)
                .environmentObject(playback)
                .preferredColorScheme(.dark)
                .tint(AppTheme.accent)
        }
        .defaultSize(width: 900, height: 520)
    }
}

enum MacWindowID {
    static let player = "rr.player"
}

/// 应用级外观：整个进程固定深色（与 iOS 的「统一夜间模式」一致）。
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        for window in NSApp.windows {
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = .black
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

#if DEBUG
/// 开发期渲染自检：`open -a RR影视 --args -snapshotTo /tmp/rr.png`
/// 调用 `cacheDisplay` 把主窗口内容视图画到位图并写出 —— 不依赖「屏幕录制」权限，
/// 因此在 CI / 无头环境里也能验证 SwiftUI 层级真实画出了东西。
enum MacSnapshot {
    static func captureIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-snapshotTo"), args.indices.contains(index + 1) else { return }
        let path = args[index + 1]
        let wantSettings = args.contains("-snapshotSettings")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            let candidateWindows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
            let wantPlayer = args.contains("-snapshotPlayer")
            let picked: NSWindow?
            if wantSettings {
                picked = candidateWindows.first { $0.title.contains("设置") }
                    ?? candidateWindows.last
            } else if wantPlayer {
                picked = candidateWindows.first { $0.title.contains("播放") }
                    ?? candidateWindows.last
            } else {
                picked = candidateWindows.first { $0.title == "RR 影视" } ?? candidateWindows.first
            }
            guard let window = picked,
                  let view = window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                print("[snapshot] no window")
                return
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                print("[snapshot] encode failed")
                return
            }
            try? data.write(to: URL(fileURLWithPath: path))
            print("[snapshot] wrote \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
}
#endif

/// 菜单栏命令：作用域跟随 key window。
/// Space 只在播放器窗口生效（主窗口照常可以打字），与方案 §5.3 的安全边界一致。
struct MacCommands: Commands {
    @ObservedObject var playback: PlaybackHost
    @ObservedObject var router: AppRouter

    var body: some Commands {
        // 替换系统「新建窗口」占位的播放菜单
        CommandMenu("播放") {
            Button("播放 / 暂停") { playback.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!playback.isFullPlayerPresented)
            Button("快退 10 秒") { playback.skip(-10) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!playback.isFullPlayerPresented)
            Button("快进 10 秒") { playback.skip(10) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!playback.isFullPlayerPresented)
            Divider()
            Button("下一集") { playback.nextEpisode() }
                .keyboardShortcut(.rightArrow, modifiers: [.option])
                .disabled(!playback.isFullPlayerPresented)
            Button("上一集") { playback.previousEpisode() }
                .keyboardShortcut(.leftArrow, modifiers: [.option])
                .disabled(!playback.isFullPlayerPresented)
            Divider()
            Button("退出播放器") { playback.stop() }
                .disabled(!playback.isFullPlayerPresented)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(MacSidebarItem.allCases) { item in
                Button(item.title) {
                    router.macSelection = item.rawValue
                }
                .keyboardShortcut(item.shortcutKey, modifiers: .command)
            }
        }
    }
}

#endif
