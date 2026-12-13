#if os(iOS)
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost

    @State private var showSplash = true

    /// 只有一级页显示 Tab 栏；推入二级页时收起，返回时弹回。
    private var showTabBar: Bool {
        router.path(for: router.tab).isEmpty
    }

    var body: some View {
        ZStack {
            TabView(selection: $router.tab) {
                NavigationStack(path: router.binding(for: .home)) {
                    HomeView()
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                .tabItem { Label("影视", systemImage: "film.fill") }
                .tag(AppRouter.Tab.home)

                NavigationStack(path: router.binding(for: .mine)) {
                    MineView()
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(AppRouter.Tab.mine)

                NavigationStack(path: router.binding(for: .settings)) {
                    SettingsView()
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(AppRouter.Tab.settings)
            }
            .tint(AppTheme.accent)
            .background(
                TabBarAnimator(isVisible: showTabBar).frame(width: 0, height: 0)
            )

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
        #if DEBUG
        .task {
            // 真机搜索诊断：launch 时传 `-searchDiagnostics 关键词`，逐源打印结果/错误。
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-clearCaches") {
                PosterStore.shared.clear()
                URLCache.shared.removeAllCachedResponses()
                print("[searchdiag] caches cleared")
            }
            guard let index = args.firstIndex(of: "-searchDiagnostics"),
                  args.indices.contains(index + 1) else { return }
            await runSearchDiagnostics(keyword: args[index + 1])
        }
        #endif
        // 首页右上角「搜索」：弹出独立搜索页（原搜索 Tab 撤掉后的入口）。
        // ★2026-11-29 二改：搜索页整体交给 **NavigationStack + 原生 .searchable** ——
        //   系统搜索栏、取消键、键盘、滚动物理全部系统管理；`.searchable` 必须依附
        //   导航栏，所以 sheet 内容包一层 NavigationStack（无标题，只有搜索栏）。
        .sheet(isPresented: $router.showSearch, onDismiss: {
            // 搜索页选中结果：等 sheet 收起后再进入详情，避免两套转场叠加。
            if let movie = router.pendingDetailAfterSearch {
                router.pendingDetailAfterSearch = nil
                router.push(.detail(movie))
            }
        }) {
            NavigationStack {
                SearchView()
            }
            .presentationDragIndicator(.visible)
            .presentationBackground {
                ZStack {
                    Rectangle().fill(.thickMaterial)
                    Rectangle().fill(Color.black.opacity(0.60))
                }
            }
        }
        .fullScreenCover(isPresented: $playback.isFullPlayerPresented) {
            PlayerScreen()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rrOpenPlayer)) { _ in
            playback.presentFull()
        }
    }

    #if DEBUG
    private func runSearchDiagnostics(keyword: String) async {
        let sites = store.searchableSites
        print("[searchdiag] sites=\(sites.count) kw=\(keyword)")
        await withTaskGroup(of: (String, String, Result<VideoPage, Error>).self) { group in
            for site in sites {
                group.addTask {
                    do {
                        let page = try await SourceService().search(site: site, keyword: keyword, page: 1)
                        return (site.key, site.name, .success(page))
                    } catch {
                        return (site.key, site.name, .failure(error))
                    }
                }
            }
            for await (key, name, result) in group {
                switch result {
                case .success(let page):
                    print("[searchdiag] OK \(key) \(name) count=\(page.list.count)")
                case .failure(let error):
                    print("[searchdiag] ERR \(key) \(name) \(error.localizedDescription)")
                }
            }
        }
        print("[searchdiag] done")
    }
    #endif

    @ViewBuilder
    private func credentialDestination(_ service: CredentialService) -> some View {
        switch service {
        case .tmdb:
            CredentialEditorView(service: .tmdb,
                                 currentValue: TMDBProvider.Credentials.credential.value) { value in
                TMDBProvider.Credentials.save(value)
            }
        case .trakt:
            CredentialEditorView(service: .trakt,
                                 currentValue: store.settings.traktClientId) { value in
                store.settings.traktClientId = value
                store.saveSettings()
            }
        }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {        Group {
        switch route {
        case .category(let info):
            CategoryView(route: info)
        case .detail(let movie):
            DetailView(movie: movie)
        case .catalogDetail(let work):
            DetailView(work: work)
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
        case .preferences:
            PreferenceView()
        case .tasteProfile:
            TasteProfileView()
        case .dataSources:
            DataSourceSettingsView()
        case .credentialEditor(let service):
            credentialDestination(service)
        case .playlist(let playlist):
            PlaylistDetailView(playlist: playlist)
        case .posterGrid(let route):
            PosterGridView(route: route)
        case .recommend:
            RecommendView()
        case .watchlist:
            WatchlistView()
        case .configs, .sourceManage:
            ConfigListView()
        case .sources(let configID):
            SourceManageView(configID: configID)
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
        // Tab 栏显隐由 TabBarAnimator 统一动画处理；不再交给 SwiftUI toolbar 闪现。
        // 返回手势与顶栏都交给系统导航栏（原生固定栏 + 导航项转场）。
    }
}

#endif
