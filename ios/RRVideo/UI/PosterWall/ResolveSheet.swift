import SwiftUI

/// 半屏「找片源」：目录条目 → 可播条目的桥。
///
/// 首次点开展示简介 + 匹配进度 + 来源；解析缓存命中时由调用方直接进详情，不弹这里。
/// 无匹配时提供「收藏到想看 / 手动搜索」。
struct ResolveSheet: View {
    var work: CatalogWork
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @Environment(\.dismiss) private var dismiss

    @State private var matches: [CatalogResolver.Match] = []
    @State private var attempted = 0
    @State private var total = 0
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
                    progressBlock
                    if didFinish {
                        resultsBlock
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
            }
        }
        .background(AppTheme.background)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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

    // MARK: - 进度

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isSearching ? "正在 \(total) 个片源中查找…" : (didFinish ? "查找完成" : "准备查找"))
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.secondary)
                Spacer()
                if isSearching, total > 0 {
                    Text("\(attempted) / \(total)")
                        .font(.system(size: AppTheme.fsCaption, weight: .medium))
                        .foregroundStyle(AppTheme.tertiary)
                }
            }
            ProgressView(value: total > 0 ? Double(attempted) / Double(total) : 0)
                .tint(AppTheme.accent)
        }
    }

    // MARK: - 结果

    @ViewBuilder
    private var resultsBlock: some View {
        if matches.isEmpty {
            noResults
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("找到 \(matches.count) 个来源")
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                ForEach(matches) { match in
                    matchRow(match)
                }
                HStack(spacing: 10) {
                    Button {
                        play(matches[0])
                    } label: {
                        Text("播放（\(siteName(of: matches[0]))）")
                            .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(AppTheme.accent))
                    }
                    Button {
                        router.showSearch = true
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
                    router.showSearch = true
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
        router.push(.detail(match.movie))
    }

    private func resolve() async {
        guard !isSearching else { return }
        let sites = store.searchableSites
        total = sites.count
        attempted = 0
        if sites.isEmpty {
            didFinish = true
            return
        }
        isSearching = true
        let optionTitle = work.title
        let outcome = await CatalogResolver.shared.resolve(work, sites: sites) { done, all in
            Task { @MainActor in
                attempted = done
                total = all
            }
        }
        matches = outcome.matches
        didFinish = true
        isSearching = false
        _ = optionTitle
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
