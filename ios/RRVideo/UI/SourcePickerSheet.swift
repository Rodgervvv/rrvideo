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
                    Toggle(isOn: $store.settings.aggregateEnabled) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("全源聚合")
                                .font(.system(size: AppTheme.fsSubtitle))
                                .foregroundStyle(AppTheme.text)
                            Text("合并所有可用片源的首页内容；开启后首页按系列跨源合并。")
                                .font(.system(size: AppTheme.fsCaption))
                                .foregroundStyle(AppTheme.tertiary)
                        }
                    }
                    .tint(AppTheme.accent)
                    .listRowBackground(Color.clear)
                } header: {
                    Text("首页模式")
                }

                if !store.settings.aggregateEnabled {
                    Section {
                        ForEach(store.playableSites) { item in
                            Button {
                                store.selectSite(item)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.presentableName)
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
                            .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text("当前配置：\(store.activeConfig?.name ?? "无")")
                    }
                }

                Section {
                    if store.playableSites.isEmpty {
                        Button("去添加配置") {
                            dismiss()
                            router.path = [.configs]
                        }
                        .foregroundStyle(AppTheme.accent)
                        .listRowBackground(Color.clear)
                    } else {
                        Button("管理配置") {
                            dismiss()
                            router.push(.configs)
                        }
                        .foregroundStyle(AppTheme.accent)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .listRowBackground(Color.clear)
            .background(Color.clear)
            .navigationTitle("片源设置")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // 系统 sheet 的玻璃材质：不再用纯黑背景；再压一层固定深色，
        // 避免 sheet 展开时采样到首页不同区域、导致行底色跟着变。
        .presentationBackground {
            ZStack {
                Rectangle().fill(.thickMaterial)
                // 固定深色压一层：sheet 展开时不再随背后的首页海报变色。
                Rectangle().fill(Color.black.opacity(0.60))
            }
        }
        .onChange(of: store.settings) { _, _ in store.saveSettings() }
    }
}
