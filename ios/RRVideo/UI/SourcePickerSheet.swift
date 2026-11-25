import SwiftUI

// MARK: - 切换片源

/// 首页 Hero 左上角那颗片源胶囊点开的面板。
/// 选源即切（HomeView 的 task(id:) 会跟着重载），并保留「管理配置」出口。
struct SourcePickerSheet: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.playableSites) { item in
                        Button {
                            store.selectSite(item)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.displayName)
                                        .font(.system(size: AppTheme.fsSubtitle))
                                        .foregroundStyle(AppTheme.text)
                                    Text(item.sourceLabel)
                                        .font(.system(size: AppTheme.fsCaption))
                                        .foregroundStyle(AppTheme.tertiary)
                                }
                                Spacer()
                                if item.key == store.activeSiteKey {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                        }
                    }
                } header: {
                    Text("当前配置：\(store.activeConfig?.name ?? "无")")
                }

                Section {
                    if store.playableSites.isEmpty {
                        Button("去添加配置") {
                            dismiss()
                            router.path = [.configs]
                        }
                        .foregroundStyle(AppTheme.accent)
                    } else {
                        Button("管理配置") {
                            dismiss()
                            router.push(.configs)
                        }
                        .foregroundStyle(AppTheme.accent)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .navigationTitle("切换片源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
