import SwiftUI

/// 海报墙口味设置（设置 →「偏好与推荐」）。
///
/// 2026-12-12 细化：在原来的「内容形态 / 题材 / 年代 / 地区」之外，加入
///   **评分门槛、评价人数门槛、新鲜度倾向**，并让这些选项真正参与
///   `TasteScorer` 的打分（见 `PosterWallModel.applyTaste`）。
///
/// 版式照本 App 的设置页：说明卡 → 分组（每组一张卡片）→ 底部说明。
/// ★右上角不再有「清空」按钮（用户要求去掉；想重置就把所有选项再点一遍）。
struct TasteProfileView: View {
    @EnvironmentObject private var store: AppStore

    private var profile: TasteProfile { store.settings.tasteProfile }

    private static let ratingOptions: [(String, Double)] = [
        ("不限", 0), ("7 分以上", 7.0), ("8 分以上", 8.0), ("8.5 分以上", 8.5)
    ]
    private static let voteOptions: [(String, Int)] = [
        ("不限", 0), ("1 万人以上", 10_000), ("10 万人以上", 100_000)
    ]
    private static let freshnessOptions: [(String, String, String)] = [
        ("均衡", "balanced", "口碑与热度兼顾"),
        ("新片优先", "fresh", "近三年作品加权"),
        ("热度优先", "hot", "评价人数多的靠前"),
        ("口碑优先", "award", "评分高的靠前")
    ]

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    introCard

                    group(title: "内容形态", footer: "多选；不选表示不限。") {
                        chips(CatalogTaxonomy.kinds.map(\.name),
                              selected: Set(profile.media.map { kindName($0) })) { name in
                            mutate { $0.media = toggle(kindKey(name), in: $0.media) }
                        }
                    }
                    group(title: "题材", footer: "命中越多，排在越前面。") {
                        chips(CatalogTaxonomy.genres.map(\.name), selected: Set(profile.genres)) { name in
                            mutate { $0.genres = toggle(name, in: $0.genres) }
                        }
                    }
                    group(title: "年代", footer: "选中的年代区间会加权；多选时覆盖从最早到最晚。") {
                        chips(CatalogTaxonomy.eras.map(\.name), selected: Set(profile.eras)) { name in
                            mutate { $0.eras = toggle(name, in: $0.eras) }
                        }
                    }
                    group(title: "地区", footer: "按出品地区加权。") {
                        chips(CatalogTaxonomy.regions.map(\.name), selected: Set(profile.regions)) { name in
                            mutate { $0.regions = toggle(name, in: $0.regions) }
                        }
                    }
                    group(title: "评分门槛", footer: "低于门槛的作品会降到后面，不会被直接删除。") {
                        options(Self.ratingOptions.map(\.0),
                                selectedIndex: Self.ratingOptions.firstIndex(where: {
                                    $0.1 == profile.minRating
                                }) ?? 0) { index in
                            mutate { $0.minRating = Self.ratingOptions[index].1 }
                        }
                    }
                    group(title: "评价人数", footer: "挡掉「没多少人看过」的新片。") {
                        options(Self.voteOptions.map(\.0),
                                selectedIndex: Self.voteOptions.firstIndex(where: {
                                    $0.1 == profile.minVotes
                                }) ?? 0) { index in
                            mutate { $0.minVotes = Self.voteOptions[index].1 }
                        }
                    }
                    group(title: "新鲜度", footer: "决定评分与热度在排序里的相对权重。") {
                        options(Self.freshnessOptions.map(\.0),
                                selectedIndex: Self.freshnessOptions.firstIndex(where: {
                                    $0.1 == profile.freshness
                                }) ?? 0) { index in
                            mutate { $0.freshness = Self.freshnessOptions[index].1 }
                        }
                    }
                    group(title: "不想看（硬过滤）", footer: "选中的题材不会出现在海报墙任何行里。") {
                        chips(CatalogTaxonomy.genres.map(\.name)
                                .filter { ["恐怖", "惊悚", "犯罪", "战争", "纪录", "古装"].contains($0) },
                              selected: Set(profile.blockedGenres)) { name in
                            mutate { $0.blockedGenres = toggle(name, in: $0.blockedGenres) }
                        }
                    }

                    Text("数据来源：豆瓣 · TMDB · IMDb · AniList。翻译：系统本地，只翻标题 / 简介 / 标签。")
                        .font(.system(size: AppTheme.fsBadge))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.horizontal, 16)
                }
                .padding(.vertical, 14)
            }
        }
        .navigationTitle("偏好与推荐")
        .navigationBarTitleDisplayMode(.inline)
        // 选项变化后立即重建推荐池（首页的「为你推荐」也跟着换）。
        .onChange(of: profile) { _, new in
            PosterWallModel.shared.rebuildRecommendations(profile: new,
                                                         watched: store.watchHistory)
        }
    }

    // MARK: - 说明卡

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                Text("这里的选择会直接改变首页「为你推荐」")
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
            }
            Text("海报墙只按这些偏好排序与筛选，不影响片源搜索和播放。改完不需要重启，回到首页就是新的推荐。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.secondary)
                .lineSpacing(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
            .fill(AppTheme.surface))
        .padding(.horizontal, 16)
    }

    // MARK: - 分组

    @ViewBuilder
    private func group<Content: View>(title: String, footer: String? = nil,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: AppTheme.fsCaption, weight: .medium))
                .foregroundStyle(AppTheme.tertiary)
                .padding(.leading, 28)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                    .fill(AppTheme.surface))
                .padding(.horizontal, 16)
            if let footer {
                Text(footer)
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .padding(.horizontal, 28)
            }
        }
    }

    private func chips(_ options: [String], selected: Set<String>,
                       onToggle: @escaping (String) -> Void) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(options, id: \.self) { option in
                ChipView(title: option, isSelected: selected.contains(option)) {
                    onToggle(option)
                }
            }
        }
    }

    /// 单选胶囊行（评分 / 评价人数 / 新鲜度）。
    private func options(_ options: [String], selectedIndex: Int,
                         onSelect: @escaping (Int) -> Void) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, title in
                ChipView(title: title, isSelected: index == selectedIndex) {
                    onSelect(index)
                }
            }
        }
    }

    // MARK: - 工具

    private func kindName(_ key: String) -> String {
        CatalogTaxonomy.kind(named: key)?.name ?? key
    }

    private func kindKey(_ name: String) -> String {
        CatalogTaxonomy.kinds.first { $0.name == name }?.key ?? name
    }

    private func toggle(_ value: String, in list: [String]) -> [String] {
        var list = list
        if let index = list.firstIndex(of: value) {
            list.remove(at: index)
        } else {
            list.append(value)
        }
        return list
    }

    private func mutate(_ change: (inout TasteProfile) -> Void) {
        var copy = store.settings.tasteProfile
        change(&copy)
        store.settings.tasteProfile = copy
        store.saveSettings()
    }
}
