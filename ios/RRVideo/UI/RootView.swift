import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost

    /// 重复点当前标签时，先回到根页；已在根页则滚回顶部。这是 iOS 标签栏的常见预期。
    private var selectedTab: Binding<AppRouter.Tab> {
        Binding(get: { router.tab }, set: { next in
            if next == router.tab {
                if router.path.isEmpty {
                    router.requestRootScrollToTop()
                } else {
                    router.popToRoot()
                }
            } else {
                router.tab = next
            }
        })
    }

    var body: some View {
        TabView(selection: selectedTab) {
            NavigationStack(path: router.binding(for: .discover)) {
                HomeView()
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
            .tabItem { Label("发现", systemImage: "film") }
            .tag(AppRouter.Tab.discover)

            NavigationStack(path: router.binding(for: .library)) {
                LibraryHomeView()
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
            .tabItem { Label("片库", systemImage: "rectangle.stack") }
            .tag(AppRouter.Tab.library)

            NavigationStack(path: router.binding(for: .search)) {
                SearchView()
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            .tag(AppRouter.Tab.search)
        }
        .tint(AppTheme.accent)
        .overlay(DialogOverlay())
        .overlay {
            if playback.isPlayerTransitioning {
                Color.black
                    .ignoresSafeArea()
            }
        }
        .onChange(of: playback.presentationError) { _, error in
            guard let error else { return }
            dialogs.showAlert(title: "无法进入播放器", message: error)
            playback.consumePresentationError()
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
}

extension Notification.Name {
    static let rrOpenPlayer = Notification.Name("rr.openPlayer")
}
