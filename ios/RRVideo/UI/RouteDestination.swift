import SwiftUI

/// 三个 Tab 共享目的地构造，路径和返回位置仍分别由各自的导航栈维护。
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
                    .id("detail-movie-\(movie.id)")
            case .catalogDetail(let work):
                DetailView(work: work)
                    .id("detail-catalog-\(work.id)")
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
            case .playlist(let playlist, let preview):
                PlaylistDetailView(playlist: playlist, preview: preview)
            case .posterGrid(let route):
                PosterGridView(route: route)
            case .recommend:
                RecommendView()
            case .watchlist:
                WatchlistView()
            case .playlistBookmarks:
                PlaylistBookmarksView()
            case .continueWatching:
                ContinueWatchingListView()
            case .configs, .sourceManage:
                ConfigListView()
            case .sources(let configID):
                SourceManageView(configID: configID)
            case .playbackSettings:
                PlaybackSettingsView()
            case .homeStyleSettings:
                HomeStyleSettingsView()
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
