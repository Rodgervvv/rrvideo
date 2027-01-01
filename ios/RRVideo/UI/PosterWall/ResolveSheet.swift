import SwiftUI

/// 半屏「找片源」：目录条目 → 可播条目的桥。
///
/// 首次点开展示简介 + 匹配进度 + 来源；解析缓存命中时由调用方直接进详情，不弹这里。
/// 无匹配时提供「收藏到想看 / 手动搜索」。
///
/// ★2026-12-12 改造（用户四点）：
///   1. 源按质量顺序（`AppStore.searchableSites` 已由 `SourcePlanner` 按健康分排好）分批并发；
///   2. 边搜边出结果：每搜完一个源就刷新列表，不等整轮结束；
///   3. 状态不再用进度条，改成标题旁的转圈 + 「批 2/3 · 已查 5/20」文字；
///   4. 多轮：第一批没凑够 2 个来源就继续下一批，直到找够或源用完。
struct ResolveSheet: View {
    var work: CatalogWork
    /// 从详情页手动选源时，选完直接把结果交给当前详情页；为 nil 时保持原来的 push 行为。
    var onPick: ((CatalogResolver.Match) -> Void)? = nil
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var matches: [CatalogResolver.Match] = []
    @State private var tried = 0
    @State private var total = 0
    @State private var batch = 1
    @State private var batches = 1
    @State private var running: [String] = []
    @State private var isSearching = false
    @State private var didFinish = false
    @State private var translatedTitle: String?
    @State private var translatedIntro: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    introCard
                    statusLine
                    if !matches.isEmpty {
                        resultsBlock
                    } else if didFinish {
                        noResults
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
            }
        }
        .background(AppTheme.background)
        .compatPresentationDetents([.medium, .large])
        .compatPresentationDragIndicator(true)
        // `.task` 在视图消失时由 SwiftUI 自动取消；`CatalogResolver.resolve` 的批次循环
        // 会在取消点退出，不会继续把后面的源一轮轮打完。
        .task { await resolve() }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            CatalogPosterImage(url: work.poster, alts: work.posterAlternates,
                               cornerRadius: 8)
                .frame(width: 78, height: 112)
            VStack(alignment: .leading, spacing: 5) {
                Text(translatedTitle ?? work.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let rating = work.rating, rating > 0 {
                        Text("\(work.ratingSource) \(String(format: "%.1f", rating))")
                            .font(.system(size: AppTheme.fsLabel, weight: .semibold))
                            .foregroundStyle(AppTheme.gold)
                        Text("·").foregroundStyle(AppTheme.tertiary)
                    }
                    Text(work.metaLine)
                        .font(.system(size: AppTheme.fsLabel))
                        .foregroundStyle(AppTheme.secondary)
                        .lineLimit(1)
                }
                if !work.genres.isEmpty {
                    Text(work.genres.joined(separator: " / "))
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            // ★搜索状态放在头部右侧：一个转圈，而不是进度条。
            //   用户 2026-12-12：「搜索状态不应该是进度条，而是改成一个转圈的 loading 状态，
            //   并放在其他合适的位置」——标题旁边是最自然的位置，进度文字仍在下方。
            if isSearching {
                ProgressView()
                    .controlSize(.small)
                    .tint(AppTheme.accent)
                    .accessibilityIdentifier("resolve-spinner")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var introCard: some View {
        Group {
            let intro = translatedIntro ?? work.intro
            if !intro.isEmpty {
                Text(intro)
                    .font(.system(size: AppTheme.fsCaption + 0.5))
                    .foregroundStyle(AppTheme.secondary)
                    .lineSpacing(3)
                    .lineLimit(4)
            }
        }
    }

    // MARK: - 进度文字（状态用头部转圈，这里只放一行「正在查 X · 已查 n/m」）

    private var statusLine: some View {
        HStack(spacing: 7) {
            if !matches.isEmpty {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.green)
            }
            Text(statusText)
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 16)
        .accessibilityIdentifier("resolve-status")
    }

    private var statusText: String {
        if didFinish {
            return matches.isEmpty ? "没有找到可播放的来源" : "已找到 \(matches.count) 个来源，已查 \(tried)/\(total)"
        }
        if isSearching {
            var parts: [String] = []
            if let name = running.first {
                parts.append("正在查 \(name)")
            } else {
                parts.append("正在查找")
            }
            if batches > 1 { parts.append("第 \(batch)/\(batches) 批") }
            parts.append("已查 \(tried)/\(total)")
            return parts.joined(separator: " · ")
        }
        return "准备查找"
    }

    // MARK: - 结果（边搜边显示）

    private var resultsBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(matches) { match in
                matchRow(match)
            }
            HStack(spacing: 10) {
                Button {
                    play(matches[0])
                } label: {
                    Text("播放（\(siteName(of: matches[0]))）")
                        .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                        .foregroundStyle(AppTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(AppTheme.accent))
                }
                Button {
                    router.openSearch(query: work.title)
                    dismiss()
                } label: {
                    Text("手动搜索")
                        .font(.system(size: AppTheme.fsSubtitle))
                        .foregroundStyle(AppTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(AppTheme.controlBackground))
                }
            }
            .buttonStyle(PressScaleButtonStyle(scale: 0.95))
            .padding(.top, 6)
        }
    }

    private func matchRow(_ match: CatalogResolver.Match) -> some View {
        Button {
            play(match)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(siteName(of: match))
                        .font(.system(size: AppTheme.fsBody, weight: .medium))
                        .foregroundStyle(AppTheme.text)
                        .lineLimit(1)
                    Text(matchSubtitle(match))
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(Int(match.score * 100))%")
                    .font(.system(size: AppTheme.fsCaption, weight: .semibold))
                    .foregroundStyle(match.score >= 0.75 ? AppTheme.green : AppTheme.yellow)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .fill(AppTheme.surface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.97))
    }

    private func siteName(of match: CatalogResolver.Match) -> String {
        store.site(for: match.siteKey)?.presentableName ?? match.siteKey
    }

    private func matchSubtitle(_ match: CatalogResolver.Match) -> String {
        var parts = [match.movie.name]
        if !match.movie.remarks.isEmpty { parts.append(match.movie.remarks) }
        if !match.movie.metaLine.isEmpty { parts.append(match.movie.metaLine) }
        return parts.joined(separator: " · ")
    }

    private var noResults: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(AppTheme.tertiary)
            Text("没有找到可播放的来源")
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                .foregroundStyle(AppTheme.text)
            Text("可以收藏到「想看」，换个片源后再试，或者直接手动搜索。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button {
                    store.toggleWatchlist(work)
                    dialogs.showToast(store.isInWatchlist(work) ? "已加入想看" : "已从想看移除",
                                      icon: "bookmark")
                    dismiss()
                } label: {
                    Text(store.isInWatchlist(work) ? "已加入想看" : "收藏到想看")
                        .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(AppTheme.accentSoft))
                }
                Button {
                    router.openSearch(query: work.title)
                    dismiss()
                } label: {
                    Text("手动搜索")
                        .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                        .foregroundStyle(AppTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Capsule().fill(AppTheme.controlBackground))
                }
            }
            .buttonStyle(PressScaleButtonStyle(scale: 0.95))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    // MARK: - 行为

    private func play(_ match: CatalogResolver.Match) {
        dismiss()
        if let onPick {
            onPick(match)
        } else {
            router.push(.detail(match.movie))
        }
    }

    private func resolve() async {
        guard !isSearching else { return }
        // ★源顺序 = 质量顺序：`store.resolveSites` 由 `SourcePlanner.resolveCandidates` 产出，
        //   已经按健康分（可用性/可靠度/延迟/吞吐，来自导入与复检的探测结果）降序排好，
        //   当前源置顶；这里不截断，分批由 `CatalogResolver` 按并发数切。
        let sites = store.resolveSites
        total = sites.count
        tried = 0
        if sites.isEmpty {
            didFinish = true
            return
        }
        isSearching = true
        let batchSize = max(2, min(16, store.settings.searchConcurrency))
        let outcome = await CatalogResolver.shared.resolve(work, sites: sites,
                                                           batchSize: batchSize) { progress in
            Task { @MainActor in
                matches = progress.matches
                tried = progress.tried
                total = progress.total
                batch = progress.batch
                batches = progress.batches
                running = progress.running
                if progress.finished { didFinish = true }
            }
        }
        matches = outcome.matches
        didFinish = true
        isSearching = false
        await translateIfNeeded()
    }

    /// 英文/日文标题与简介：缓存命中直接换；否则等宿主 `.translationTask`（见 `PosterWallHomeView`）。
    private func translateIfNeeded() async {
        if work.titleIsTranslated,
           let cached = await TranslationService.shared.cached(work.title, kind: "title") {
            translatedTitle = cached
        }
        if work.introIsTranslated, !work.intro.isEmpty,
           let cached = await TranslationService.shared.cached(work.intro, kind: "intro") {
            translatedIntro = cached
        }
    }
}
