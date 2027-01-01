import SwiftUI

/// 「为你推荐」详情页。
///
/// ★与首页共用 `PosterWallModel.shared` 的推荐池与打分规则，所以**进页看到的顺序
///   和首页完全一致**（2026-12-12 修「首页一组、点进去另一组」）。
/// 右上角「刷新」= 向近期栏目取更深一页并重新去重/排序，
/// 换一批**候选**而不只是换顺序；刷新中保留旧结果并显示进度。
struct RecommendView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @ObservedObject private var model = PosterWallModel.shared

    private var profile: TasteProfile { store.settings.tasteProfile }

    private var works: [CatalogWork] {
        model.recommendPool
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if model.isRerolling {
                        refreshStatusCard
                    }
                    if works.isEmpty {
                        EmptyStateView(icon: "sparkles", title: "还没有可推荐的内容",
                                       message: "回到首页刷新一次，或到「偏好与推荐」选几项口味。")
                            .padding(.top, 30)
                    } else {
                        grid
                    }
                }
                .padding(.vertical, 12)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("为你推荐")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.isRerolling {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AppTheme.accent)
                        .accessibilityLabel("正在刷新推荐")
                        .accessibilityIdentifier("recommend-refreshing")
                } else {
                    Button {
                        Task {
                            await model.rerollRecommendations(settings: store.settings,
                                                              watched: store.watchHistory)
                            dialogs.showToast("已换一批推荐", icon: "sparkles")
                        }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(AppTheme.accent)
                    }
                    .accessibilityLabel("换一批推荐")
                    .accessibilityIdentifier("recommend-refresh")
                }
            }
        }
        // 口味在别处改过、但推荐池还没重算（例如改了设置又回到这里）：补一次。
        .task {
            if model.recommendPool.isEmpty, !model.rows.isEmpty {
                model.rebuildRecommendations(profile: profile, watched: store.watchHistory)
            }
        }
        // 「已看过」变化：剔除已看过的、重贴角标。
        .onChangeCompat(of: store.watchHistory) { new in
            model.applyWatched(new, profile: profile)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(profileSummary)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
            Text(model.isRerolling
                 ? "共 \(works.count) 部 · 正在刷新…"
                 : "共 \(works.count) 部 · 点右上角重新取一轮")
                .font(.system(size: AppTheme.fsBadge))
                .foregroundStyle(model.isRerolling ? AppTheme.accent : AppTheme.tertiary.opacity(0.8))
        }
        .padding(.horizontal, 16)
    }

    /// 刷新中间态：原生 ProgressView + 已检查片单数，旧结果继续留在下方。
    private var refreshStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("正在换一批推荐")
                    .font(.system(size: AppTheme.fsBody, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                Spacer()
                Text(model.rerollTotal > 0
                     ? "\(model.rerollFinished) / \(model.rerollTotal) 个片单"
                     : "准备中…")
                    .font(.system(size: AppTheme.fsLabel))
                    .foregroundStyle(AppTheme.tertiary)
                    .monospacedDigit()
            }
            if model.rerollTotal > 0 {
                ProgressView(value: Double(model.rerollFinished),
                             total: Double(max(1, model.rerollTotal)))
                    .tint(AppTheme.accent)
            } else {
                ProgressView().tint(AppTheme.accent)
            }
            Text("当前推荐保留，完成后自动替换；取不到新内容会保留旧结果。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
                .fill(AppTheme.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.radiusPanel, style: .continuous)
                .strokeBorder(AppTheme.divider, lineWidth: 0.5)
        )
        .padding(.horizontal, 16)
    }

    /// 口味摘要：让用户看到「为什么推荐这些」。
    private var profileSummary: String {
        if profile.isEmpty { return "近期优先 · 尚未设置口味" }
        return "按口味：\(profile.summary)"
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)], spacing: 14) {
            ForEach(works) { work in
                CatalogPosterCard(work: work, width: nil,
                                  onToggleWatched: { toggleWatched(work) }) {
                    open(work)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func toggleWatched(_ work: CatalogWork) {
        let watched = store.toggleWatched(work)
        dialogs.showToast(watched ? "已标记看过" : "已取消标记",
                          icon: watched ? "checkmark.circle.fill" : "checkmark.circle")
    }

    private func open(_ work: CatalogWork) {
        router.push(.catalogDetail(work))
    }
}
