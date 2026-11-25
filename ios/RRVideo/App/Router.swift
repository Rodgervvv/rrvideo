import SwiftUI
import Combine

enum Route: Hashable {
    case category(CategoryRoute)
    /// 普通进入详情（不带系列上下文）
    case detail(Movie)
    /// 从系列卡进入：带上各季条目，详情页可直接切季（快路径，无需再跨源搜索）
    case seriesDetail(SeriesRoute)
    case search
    case mine
    case favorites
    case history
    case settings
    case configs
    /// 某个配置下的片源清单（可改名 / 改接口 / 删除 / 恢复内置源）
    case sources(UUID)
    case appearance
    case playbackSettings
    case dataSettings
    case diagnostics
    case about
    case sourceManage
}

/// 详情页入口参数：一个代表条目 + 同系列的其它季。
struct SeriesRoute: Hashable {
    var movie: Movie
    var seasons: [SeasonRef]
    /// 打开时默认选中哪一季（0 = 不代表具体季，按代表条自身季号决定）
    var season: Int = 0
}

struct CategoryRoute: Hashable {
    var siteKey: String
    var typeId: String
    var title: String
}

/// 路由按 Tab 分成三条独立的导航栈。
/// 原生 TabView 的惯例是「切 Tab 不丢各自的下钻位置」，共用一个 path 会让三个 Tab 互相串页。
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable {
        case home
        case mine
        case search
    }

    @Published var tab: Tab = .home
    @Published var homePath: [Route] = []
    @Published var minePath: [Route] = []
    @Published var searchPath: [Route] = []

    /// 当前选中 Tab 的栈，`push` / `pop` 都作用在它上面。
    var path: [Route] {
        get { path(for: tab) }
        set { setPath(newValue, for: tab) }
    }

    func path(for tab: Tab) -> [Route] {
        switch tab {
        case .home: return homePath
        case .mine: return minePath
        case .search: return searchPath
        }
    }

    func setPath(_ value: [Route], for tab: Tab) {
        switch tab {
        case .home: homePath = value
        case .mine: minePath = value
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
}
