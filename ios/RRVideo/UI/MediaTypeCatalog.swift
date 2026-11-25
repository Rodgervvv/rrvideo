import SwiftUI

// MARK: - 媒体类型

/// 首页「媒体类型」的固定目录。
///
/// 为什么不直接用片源返回的分类当圆钮：不同源的分类粒度差别很大（CMS 是「华语电影 / 欧美剧」，
/// Emby 是「电影 / 剧集」，JS 源五花八门），直接铺会一会儿 3 个、一会儿 30 个，首页永远在抖。
/// 这里把分类归并成 8 个稳定的类型：圆钮数量固定，点进去再按源自己的子分类细分。
///
/// 每个圆钮的封面由两部分合成：类型色渐变（永远在）+ 该类型在首页 Feed 里的第一张海报（有则叠）。
/// 所以封面天然跟着当前片源和当前内容走，不需要内置任何图片资源。
struct MediaKind: Identifiable {
    let key: String
    let name: String
    let symbol: String
    let colors: [Color]
    let keywords: [String]
    /// 匹配优先级：越小越先认领。「短剧」必须排在「剧集」前面，否则永远被「剧」吃掉。
    let priority: Int

    var id: String { key }

    /// 展示顺序（与参考图一致：电影 → 剧集 → 综艺 → 动漫 → 纪录片 → 短剧 → 体育 → 少儿）
    static let displayOrder: [MediaKind] = [
        MediaKind(key: "movie", name: "电影", symbol: "film.stack",
                  colors: [AppTheme.hex(0xB3261E), AppTheme.hex(0xFF6A00)],
                  // 「片」必须带上：CMS 源大量按「动作片 / 喜剧片 / 科幻片 / 悬疑片」拆类，
                  // 只认「电影」会漏掉十几个最常见的分类。其余类型 priority 更小，先认领动画片/伦理片等。
                  keywords: ["电影", "影片", "片"], priority: 6),
        MediaKind(key: "series", name: "剧集", symbol: "tv",
                  colors: [AppTheme.hex(0x2B3A8F), AppTheme.hex(0x3FA9C9)],
                  keywords: ["剧集", "电视剧", "连续剧", "剧"], priority: 7),
        MediaKind(key: "variety", name: "综艺", symbol: "sparkles",
                  colors: [AppTheme.hex(0x8E1F8E), AppTheme.hex(0xFFB400)],
                  keywords: ["综艺", "真人秀", "脱口秀"], priority: 2),
        MediaKind(key: "anime", name: "动漫", symbol: "flame.fill",
                  colors: [AppTheme.hex(0x4B2E83), AppTheme.hex(0xFF6FA5)],
                  keywords: ["动漫", "动画", "番剧"], priority: 3),
        MediaKind(key: "doc", name: "纪录片", symbol: "leaf.fill",
                  colors: [AppTheme.hex(0x0F4D45), AppTheme.hex(0x4FB286)],
                  keywords: ["纪录", "解说"], priority: 1),
        MediaKind(key: "short", name: "短剧", symbol: "bolt.horizontal.fill",
                  colors: [AppTheme.hex(0xB3123E), AppTheme.hex(0x6C3FA0)],
                  keywords: ["短剧", "微短剧"], priority: 0),
        MediaKind(key: "sport", name: "体育", symbol: "sportscourt.fill",
                  colors: [AppTheme.hex(0x123A82), AppTheme.hex(0x00A8C6)],
                  keywords: ["体育", "赛事", "足球", "篮球"], priority: 4),
        MediaKind(key: "kids", name: "少儿", symbol: "figure.2.and.child.holdinghands",
                  colors: [AppTheme.hex(0xD2691E), AppTheme.hex(0xFFCE54)],
                  keywords: ["少儿", "儿童", "亲子"], priority: 5)
    ]

    /// 一个分类只归属一个类型；按 priority 依次认领，避免「短剧」同时出现在「剧集」里。
    /// 预告/花絮/资讯这类非正片分类直接丢弃，否则「预告片」会被「片」字吸进电影里。
    static func kind(for typeName: String) -> MediaKind? {
        guard !typeName.isEmpty else { return nil }
        let excluded = ["预告", "花絮", "资讯", "公告", "头条"]
        if excluded.contains(where: { typeName.contains($0) }) { return nil }
        return displayOrder
            .sorted { $0.priority < $1.priority }
            .first { kind in kind.keywords.contains { typeName.contains($0) } }
    }

    static func kind(key: String) -> MediaKind? {
        displayOrder.first { $0.key == key }
    }
}

// MARK: - 圆形封面

/// 媒体类型圆钮的封面：类型色渐变打底，叠一张该类型的真实海报（模糊 + 染色），再压图标。
/// 海报缺失时只剩渐变 + 图标，观感与有海报时同一套语言，不会一半像图一半像按钮。
struct MediaTypeCover: View {
    var kind: MediaKind
    var posterURL: String?
    var isActive: Bool = false

    var body: some View {
        ZStack {
            LinearGradient(colors: kind.colors, startPoint: .topLeading, endPoint: .bottomTrailing)

            if let posterURL, !posterURL.isEmpty {
                PosterImage(urlString: posterURL, cornerRadius: 0)
                    .blur(radius: 2.5)
                    .opacity(0.62)
                kind.colors[0].opacity(0.32)
            }

            RadialGradient(colors: [.white.opacity(0.26), .clear],
                           center: UnitPoint(x: 0.28, y: 0.14),
                           startRadius: 0, endRadius: 48)

            LinearGradient(colors: [.clear, .black.opacity(0.30)],
                           startPoint: .center, endPoint: .bottom)

            Image(systemName: kind.symbol)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.38), radius: 5, y: 1)
        }
        .frame(width: 74, height: 74)
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(isActive ? AppTheme.accent : Color.white.opacity(0.16),
                                  lineWidth: isActive ? 2 : 0.8)
        }
        .overlay {
            if isActive {
                Circle()
                    .strokeBorder(AppTheme.accent.opacity(0.28), lineWidth: 5)
                    .padding(-3.5)
            }
        }
        .animation(.easeOut(duration: 0.18), value: isActive)
    }
}

// MARK: - 子分类选择

/// 一个类型下可能有多个源分类（电影 → 华语电影 / 外语电影 / 动作片…）。
/// 圆钮点下去先让人选具体分类，而不是偷偷替你选第一个。
struct MediaTypePickerSheet: View {
    var kind: MediaKind
    var classes: [TypeClass]
    var onPick: (TypeClass) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(classes) { item in
                        Button {
                            onPick(item)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                MediaTypeCover(kind: kind, posterURL: nil)
                                    .scaleEffect(0.52)
                                    .frame(width: 38, height: 38)
                                Text(item.typeName)
                                    .font(.system(size: AppTheme.fsSubtitle))
                                    .foregroundStyle(AppTheme.text)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(AppTheme.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("type-\(item.typeId)")
                        RowDivider()
                    }
                }
            }
            .background(AppTheme.background)
            .navigationTitle("\(kind.name) · 选择分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
