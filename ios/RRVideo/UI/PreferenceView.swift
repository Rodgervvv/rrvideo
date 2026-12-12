import SwiftUI

/// 偏好与推荐：**按源的真实分类**挑选想看的内容类型。
///
/// 需求来源（2026-11-29 用户）：「偏好与推荐不要从设置里面去设，应该放到『我的』里面去设置」，
/// 并且「要能够设置到类型级别（比如说喜剧片、爱情剧等），而不是只设置电影或者电视剧」。
///
/// 所以这里不写死任何类型名，而是读**当前片源的分类表**（`ClassTree` 恢复两级后）：
///   - 有子类的父类（电影 / 电视剧 / 动漫…）作为分组标题
///   - 子类（喜剧片 / 爱情片 / 国产剧…）作为可勾选项
///   - 源本身是扁平分类时，直接列出全部
/// 勾选结果存进 `AppSettings.preferredGenres`（按名字保存，跨源进小程序也能命中）。
struct PreferenceView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var dialogs: DialogCenter

    @State private var loading = false
    @State private var errorText = ""
    /// (分组标题, 该组可选项)。分组标题为空表示「平铺」。
    @State private var sections: [(title: String, items: [TypeClass])] = []

    private var selected: Set<String> { Set(store.settings.preferredGenres) }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    header
                    if loading && sections.isEmpty {
                        ProgressView().tint(AppTheme.tertiary).padding(.top, 40)
                    } else if sections.isEmpty {
                        EmptyStateView(icon: "sparkles",
                                       title: errorText.isEmpty ? "这个片源没有分类表" : "读取分类失败",
                                       message: errorText.isEmpty
                                        ? "当前片源没有提供分类，回到首页换一个片源再试。"
                                        : errorText)
                    } else {
                        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                            SettingsGroup(title: section.title) {
                                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                                    preferenceRow(item)
                                    if index < section.items.count - 1 { RowDivider() }
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
                .padding(.bottom, 28)
            }
        }
        .navigationTitle("偏好与推荐")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .immersiveScrollEdge()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !selected.isEmpty {
                    Button("清除") {
                        store.settings.preferredGenres = []
                        store.saveSettings()
                        dialogs.showToast("已清除偏好", icon: "checkmark.circle")
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
        }
        .task { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("选中喜欢的类型，首页横幅会优先推荐它们。")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.secondary)
            Text(selected.isEmpty
                 ? "未选择时按热度与新鲜度推荐"
                 : "已选 \(selected.count) 个类型")
                .font(.system(size: AppTheme.fsCaption))
                .foregroundStyle(AppTheme.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private func preferenceRow(_ item: TypeClass) -> some View {
        Button {
            toggle(item.typeName)
        } label: {
            HStack(spacing: 12) {
                Text(item.typeName)
                    .font(.system(size: AppTheme.fsSubtitle))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if selected.contains(item.typeName) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(AppTheme.accent)
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(AppTheme.tertiary.opacity(0.5))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pref-\(item.typeName)")
    }

    private func toggle(_ name: String) {
        var genres = store.settings.preferredGenres
        if let index = genres.firstIndex(of: name) {
            genres.remove(at: index)
        } else {
            genres.append(name)
        }
        store.settings.preferredGenres = genres
        store.saveSettings()
    }

    /// 读当前片源的分类表并整理成分组。
    private func load() async {
        guard let site = store.activeSite else {
            errorText = "还没有选择片源"
            return
        }
        loading = true
        defer { loading = false }
        let raw = (try? await store.sourceService.fetchClasses(site: site, fresh: false)) ?? []
        guard !raw.isEmpty else {
            errorText = "当前片源没有返回分类表"
            return
        }
        let normalized = ClassTree.normalized(raw)
        // 复用 ClassTree 的唯一口径：一级分类 + 某类的子分类。
        // 有子类的父类出分组，没子类的父类本身作为可选项（源是扁平分类时全都落在这里）。
        var sections: [(String, [TypeClass])] = []
        var loose: [TypeClass] = []
        for top in ClassTree.topLevel(normalized) {
            let children = ClassTree.children(of: top.typeId, in: normalized)
            if children.isEmpty {
                loose.append(top)
            } else {
                sections.append((top.typeName, children))
            }
        }
        if !loose.isEmpty {
            sections.insert((sections.isEmpty ? "全部类型" : "其它分类", loose), at: 0)
        }
        self.sections = sections
    }
}
