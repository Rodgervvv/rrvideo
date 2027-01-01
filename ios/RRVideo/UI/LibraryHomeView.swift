import SwiftUI

/// 「片库」根页：只放用户自己的内容，设置收进右上角齿轮。
struct LibraryHomeView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var libraryIsEmpty: Bool {
        store.favorites.isEmpty
            && store.history.isEmpty
            && store.watchlist.isEmpty
            && store.playlistBookmarks.isEmpty
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id("library-top")
                        VStack(spacing: 20) {
                            ContinueWatchingRail()
                            if !store.favorites.isEmpty {
                                favoritesPreview
                            }
                            if libraryIsEmpty {
                                emptyLibrary
                            }
                            if !store.watchlist.isEmpty {
                                watchlistPreview
                            }
                            libraryEntries
                        }
                    }
                    .padding(.vertical, 12)
                    .padding(.bottom, 28)
                }
                .onChangeCompat(of: router.rootScrollRequest) { _ in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                        proxy.scrollTo("library-top", anchor: .top)
                    }
                }
            }
        }
        .navigationTitle("片库")
        .compatToolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    router.push(.settings)
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(AppTheme.text)
                }
                .accessibilityLabel("设置")
                .accessibilityIdentifier("library-settings")
            }
        }
    }

    private var favoritesPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "收藏", trailing: "全部",
                         actionIdentifier: "library-favorites-all") {
                router.push(.favorites)
            }
            .padding(.horizontal, AppTheme.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(store.favorites.prefix(10)) { saved in
                        PosterCard(movie: saved.movie, width: 112) {
                            router.push(.detail(saved.movie))
                        }
                    }
                }
                .padding(.horizontal, AppTheme.horizontalPadding)
            }
            .compatScrollBounceBehaviorBasedOnSize()
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.stack.badge.plus")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(AppTheme.tertiary)
            Text("片库还是空的")
                .font(.headline)
                .foregroundStyle(AppTheme.text)
            Text("在发现页遇到想看的影片，可以收藏、加入想看，或直接开始观看。")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("去发现") {
                router.setPath([], for: .discover)
                router.tab = .discover
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(AppTheme.onAccent)
            .padding(.horizontal, 22)
            .frame(minHeight: 44)
            .background(AppTheme.accent, in: Capsule())
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                .fill(AppTheme.surface)
        )
        .padding(.horizontal, AppTheme.horizontalPadding)
    }

    private var watchlistPreview: some View {
        SettingsGroup(title: "想看") {
            ForEach(Array(store.watchlist.prefix(3).enumerated()), id: \.element.id) { index, item in
                SettingRow(icon: "bookmark",
                           title: item.work.title,
                           subtitle: item.work.metaLine) {
                    router.push(.catalogDetail(item.work))
                }
                if index < min(2, store.watchlist.count - 1) {
                    RowDivider()
                }
            }
            if store.watchlist.count > 3 {
                RowDivider()
            }
            SettingRow(icon: "list.bullet", title: "全部想看",
                       accessory: .value("\(store.watchlist.count) 部")) {
                router.push(.watchlist)
            }
        }
    }

    private var libraryEntries: some View {
        SettingsGroup(title: "我的片库") {
            SettingRow(icon: "heart", title: "收藏",
                       accessory: .value("\(store.favoriteCount) 部")) {
                router.push(.favorites)
            }
            RowDivider()
            SettingRow(icon: "bookmark", title: "想看",
                       accessory: .value("\(store.watchlist.count) 部")) {
                router.push(.watchlist)
            }
            RowDivider()
            SettingRow(icon: "rectangle.stack", title: "收藏片单",
                       accessory: .value("\(store.playlistBookmarks.count) 个")) {
                router.push(.playlistBookmarks)
            }
            RowDivider()
            SettingRow(icon: "clock", title: "观看历史",
                       accessory: .value("\(store.historyCount) 条")) {
                router.push(.history)
            }
            RowDivider()
            SettingRow(icon: "sparkles", title: "推荐偏好",
                       subtitle: preferenceSummary,
                       accessory: .value("调整")) {
                router.push(store.settings.posterWallEnabled ? .tasteProfile : .preferences)
            }
        }
    }

    private var preferenceSummary: String {
        if store.settings.posterWallEnabled {
            let summary = store.settings.tasteProfile.summary
            return summary.isEmpty ? "尚未设置，按热度与评分推荐" : summary
        }
        let genres = store.settings.preferredGenres
        if genres.isEmpty { return "尚未设置，按热度与新鲜度推荐" }
        return genres.prefix(3).joined(separator: "、")
    }
}

/// 全部收藏片单：与「想看」分开管理，不在根页截断。
struct PlaylistBookmarksView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        Group {
            if store.playlistBookmarks.isEmpty {
                EmptyStateView(icon: "rectangle.stack",
                               title: "还没有收藏片单",
                               message: "在片单详情页点收藏后，会出现在这里。")
                    .frame(maxHeight: .infinity, alignment: .center)
                    .background(AppTheme.background.ignoresSafeArea())
            } else {
                List(store.playlistBookmarks) { bookmark in
                    Button {
                        router.push(.playlist(bookmark.playlist))
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.stack.fill")
                                .font(.title3)
                                .foregroundStyle(AppTheme.accent)
                                .frame(width: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(bookmark.playlist.title)
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.text)
                                    .lineLimit(2)
                                if !bookmark.playlist.subtitle.isEmpty {
                                    Text(bookmark.playlist.subtitle)
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.insetGrouped)
                .compatScrollContentBackgroundHidden()
                .background(AppTheme.background)
            }
        }
        .navigationTitle("收藏片单")
        .navigationBarTitleDisplayMode(.inline)
    }
}
