import SwiftUI

@main
struct RRVideoApp: App {
    @UIApplicationDelegateAdaptor(RRVideoAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()
    @StateObject private var router = AppRouter()
    @StateObject private var dialogs = DialogCenter()
    @StateObject private var playback = PlaybackHost()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(router)
                .environmentObject(dialogs)
                .environmentObject(playback)
                // 「高清海报」开关落到所有 PosterImage（默认 true 保持原行为）。
                .environment(\.hdPosterEnabled, store.settings.hdPoster)
                // ★统一夜间模式（2026-11-26 用户定稿）：不再有日间/跟随系统三态。
                .preferredColorScheme(.dark)
                .tint(AppTheme.accent)
        }
    }
}
