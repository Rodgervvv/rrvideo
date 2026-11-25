import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost

    @State private var showSplash = true

    var body: some View {
        ZStack {
            TabView(selection: $router.tab) {
                NavigationStack(path: router.binding(for: .home)) {
                    HomeView()
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("影视", systemImage: "film.fill") }
                .tag(AppRouter.Tab.home)

                NavigationStack(path: router.binding(for: .mine)) {
                    MineView()
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(AppRouter.Tab.mine)

                NavigationStack(path: router.binding(for: .search)) {
                    SearchView(isRoot: true)
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(AppRouter.Tab.search)
            }
            .tint(AppTheme.accent)

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .overlay(DialogOverlay())
        .task {
            try? await Task.sleep(nanoseconds: 1_350_000_000)
            withAnimation(.easeInOut(duration: 0.45)) { showSplash = false }
        }
        .fullScreenCover(isPresented: $playback.isFullPlayerPresented) {
            PlayerScreen()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rrOpenPlayer)) { _ in
            playback.presentFull()
        }
    }

    /// 迷你播放条贴在 Tab 栏上方，跟系统 Tab 栏一起占安全区 —— 不再浮在内容上。
    @ViewBuilder
    private var miniPlayer: some View {
        if playback.request != nil && !playback.isFullPlayerPresented {
            MiniPlayerBar()
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.2), value: playback.request?.id)
        }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .category(let info):
            CategoryView(route: info)
        case .detail(let movie):
            DetailView(movie: movie)
        case .seriesDetail(let route):
            DetailView(movie: route.movie, seasons: route.seasons)
        case .search:
            SearchView()
        case .mine:
            MineView()
        case .favorites:
            MyListView(mode: .favorites)
        case .history:
            MyListView(mode: .history)
        case .settings:
            SettingsView()
        case .configs, .sourceManage:
            ConfigListView()
        case .sources(let configID):
            SourceManageView(configID: configID)
        case .appearance:
            AppearanceView()
        case .playbackSettings:
            PlaybackSettingsView()
        case .dataSettings:
            DataSettingsView()
        case .diagnostics:
            DiagnosticsView()
        case .about:
            AboutView()
        }
    }
}

extension Notification.Name {
    static let rrOpenPlayer = Notification.Name("rr.openPlayer")
}
