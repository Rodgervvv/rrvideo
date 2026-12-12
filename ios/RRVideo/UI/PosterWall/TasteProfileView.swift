import SwiftUI

/// 海报墙口味设置：内容形态 / 题材 / 年代 / 地区 / 不想看。
///
/// 全部来自媒体站分类（见 `CatalogTaxonomy`），不读当前片源的 class 表。
/// 保存进 `AppSettings.tasteProfile`；“不想看”是硬过滤，其余只参与排序。
struct TasteProfileView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter

    private var profile: TasteProfile { store.settings.tasteProfile }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("选择你爱看的，海报墙会按这些优先推荐。只影响排序，不影响片源搜索与播放。")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.secondary)
                        .padding(.horizontal, 16)

                    group(title: "内容形态") {
                        chips(CatalogTaxonomy.kinds.map(\.name), selected: Set(profile.media.map { kindName($0) })) { name in
                            mutate { $0.media = toggle(kindKey(name), in: $0.media) }
                        }
                    }
                    group(title: "题材") {
                        chips(CatalogTaxonomy.genres.map(\.name), selected: Set(profile.genres)) { name in
                            mutate { $0.genres = toggle(name, in: $0.genres) }
                        }
                    }
                    group(title: "年代") {
                        chips(CatalogTaxonomy.eras.map(\.name), selected: Set(profile.eras)) { name in
                            mutate { $0.eras = toggle(name, in: $0.eras) }
                        }
                    }
                    group(title: "地区") {
                        chips(CatalogTaxonomy.regions.map(\.name), selected: Set(profile.regions)) { name in
                            mutate { $0.regions = toggle(name, in: $0.regions) }
                        }
                    }
                    group(title: "不想看（硬过滤）") {
                        chips(["恐怖", "惊悚", "情色", "短剧", "战争"], selected: Set(profile.blockedGenres)) { name in
                            mutate { $0.blockedGenres = toggle(name, in: $0.blockedGenres) }
                        }
                    }
                    Text("数据来源：豆瓣 · TMDB · IMDb · AniList。翻译：系统本地，只翻标题 / 简介 / 标签；人名优先中文源。")
                        .font(.system(size: AppTheme.fsBadge))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.horizontal, 16)
                }
                .padding(.vertical, 14)
            }
        }
        .navigationTitle("偏好与推荐")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !profile.isEmpty || !profile.blockedGenres.isEmpty {
                    Button("清空") {
                        store.settings.tasteProfile = TasteProfile()
                        store.saveSettings()
                        dialogs.showToast("已清空口味", icon: "checkmark.circle")
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
        }
    }

    @ViewBuilder
    private func group<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                .foregroundStyle(AppTheme.text)
                .padding(.horizontal, 16)
            content()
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
        .padding(.horizontal, 16)
    }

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
