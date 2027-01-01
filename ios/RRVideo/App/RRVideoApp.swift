import SwiftUI
import UIKit

@main
struct RRVideoApp: App {
    @UIApplicationDelegateAdaptor(RRVideoAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()
    @StateObject private var router = AppRouter()
    @StateObject private var dialogs = DialogCenter()
    @StateObject private var playback = PlaybackHost()

    init() {
        // 所有系统导航栏统一透明：不再出现一条纯黑 title bar 底色。
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
        UINavigationBar.appearance().tintColor = .white

        if #available(iOS 16.0, *) {
        } else {
            UITableView.appearance().backgroundColor = .clear
            UICollectionView.appearance().backgroundColor = .clear
            UITextView.appearance().backgroundColor = .clear
        }
    }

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
                // ★播放进度/历史/续播都依赖 PlaybackHost 持有 AppStore；
                //   之前漏了这一步，store 一直是 nil，saveProgress 全被丢弃。
                .onAppear { playback.attach(store: store) }
        }
    }
}
