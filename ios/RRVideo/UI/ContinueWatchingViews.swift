import SwiftUI

/// 续播只有一个起播入口：显式携带上次位置，不依赖「自动续播」开关。
@MainActor
final class ContinuePlaybackCoordinator: ObservableObject {
    @Published private(set) var resolvingID: String?

    func resume(_ item: ContinueWatchingItem, store: AppStore, router: AppRouter,
                dialogs: DialogCenter, playback: PlaybackHost) {
        start(movie: item.movie,
              episodeIndex: item.episodeIndex,
              positionMs: item.positionMs,
              identifier: item.id,
              store: store, router: router, dialogs: dialogs, playback: playback)
    }

    func resume(_ item: HistoryItem, store: AppStore, router: AppRouter,
                dialogs: DialogCenter, playback: PlaybackHost) {
        start(movie: item.movie,
              episodeIndex: item.episodeIndex,
              positionMs: item.positionMs,
              identifier: "history|\(item.id)",
              store: store, router: router, dialogs: dialogs, playback: playback)
    }

    private func start(movie original: Movie, episodeIndex: Int, positionMs: Double,
                       identifier: String, store: AppStore, router: AppRouter,
                       dialogs: DialogCenter, playback: PlaybackHost) {
        guard resolvingID == nil else { return }
        guard let site = store.resolveSite(for: original) else {
            dialogs.showToast("找不到该片源，可能已被删除", level: .warning)
            router.push(.detail(original))
            return
        }
        resolvingID = identifier

        Task { @MainActor in
            defer { resolvingID = nil }
            var movie = original
            do {
                if let fresh = try await store.sourceService.detail(site: site, id: original.vodId) {
                    movie = fresh
                    movie.siteKey = original.siteKey
                    movie.originConfigID = original.originConfigID
                    if movie.pic.isEmpty { movie.pic = original.pic }
                }
            } catch {
                dialogs.showToast("暂时无法获取播放线路，已打开详情", level: .warning)
                router.push(.detail(original))
                return
            }

            let groups = PlayListParser.parseGroups(from: movie.playFrom, playURL: movie.playUrl)
            guard let group = groups.first(where: { !$0.episodes.isEmpty }) else {
                dialogs.showToast("该片源暂无可用线路，已打开详情", level: .warning)
                router.push(.detail(original))
                return
            }
            let index = min(max(0, episodeIndex), group.episodes.count - 1)
            let request = PlaybackRequest(movie: movie, site: site, groups: groups,
                                          groupIndex: 0, episodeIndex: index)
            store.recordOpen(movie: movie, episodeIndex: index,
                             episodeName: group.episodes[index].name)
            playback.start(request: request,
                           resumeAt: positionMs > 0 ? positionMs / 1000 : nil)
        }
    }
}

/// 首页与片库共用的横向续播区。
///
/// 点封面直接续播，点片名进入详情；长按可以只从首页隐藏，不删除历史与断点。
struct ContinueWatchingRail: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost

    var title = "继续观看"
    var showsAll = true
    @StateObject private var coordinator = ContinuePlaybackCoordinator()

    private var items: [ContinueWatchingItem] {
        Array(store.continueWatchingItems.prefix(8))
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: title,
                             trailing: showsAll ? "全部" : nil,
                             actionIdentifier: "continue-watching-all") {
                    router.push(.continueWatching)
                }
                .padding(.horizontal, AppTheme.horizontalPadding)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(items) { item in
                            card(item)
                        }
                    }
                    .padding(.horizontal, AppTheme.horizontalPadding)
                    .padding(.vertical, 2)
                }
                .compatScrollBounceBehaviorBasedOnSize()
            }
        }
    }

    private func card(_ item: ContinueWatchingItem) -> some View {
        let width: CGFloat = 236
        let height = width * 9 / 16

        return VStack(alignment: .leading, spacing: 7) {
            Button {
                resume(item)
            } label: {
                ZStack {
                    PosterImage(urlString: item.movie.pic, movie: item.movie,
                                cornerRadius: 12, hd: true)
                        .frame(width: width, height: height)
                    LinearGradient(colors: [.clear, .black.opacity(0.62)],
                                   startPoint: .center, endPoint: .bottom)
                    Image(systemName: "play.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1))
                    if coordinator.resolvingID == item.id {
                        Circle().fill(.black.opacity(0.52)).frame(width: 46, height: 46)
                        ProgressView().tint(.white)
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottom) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.28))
                            Rectangle()
                                .fill(AppTheme.accent)
                                .frame(width: proxy.size.width * item.progress)
                        }
                    }
                    .frame(height: 3)
                }
            }
            .buttonStyle(PressScaleButtonStyle(scale: 0.97))
            .disabled(coordinator.resolvingID != nil)
            .accessibilityLabel("继续播放 \(item.movie.name)，\(item.episodeLabel)")
            .accessibilityHint("从上次观看位置继续")

            Button {
                router.push(.detail(item.movie))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.movie.name)
                        .font(.headline)
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    Text("\(item.episodeLabel) · 剩余 \(TitleMeta.durationText(item.remainingSeconds))")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看 \(item.movie.name) 详情")
        }
        .frame(width: width, alignment: .leading)
        .contextMenu {
            Button {
                router.push(.detail(item.movie))
            } label: {
                Label("查看详情", systemImage: "info.circle")
            }
            Button(role: .destructive) {
                hide(item)
            } label: {
                Label("从继续观看隐藏", systemImage: "eye.slash")
            }
        }
    }

    private func hide(_ item: ContinueWatchingItem) {
        store.hideContinueWatching(item)
        dialogs.showToast("已从继续观看隐藏", icon: "eye.slash", actionTitle: "撤销") {
            store.showContinueWatching(item)
        }
    }

    private func resume(_ item: ContinueWatchingItem) {
        coordinator.resume(item, store: store, router: router,
                           dialogs: dialogs, playback: playback)
    }
}

/// 「继续观看」管理页：主列表与用户主动隐藏的条目分开呈现，隐藏项可恢复。
struct ContinueWatchingListView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost
    @StateObject private var coordinator = ContinuePlaybackCoordinator()

    var body: some View {
        List {
            let active = store.continueWatchingItems
            if active.isEmpty {
                Section {
                    EmptyStateView(icon: "play.rectangle",
                                   title: "还没有可续播的内容",
                                   message: "开始观看后，未看完的内容会出现在这里。")
                        .listRowBackground(Color.clear)
                }
            } else {
                Section("正在观看") {
                    ForEach(active) { item in
                        row(item, hidden: false)
                    }
                }
            }

            let hidden = store.hiddenContinueWatchingItems
            if !hidden.isEmpty {
                Section {
                    ForEach(hidden) { item in
                        row(item, hidden: true)
                    }
                } header: {
                    Text("已隐藏")
                } footer: {
                    Text("恢复后，条目会重新出现在发现和片库。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .compatScrollContentBackgroundHidden()
        .background(AppTheme.background)
        .navigationTitle("继续观看")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: ContinueWatchingItem, hidden: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                if hidden {
                    store.showContinueWatching(item)
                } else {
                    resume(item)
                }
            } label: {
                ZStack {
                    PosterImage(urlString: item.movie.pic, movie: item.movie,
                                cornerRadius: 8, thumbnail: true)
                        .frame(width: 112, height: 63)
                    if !hidden {
                        Image(systemName: coordinator.resolvingID == item.id ? "ellipsis" : "play.fill")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(.black.opacity(0.48), in: Circle())
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(coordinator.resolvingID != nil)

            VStack(alignment: .leading, spacing: 3) {
                Button {
                    router.push(.detail(item.movie))
                } label: {
                    Text(item.movie.name)
                        .font(.headline)
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(2)
                }
                .buttonStyle(.plain)
                Text("\(item.episodeLabel) · 剩余 \(TitleMeta.durationText(item.remainingSeconds))")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
                ProgressView(value: item.progress)
                    .tint(AppTheme.accent)
            }

            Spacer(minLength: 4)
            Button {
                if hidden {
                    store.showContinueWatching(item)
                } else {
                    store.hideContinueWatching(item)
                }
            } label: {
                Image(systemName: hidden ? "eye" : "eye.slash")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(hidden ? AppTheme.accent : AppTheme.secondary)
            .accessibilityLabel(hidden ? "恢复 \(item.movie.name)" : "隐藏 \(item.movie.name)")
        }
        .swipeActions(edge: .trailing) {
            if hidden {
                Button("恢复") { store.showContinueWatching(item) }
                    .tint(AppTheme.accent)
            } else {
                Button("隐藏", role: .destructive) {
                    store.hideContinueWatching(item)
                }
            }
        }
    }

    private func resume(_ item: ContinueWatchingItem) {
        coordinator.resume(item, store: store, router: router,
                           dialogs: dialogs, playback: playback)
    }
}
