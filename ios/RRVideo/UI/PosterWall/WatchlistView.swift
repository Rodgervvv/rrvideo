import SwiftUI

/// 想看清单：目录条目（不一定可播）的本地清单。
///
/// 与「收藏」分开：收藏是带 `siteKey/vodId` 的可播记录；想看是媒体站条目。
/// 点条目重新走半屏找片源。
struct WatchlistView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var resolveSheet: CatalogWork?

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                if store.watchlist.isEmpty {
                    EmptyStateView(icon: "bookmark", title: "还没有想看的内容",
                                   message: "找片源没有命中时，可以在半屏页点「收藏到想看」。")
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                        GridItem(.flexible(), spacing: 12),
                                        GridItem(.flexible(), spacing: 12)], spacing: 14) {
                        ForEach(store.watchlist) { item in
                            CatalogPosterCard(work: item.work, width: nil) {
                                open(item.work)
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    store.removeWatchlist(item)
                                } label: {
                                    Label("从想看移除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
        .navigationTitle("想看")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $resolveSheet) { work in
            ResolveSheet(work: work)
        }
    }

    private func open(_ work: CatalogWork) {
        Task {
            if let matches = await CatalogResolver.shared.cachedMatches(for: work),
               let first = matches.first {
                await MainActor.run { router.push(.detail(first.movie)) }
            } else {
                await MainActor.run { resolveSheet = work }
            }
        }
    }
}
