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
    case playlist(CatalogPlaylist)
    /// 海报墙类型/年代网格
    case posterGrid(PosterGridRoute)
    /// 「为你推荐」详情页（与首页共用推荐池，可刷新）
    case recommend
    /// 海报墙想看清单
    case watchlist
    case configs
    /// 某个配置下的片源清单（可改名 / 改接口 / 删除 / 恢复内置源）
    case sources(UUID)
    case playbackSettings
    case dataSettings
    case diagnostics
    case about
    case sourceManage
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
/// 原生 TabView 的惯例是「切 Tab 不丢各自的下钻位置」，共用一个 path 会让三个 Tab 互相串页。
///
/// ★2026-11-29 用户定稿：Tab 改为 **影视 / 我的 / 设置** 三个。
///   原来的「搜索」Tab 撤掉，搜索改为**首页右上角的按钮**（弹出搜索页）；
///   空出来的位置给「设置」，并把所有可配置项集中进去。
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable {
        case home
        case mine
        case settings
    }

    @Published var tab: Tab = .home
    @Published var homePath: [Route] = []
    @Published var minePath: [Route] = []
    @Published var settingsPath: [Route] = []

    /// 首页右上角「搜索」按钮弹出的搜索页。
    @Published var showSearch = false
    /// 搜索页选中结果后暂存详情：等 sheet 完全收起再 push，
    /// 避免「sheet 下滑 + 导航 push」两套转场叠在同一帧。
    @Published var pendingDetailAfterSearch: Movie?

    /// macOS 侧栏当前选中项。iOS 不使用；由菜单命令写入后窗口壳层消费。
    /// macOS 侧栏当前选中项（iOS 不使用）。
    @Published var macSelection: String?

    #if os(macOS)
    /// macOS 壳层接管导航：返回 true 表示壳层已处理（不再走共享的 `path`）。
    /// 壳层据此实现「按侧栏条目分栈」与「≥1280pt 时点海报回填检查器」。
    var macNavigationHandler: ((MacNavigationAction) -> Bool)?
    #endif

    /// 当前选中 Tab 的栈，`push` / `pop` 都作用在它上面。
    var path: [Route] {
        get { path(for: tab) }
        set { setPath(newValue, for: tab) }
    }

    func path(for tab: Tab) -> [Route] {
        switch tab {
        case .home: return homePath
        case .mine: return minePath
        case .settings: return settingsPath
        }
    }

    func setPath(_ value: [Route], for tab: Tab) {
        switch tab {
        case .home: homePath = value
        case .mine: minePath = value
        case .settings: settingsPath = value
        }
    }

    func binding(for tab: Tab) -> Binding<[Route]> {
        Binding(get: { self.path(for: tab) },
                set: { self.setPath($0, for: tab) })
    }

    func push(_ route: Route) {
        #if os(macOS)
        // macOS：导航由壳层接管（侧栏分栈 + 三栏检查器回填）。
        if let macNavigationHandler, macNavigationHandler(.push(route)) { return }
        #endif
        path.append(route)
    }

    func pop() {
        #if os(macOS)
        if let macNavigationHandler, macNavigationHandler(.pop) { return }
        #endif
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    func popToRoot() {
        #if os(macOS)
        if let macNavigationHandler, macNavigationHandler(.popToRoot) { return }
        #endif
        path.removeAll()
    }

    func replaceTop(_ route: Route) {
        #if os(macOS)
        if let macNavigationHandler, macNavigationHandler(.replaceTop(route)) { return }
        #endif
        if path.isEmpty { path = [route] } else { path[path.count - 1] = route }
    }
}

#if os(macOS)
extension AppRouter {
    /// DEBUG 自检：直接驱动一次「点海报回填检查器」，用于渲染截图。
    /// `-snapshotInspector` 后面可跟 `-inspectorTitle <片名>`；不跟就用当前首页第一张。
    func debugPresentInspector(action args: [String]) {
        var movie = Movie()
        movie.vodId = "inspector"
        movie.name = "检查器自检"
        movie.year = "2026"
        movie.area = "大陆"
        movie.typeName = "剧情"
        movie.siteKey = ""
        if let index = args.firstIndex(of: "-inspectorTitle"), args.indices.contains(index + 1) {
            movie.name = args[index + 1]
        }
        push(.detail(movie))
    }
}

/// macOS 壳层接管的导航动作。
enum MacNavigationAction {
    case push(Route)
    case pop
    case popToRoot
    case replaceTop(Route)
}
#endif
