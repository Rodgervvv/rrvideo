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
                .preferredColorScheme(store.settings.theme.colorScheme)
                .tint(AppTheme.accent)
        }
    }
}
