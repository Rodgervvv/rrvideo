import SwiftUI

#if os(macOS)

// MARK: - 主窗口壳层：侧栏只放媒体库
//
// 用户定稿（2026-12-13）：左侧边栏只保留媒体库五项 + 底部「设置…」；
// 片源与应用两类全部收进独立设置窗口。见 docs/mac/MAC_PORT_MAN.md §4.2。

/// 侧栏条目：媒体库五项 + 底部设置入口。
enum MacSidebarItem: String, CaseIterable, Identifiable {
    case discover
    case search
    case watchlist
    case favorites
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: return "发现"
        case .search: return "搜索"
        case .watchlist: return "想看"
        case .favorites: return "收藏"
        case .history: return "历史"
        }
    }

    var symbol: String {
        switch self {
        case .discover: return "sparkles.tv"
        case .search: return "magnifyingglass"
        case .watchlist: return "bookmark"
        case .favorites: return "heart"
        case .history: return "clock"
        }
    }

    /// ⌘1–⌘5 的序号。
    var shortcutIndex: Int {
        switch self {
        case .discover: return 1
        case .search: return 2
        case .watchlist: return 3
        case .favorites: return 4
        case .history: return 5
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .discover: return "1"
        case .search: return "2"
        case .watchlist: return "3"
        case .favorites: return "4"
        case .history: return "5"
        }
    }

    /// 点侧栏时的落地：搜索是聚焦搜索框而不是压一个页面。
    var firstRoute: Route {
        switch self {
        case .discover: return .search  // 占位，由 MacRootView 特判
        case .search: return .search
        case .watchlist: return .watchlist
        case .favorites: return .favorites
        case .history: return .history
        }
    }
}

@MainActor
final class MacShellModel: ObservableObject {
    @Published var selection: MacSidebarItem = .discover
    /// 每个条目一条独立导航栈。
    @Published var paths: [MacSidebarItem: [Route]] = [:]
    @Published var searchFocusToken = 0

    func path(for item: MacSidebarItem) -> Binding<[Route]> {
        Binding(
            get: { self.paths[item] ?? [] },
            set: { self.paths[item] = $0 }
        )
    }
}

struct MacRootView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    @StateObject private var shell = MacShellModel()
    @State private var showSplash = true
    @State private var sidebarWidth: CGFloat = 200
    @State private var dragStartWidth: CGFloat = 200
    /// 检查器：三栏形态（≥1280pt）回填的影片。
    @State private var inspectorMovie: Movie?
    @State private var windowWidth: CGFloat = 1280
    @State private var inspectorWidth: CGFloat = 360
    @State private var dragStartInspectorWidth: CGFloat = 360

    var body: some View {
        // ★不用 `NavigationSplitView`：它的侧栏列是系统 NSVisualEffectView（.sidebar 材质），
        //   会跟随系统浅色外观，`.scrollContentBackground(.hidden)` 与 `.background` 都压不住，
        //   深色模式下变成「白底 + 白字」（实机截图确认）。这里自绘两栏 + 可拖拽隔条，
        //   背景完全由 AppTheme 控制。三栏检查器按窗口宽度在 content 内再分（见 ContentColumn）。
        HStack(spacing: 0) {
            sidebar
                .frame(width: sidebarWidth)
            Rectangle()
                .fill(AppTheme.divider)
                .frame(width: 1)
                .overlay {
                    Rectangle().fill(Color.clear).frame(width: 9)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                        }
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    sidebarWidth = min(280, max(160, dragStartWidth + value.translation.width))
                                }
                                .onEnded { _ in dragStartWidth = sidebarWidth }
                        )
                }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let movie = inspectorMovie, windowWidth >= 1280 {
                Rectangle()
                    .fill(AppTheme.divider)
                    .frame(width: 1)
                    .overlay {
                        Rectangle().fill(Color.clear).frame(width: 9)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(
                                DragGesture()
                                    .onChanged { value in
                                        inspectorWidth = min(520, max(320, dragStartInspectorWidth - value.translation.width))
                                    }
                                    .onEnded { _ in dragStartInspectorWidth = inspectorWidth }
                            )
                    }
                MacInspector(movie: movie)
                    .frame(width: inspectorWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            windowWidth = width
            if width < 1280 { inspectorMovie = nil }
        }
        .background(AppTheme.background)
        .overlay(DialogOverlay())
        .overlay {
            if showSplash {
                SplashView()
                    .transition(.opacity)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            withAnimation(.easeInOut(duration: 0.35)) { showSplash = false }
            #if DEBUG
            // 开发期自检入口：`open -a RR影视 --args -openSettings`
            if ProcessInfo.processInfo.arguments.contains("-openSettings") {
                try? await Task.sleep(nanoseconds: 300_000_000)
                showSettingsWindow()
            }
            #endif
        }
        .onChange(of: router.macSelection) { _, newValue in
            if let newValue, let item = MacSidebarItem(rawValue: newValue) {
                select(item)
            }
        }
        .onAppear {
            // 壳层接管路由：按侧栏条目分栈；三栏可用时点海报回填检查器。
            router.macNavigationHandler = { action in
                handleNavigation(action)
            }
        }
        .onDisappear {
            router.macNavigationHandler = nil
        }
        // 播放器窗口：`isFullPlayerPresented` 是唯一开关。
        // 打开 → openWindow；停止（host.stop() 会把它置 false）→ dismissWindow。
        .onChange(of: playback.isFullPlayerPresented) { _, presented in
            PlaybackSessionFlag.hasActiveSession = presented
            if presented {
                openWindow(id: MacWindowID.player)
            } else {
                dismissWindow(id: MacWindowID.player)
            }
        }
        .onAppear {
            PlaybackSessionFlag.hasActiveSession = playback.isFullPlayerPresented
        }
    }

    // MARK: 侧栏

    private var sidebar: some View {
        // 自绘是刻意的：`NavigationSplitView` 的侧栏列是系统 NSVisualEffectView（.sidebar 材质），
        // 深色模式下会跟随窗口外观变成不可控的白底。这里改用**苹果 Finder/音乐侧栏的度量**：
        // 行高 28pt、图标 16pt、行圆角 6pt、左右内边距 8pt、组标题系统 caption，
        // 选中态用系统强调色（浅灰蓝），而不是品牌橙 —— 更接近苹果官方 App 的观感。
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    Text("媒体库")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.top, 12)
                        .padding(.bottom, 5)
                    ForEach(MacSidebarItem.allCases) { item in
                        sidebarRow(item)
                    }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)

            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Button {
                    showSettingsWindow()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14))
                            .frame(width: 18)
                        Text("设置…")
                            .font(.system(size: 13))
                        Spacer()
                        Text("⌘,")
                            .font(.caption)
                            .foregroundStyle(AppTheme.tertiary)
                    }
                    .foregroundStyle(AppTheme.text)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 1) {
                    Text(store.activeConfig?.name ?? "尚未选择片源")
                    Text("\(store.playableSites.count) 个可用源")
                }
                .font(.caption2)
                .foregroundStyle(AppTheme.tertiary)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .padding(.horizontal, 6)
        }
        // 侧栏比内容区亮一档（Finder 的观感：sidebar 是系统材质，不是和内容同色）
        .background(AppTheme.surface)
    }

    private func sidebarRow(_ item: MacSidebarItem) -> some View {
        let selected = shell.selection == item
        return Button {
            select(item)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: item.symbol)
                    .font(.system(size: 14))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(item.title)
                    .font(.system(size: 13))
                    .foregroundStyle(selected ? AppTheme.text : AppTheme.text.opacity(0.8))
                Spacer()
                Text("⌘\(item.shortcutIndex)")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    // 苹果侧栏选中态：系统强调色的低饱和底，而不是品牌色。
                    .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 详情区

    @ViewBuilder
    private var detail: some View {
        switch shell.selection {
        case .discover:
            NavigationStack(path: shell.path(for: .discover)) {
                HomeView()
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
        case .search:
            NavigationStack(path: shell.path(for: .search)) {
                SearchView(focusRequest: shell.searchFocusToken)
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
        case .watchlist:
            NavigationStack(path: shell.path(for: .watchlist)) {
                WatchlistView()
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
        case .favorites:
            NavigationStack(path: shell.path(for: .favorites)) {
                MyListView(mode: .favorites)
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
        case .history:
            NavigationStack(path: shell.path(for: .history)) {
                MyListView(mode: .history)
                    .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            }
        }
    }

    /// 路由分发：push(.detail) 在三栏形态下改为回填检查器，其余进当前条目的栈。
    private func handleNavigation(_ action: MacNavigationAction) -> Bool {
        switch action {
        case .push(let route):
            // 详情类入口（`router.push(.detail)`）是三栏检查器的唯一天然落点。
            if case .detail(let movie) = route, windowWidth >= 1280 {
                withAnimation(.easeOut(duration: 0.18)) { inspectorMovie = movie }
                return true
            }
            // 有些页面（搜索/片单）本身不在侧栏里：就近推到「发现」栈，保持可返回。
            shell.path(for: shell.selection).wrappedValue.append(route)
            return true
        case .pop:
            let binding = shell.path(for: shell.selection)
            if !binding.wrappedValue.isEmpty {
                binding.wrappedValue.removeLast()
            }
            return true
        case .popToRoot:
            shell.path(for: shell.selection).wrappedValue.removeAll()
            return true
        case .replaceTop(let route):
            let binding = shell.path(for: shell.selection)
            if binding.wrappedValue.isEmpty {
                binding.wrappedValue = [route]
            } else {
                binding.wrappedValue[binding.wrappedValue.count - 1] = route
            }
            return true
        }
    }

    private func select(_ item: MacSidebarItem) {
        shell.selection = item
        // 搜索是「聚焦」语义：每次选中都把光标送回输入框（即使已经停在这一页）。
        if item == .search { shell.searchFocusToken += 1 }
    }

    private func showSettingsWindow() {
        openSettings()
    }
}

// MARK: - 设置窗口（独立 `Settings` 场景）

struct MacSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("内容与推荐") {
                    Toggle("新版首页（海报墙）", isOn: $store.settings.posterWallEnabled)
                    NavigationLink(value: Route.dataSources) {
                        LabeledContent("数据源与凭据", value: dataSourceSummary)
                    }
                    NavigationLink(value: Route.tasteProfile) {
                        Label("口味设置", systemImage: "sparkles")
                    }
                }
                Section("播放偏好") {
                    NavigationLink(value: Route.playbackSettings) {
                        LabeledContent("播放偏好", value: "倍速 \(formatRate(store.settings.preferredRate))")
                    }
                    Toggle("进入详情自动播放", isOn: $store.settings.autoPlayOnDetail)
                    Toggle("高清海报", isOn: $store.settings.hdPoster)
                }
                Section("片源") {
                    NavigationLink(value: Route.configs) {
                        LabeledContent("片源与配置",
                                       value: "\(store.configs.count) 个配置 · \(store.playableSites.count) 个源")
                    }
                    LabeledContent("并发检索数", value: "\(store.settings.searchConcurrency)")
                }
                Section("数据与其它") {
                    NavigationLink(value: Route.dataSettings) { Label("数据管理", systemImage: "externaldrive") }
                    NavigationLink(value: Route.diagnostics) { Label("诊断", systemImage: "waveform.path.ecg") }
                    NavigationLink(value: Route.about) { Label("关于 RR 影视", systemImage: "info.circle") }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            .onChange(of: store.settings) { _, _ in store.saveSettings() }
        }
        .frame(minWidth: 720, minHeight: 520)
        #if DEBUG
        .task {
            // 开发期自检：`--args -settingsSubpage configs` 直接推入设置子页。
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "-settingsSubpage"), args.indices.contains(index + 1) {
                switch args[index + 1] {
                case "configs": path = [.configs]
                case "dataSources": path = [.dataSources]
                case "diagnostics": path = [.diagnostics]
                default: break
                }
            }
        }
        #endif
    }

    private var dataSourceSummary: String {
        var parts: [String] = []
        parts.append(TMDBProvider.Credentials.isConfigured ? "TMDB 已配置" : "TMDB 未配置")
        parts.append(store.settings.traktClientId.isEmpty ? "Trakt 未配置" : "Trakt 已配置")
        return parts.joined(separator: " · ")
    }

    private func formatRate(_ rate: Float) -> String {
        rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%.2f×", rate)
    }
}

#endif
