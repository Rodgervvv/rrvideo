import SwiftUI
import Combine

enum Route: Hashable {
    case category(CategoryRoute)
    /// 进入详情（同系列其它季由详情页自己的自动找季补全）
    case detail(Movie)
    /// 目录条目进入详情：先用目录元信息上屏，详情页内找可播放源。
    case catalogDetail(CatalogWork)
    case search
    case mine
    case favorites
    case history
    case settings
    /// 偏好与推荐：按源分类挑选想看的内容类型（经典首页）
    case preferences
    /// 海报墙口味：按媒体站分类选择（海报墙）
    case tasteProfile
    /// 数据源与凭据：TMDB / Trakt / IMDb / AniList 的集中配置页
    case dataSources
    /// 凭据录入：从「数据源与凭据」页进入
    case credentialEditor(CredentialService)
    /// 海报墙片单详情
    case playlist(CatalogPlaylist, preview: PlaylistPreview? = nil)
    /// 海报墙类型/年代网格
    case posterGrid(PosterGridRoute)
    /// 「为你推荐」详情页（与首页共用推荐池，可刷新）
    case recommend
    /// 海报墙想看清单
    case watchlist
    /// 片库中的全部片单书签
    case playlistBookmarks
    /// 片库的续播管理（含已隐藏项目）
    case continueWatching
    case configs
    /// 某个配置下的片源清单（可改名 / 改接口 / 删除 / 恢复内置源）
    case sources(UUID)
    case playbackSettings
    case homeStyleSettings
    case dataSettings
    case diagnostics
    case about
    case sourceManage
}

/// 从首页点「全部」时，把已展示的顺序和同一页的数据一起传给详情。
struct PlaylistPreview: Hashable {
    let works: [CatalogWork]
    let nextOffset: Int?
    let nextCursor: String?
    let pageSize: Int
}

/// 海报墙网格入口：类型 / 年代 / 地区 / 为你推荐共用。
struct PosterGridRoute: Hashable {
    /// 为空 = 「为你推荐」跨内容形态，不限定电影/剧集。
    var kind: CatalogKind?
    var title: String
    var genres: [String] = []
    var regions: [String] = []
    var yearFrom: Int?
    var yearTo: Int?

}

/// 凭据录入页的服务类型。路由只存枚举，取值在页面里读。
enum CredentialService: Hashable {
    case tmdb
    case trakt
}

struct CategoryRoute: Hashable {
    var siteKey: String
    var typeId: String
    var title: String
}

/// 路由按 Tab 分成三条独立的导航栈。
/// 「发现 / 片库 / 搜索」各自保留下钻位置；设置作为片库的二级页。
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable {
        case discover
        case library
        case search
    }

    @Published var tab: Tab = .discover
    @Published var discoverPath: [Route] = []
    @Published var libraryPath: [Route] = []
    @Published var searchPath: [Route] = []
    /// 从其他页面跳进搜索 Tab 时带入的关键词；SearchView 消费后清空。
    @Published var pendingSearchQuery: String?
    /// 重复点击当前标签时递增，根页面据此滚回顶部。
    @Published var rootScrollRequest = 0

    /// 当前选中 Tab 的栈，`push` / `pop` 都作用在它上面。
    var path: [Route] {
        get { path(for: tab) }
        set { setPath(newValue, for: tab) }
    }

    func path(for tab: Tab) -> [Route] {
        switch tab {
        case .discover: return discoverPath
        case .library: return libraryPath
        case .search: return searchPath
        }
    }

    func setPath(_ value: [Route], for tab: Tab) {
        switch tab {
        case .discover: discoverPath = value
        case .library: libraryPath = value
        case .search: searchPath = value
        }
    }

    func binding(for tab: Tab) -> Binding<[Route]> {
        Binding(get: { self.path(for: tab) },
                set: { self.setPath($0, for: tab) })
    }

    func push(_ route: Route) {
        path.append(route)
    }

    func pop() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    func popToRoot() {
        path.removeAll()
    }

    func replaceTop(_ route: Route) {
        if path.isEmpty { path = [route] } else { path[path.count - 1] = route }
    }

    func openSearch(query: String? = nil) {
        pendingSearchQuery = query
        searchPath = []
        tab = .search
    }

    func requestRootScrollToTop() {
        rootScrollRequest &+= 1
    }
}
