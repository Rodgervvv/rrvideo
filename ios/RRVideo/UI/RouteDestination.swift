import SwiftUI

/// 路由目的地的统一构造：iOS 的导航栈与 macOS 的侧栏导航共用同一份。
///
/// 原来这段 switch 内联在 `RootView.destination(_:)`；抽出来后，
/// macOS 壳层只要 `NavigationStack(path:) + navigationDestination(for: Route.self)` 即可，
/// 不必为每个二级页再写一遍映射。
struct RouteDestination: View {
    let route: Route
    @EnvironmentObject private var store: AppStore

    var body: some View {
        Group {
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
    }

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
}
