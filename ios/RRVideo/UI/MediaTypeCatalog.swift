import SwiftUI

// MARK: - 媒体类型

/// 媒体类型圆钮的「视觉身份」。
///
/// ★这一层只负责**长什么样**（配色、图标、归并关键词），**不再决定首页显示几个圆钮**。
///   首页那一排由 `MediaTypeEntry.build(from:)` 按**源站实际解析出来的分类**生成：
///   源站有「连续剧」就显示「连续剧」，没有「体育」就不显示体育。
///   历史版本在这里写死 8 个固定项，结果换一个源就满地「暂无内容」（实测无尽源
///   「电影 / 连续剧 / 综艺 / 动漫 / 体育」这几个父分类 total 全是 0，内容都在子分类里）。
struct MediaKind {
    let key: String
    /// 源站没有可用类名时的兜底名
    let name: String
    /// 源站可能使用的「大类名」，用于给圆钮取名（顺序即偏好）
    let aliases: [String]
    let symbol: String
    let colors: [Color]
    /// 归并关键词：源站子分类（动作片/国产剧/日韩动漫…）靠它认领到这一类
    let keywords: [String]
    /// 匹配优先级：越小越先认领。「短剧」必须排在「剧集」前面，否则永远被「剧」吃掉。
    let priority: Int

    var id: String { key }

    /// 展示顺序（与参考图一致：电影 → 电视剧 → 综艺 → 动漫 → 纪录片 → 短剧 → 体育 → 少儿 → 更多）
    static let displayOrder: [MediaKind] = [
        MediaKind(key: "movie", name: "电影", aliases: ["电影", "影片", "电影片"],
                  symbol: "film.stack",
                  colors: [AppTheme.hex(0xB3261E), AppTheme.hex(0xFF6A00)],
                  // 「片」必须带上：CMS 源大量按「动作片 / 喜剧片 / 科幻片 / 悬疑片」拆类，
                  // 只认「电影」会漏掉十几个最常见的分类。其余类型 priority 更小，先认领动画片/伦理片等。
                  keywords: ["电影", "影片", "片"], priority: 6),
        MediaKind(key: "series", name: "电视剧", aliases: ["电视剧", "连续剧", "剧集", "电视连续剧"],
                  symbol: "tv",
                  colors: [AppTheme.hex(0x2B3A8F), AppTheme.hex(0x3FA9C9)],
                  keywords: ["剧集", "电视剧", "连续剧", "剧"], priority: 7),
        MediaKind(key: "variety", name: "综艺", aliases: ["综艺", "综艺片", "综艺节目"],
                  symbol: "sparkles",
                  colors: [AppTheme.hex(0x8E1F8E), AppTheme.hex(0xFFB400)],
                  keywords: ["综艺", "真人秀", "脱口秀"], priority: 2),
        MediaKind(key: "anime", name: "动漫", aliases: ["动漫", "动画", "番剧"],
                  symbol: "flame.fill",
                  colors: [AppTheme.hex(0x4B2E83), AppTheme.hex(0xFF6FA5)],
                  keywords: ["动漫", "动画", "番剧"], priority: 3),
        MediaKind(key: "doc", name: "纪录片", aliases: ["纪录片", "记录片"],
                  symbol: "leaf.fill",
                  colors: [AppTheme.hex(0x0F4D45), AppTheme.hex(0x4FB286)],
                  keywords: ["纪录", "记录"], priority: 1),
        MediaKind(key: "short", name: "短剧", aliases: ["短剧", "微短剧"],
                  symbol: "bolt.horizontal.fill",
                  colors: [AppTheme.hex(0xB3123E), AppTheme.hex(0x6C3FA0)],
                  keywords: ["短剧", "微短剧"], priority: 0),
        MediaKind(key: "sport", name: "体育", aliases: ["体育", "体育赛事", "赛事"],
                  symbol: "sportscourt.fill",
                  colors: [AppTheme.hex(0x123A82), AppTheme.hex(0x00A8C6)],
                  keywords: ["体育", "赛事", "足球", "篮球"], priority: 4),
        MediaKind(key: "kids", name: "少儿", aliases: ["少儿", "儿童", "亲子"],
                  symbol: "figure.2.and.child.holdinghands",
                  colors: [AppTheme.hex(0xD2691E), AppTheme.hex(0xFFCE54)],
                  keywords: ["少儿", "儿童", "亲子"], priority: 5),
        MediaKind(key: "talk", name: "解说", aliases: ["影视解说", "解说", "影评"],
                  symbol: "text.bubble.fill",
                  colors: [AppTheme.hex(0x1F4859), AppTheme.hex(0x4AA3A2)],
                  keywords: ["解说"], priority: 8),
        // 兜底：源站里认不出语义的分类（演唱会 / 相声 / 两性课堂…）全归这里，
        // 保证「源站有的内容在首页一定点得到」，不会被静默丢掉。
        MediaKind(key: "more", name: "更多", aliases: ["更多", "其他", "其它"],
                  symbol: "square.grid.2x2.fill",
                  colors: [AppTheme.hex(0x3A3A46), AppTheme.hex(0x8A8A99)],
                  keywords: [], priority: 99)
    ]

    /// 一个分类只归属一个类型；按 priority 依次认领，避免「短剧」同时出现在「剧集」里。
    /// 预告/花絮/资讯这类非正片分类直接丢弃，否则「预告片」会被「片」字吸进电影里。
    static func kind(for typeName: String) -> MediaKind? {
        guard !typeName.isEmpty else { return nil }
        let excluded = ["预告", "花絮", "资讯", "公告", "头条", "专题"]
        if excluded.contains(where: { typeName.contains($0) }) { return nil }
        return displayOrder
            .filter { $0.key != "more" }
            .sorted { $0.priority < $1.priority }
            .first { kind in kind.keywords.contains { typeName.contains($0) } }
    }

    static func kind(key: String) -> MediaKind? {
        displayOrder.first { $0.key == key }
    }
}

// MARK: - 首页实际渲染的条目

/// 首页那一排圆钮的**一条**：视觉身份 + 源站自己的类名 + 归并到的源分类。
struct MediaTypeEntry: Identifiable {
    let kind: MediaKind
    /// 显示名：优先源站自己的顶层类名（「连续剧」就显示「连续剧」），没有才用兜底名。
    let name: String
    /// 该类型下源站的分类（点进去按这里筛选/再选一层）
    let classes: [TypeClass]

    var id: String { kind.key }

    /// 从源站分类表生成圆钮。
    ///
    /// - 只输出**源站真实存在**的类型，所以不同源看到的是不同的排（Emby 只有电影/剧集，
    ///   CMS 源可能多出短剧/体育/解说），这才是「按源站解析出来的类型」。
    /// - 认不出语义的分类进「更多」，不丢内容。
    /// - 分类表为空时（启动瞬间/接口失败）退回固定清单，避免首页突然空出一块。
    static func build(from classes: [TypeClass]) -> [MediaTypeEntry] {
        let usable = classes.filter { !$0.typeName.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !usable.isEmpty else { return fallback() }

        var groups: [String: [TypeClass]] = [:]
        var unclassified: [TypeClass] = []
        for item in usable {
            if let kind = MediaKind.kind(for: item.typeName) {
                groups[kind.key, default: []].append(item)
            } else {
                unclassified.append(item)
            }
        }
        if !unclassified.isEmpty {
            groups["more"] = unclassified
        }

        var result: [MediaTypeEntry] = []
        for kind in MediaKind.displayOrder {
            guard let list = groups[kind.key], !list.isEmpty else { continue }
            result.append(MediaTypeEntry(kind: kind, name: displayName(kind: kind, classes: list), classes: list))
        }
        return result.isEmpty ? fallback() : result
    }

    /// 取名规则：源站如果真的有一个叫「连续剧」的类，就用它；否则用 kind 的兜底名。
    /// 这样源站改叫法（电视剧 ↔ 连续剧 ↔ 剧集）时，首页跟着源走，不用改代码。
    private static func displayName(kind: MediaKind, classes: [TypeClass]) -> String {
        for alias in kind.aliases {
            if classes.contains(where: { $0.typeName == alias }) { return alias }
        }
        for alias in kind.aliases {
            if let hit = classes.first(where: { $0.typeName.contains(alias) }) { return hit.typeName }
        }
        return kind.name
    }

    private static func fallback() -> [MediaTypeEntry] {
        MediaKind.displayOrder.map { MediaTypeEntry(kind: $0, name: $0.name, classes: []) }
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
                // 海报要给足存在感：之前 0.62 透明度 + 2.5 模糊 + 两层染色，74pt 圆里
                // 糊成一团色块，根本看不出是张海报（用户反馈的观感来源之一）。
                // 现在只留极轻的模糊把源站压缩噪声抹平，主体清晰可见。
                PosterImage(urlString: posterURL, cornerRadius: 0)
                    .blur(radius: 0.6)
                    .opacity(0.96)
                LinearGradient(colors: [kind.colors[0].opacity(0.22), kind.colors[1].opacity(0.10)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }

            RadialGradient(colors: [.white.opacity(0.22), .clear],
                           center: UnitPoint(x: 0.28, y: 0.14),
                           startRadius: 0, endRadius: 48)

            LinearGradient(colors: [.clear, .black.opacity(0.34)],
                           startPoint: .center, endPoint: .bottom)

            Image(systemName: kind.symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.42), radius: 6, y: 1)
        }
        .frame(width: 74, height: 74)
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(isActive ? AppTheme.accent : Color.white.opacity(0.18),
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
    var title: String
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
            .navigationTitle("\(title) · 选择分类")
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
