import SwiftUI

// MARK: - 媒体类型（源分类的视觉皮肤）

/// 媒体类型的「视觉身份」：配色、图标、认领关键词。
///
/// ★这一层**只决定长什么样，不决定显示什么、更不决定归并**（2026-11-26 用户定稿）。
///   首页那一排由 `MediaTypeEntry.build(from:)` 直接取**源分类表的一级分类**生成：
///   源有「连续剧」就显示「连续剧」，源有「邵氏电影」就显示「邵氏电影」，源没有体育就不显示。
///   旧版本在这里写死 8 个固定语义桶、把源分类按关键词硬塞进去，等于用我们的猜测
///   覆盖源的分类结构 —— 「电影」这个桶下面可能混着电影解说，「更多」里塞着两性课堂，
///   点进去看到的内容和标题对不上。现在只把关键词拿来挑颜色和图标。
struct MediaKind {
    /// 视觉身份键（不是语义分类，不参与归并）
    let key: String
    let symbol: String
    let colors: [Color]
    /// 名字里带这些词的分类，借用这套配色/图标（仅影响外观）
    let keywords: [String]
    /// 越小越优先认领视觉身份
    let priority: Int

    var id: String { key }
}

extension MediaKind {
    /// 视觉目录。顺序 = 配色认领优先级（「短剧」必须排在「剧」之前，否则永远被剧集吃掉）。
    static let catalog: [MediaKind] = [
        MediaKind(key: "short", symbol: "bolt.horizontal.fill",
                  colors: [AppTheme.hex(0xB3123E), AppTheme.hex(0x6C3FA0)],
                  keywords: ["短剧", "微短剧"], priority: 0),
        MediaKind(key: "doc", symbol: "leaf.fill",
                  colors: [AppTheme.hex(0x0F4D45), AppTheme.hex(0x4FB286)],
                  keywords: ["纪录", "记录", "纪实"], priority: 1),
        MediaKind(key: "variety", symbol: "sparkles",
                  colors: [AppTheme.hex(0x8E1F8E), AppTheme.hex(0xFFB400)],
                  keywords: ["综艺", "真人秀", "脱口秀"], priority: 2),
        MediaKind(key: "anime", symbol: "flame.fill",
                  colors: [AppTheme.hex(0x4B2E83), AppTheme.hex(0xFF6FA5)],
                  keywords: ["动漫", "动画", "番剧"], priority: 3),
        MediaKind(key: "sport", symbol: "sportscourt.fill",
                  colors: [AppTheme.hex(0x123A82), AppTheme.hex(0x00A8C6)],
                  keywords: ["体育", "赛事", "足球", "篮球", "斯诺克"], priority: 4),
        MediaKind(key: "kids", symbol: "figure.2.and.child.holdinghands",
                  colors: [AppTheme.hex(0xD2691E), AppTheme.hex(0xFFCE54)],
                  keywords: ["少儿", "儿童", "亲子"], priority: 5),
        MediaKind(key: "movie", symbol: "film.stack",
                  colors: [AppTheme.hex(0xB3261E), AppTheme.hex(0xFF6A00)],
                  keywords: ["电影", "影片", "片"], priority: 6),
        MediaKind(key: "series", symbol: "tv",
                  colors: [AppTheme.hex(0x2B3A8F), AppTheme.hex(0x3FA9C9)],
                  keywords: ["电视剧", "连续剧", "剧集", "剧"], priority: 7),
        MediaKind(key: "talk", symbol: "text.bubble.fill",
                  colors: [AppTheme.hex(0x1F4859), AppTheme.hex(0x4AA3A2)],
                  keywords: ["解说", "影评", "课堂"], priority: 8)
    ]

    /// 认不出语义的分类用的备用配色（按名字稳定取色，同一个源每次进来颜色不变）。
    private static let palette: [[Color]] = [
        [AppTheme.hex(0x3A3A46), AppTheme.hex(0x8A8A99)],
        [AppTheme.hex(0x5B3A29), AppTheme.hex(0xB07D4F)],
        [AppTheme.hex(0x1E3A34), AppTheme.hex(0x46A08A)],
        [AppTheme.hex(0x2C2F6B), AppTheme.hex(0x6E7BD9)],
        [AppTheme.hex(0x6B2140), AppTheme.hex(0xD06088)],
        [AppTheme.hex(0x3C4A20), AppTheme.hex(0x93B35B)]
    ]

    static func visual(for name: String) -> MediaKind {
        let text = name.trimmingCharacters(in: .whitespaces)
        let ordered = catalog.sorted { $0.priority < $1.priority }
        if let hit = ordered.first(where: { kind in
            kind.keywords.contains { !text.isEmpty && text.contains($0) }
        }) {
            return hit
        }
        // 认不出：给一套稳定的备用色，不要所有陌生分类都长成同一个灰块
        let seed = text.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        let colors = palette[abs(seed) % palette.count]
        return MediaKind(key: "v-\(seed)", symbol: "square.grid.2x2.fill",
                         colors: colors, keywords: [], priority: 99)
    }
}

// MARK: - 首页实际渲染的条目

/// 首页那一排圆钮的**一条 = 源分类表里的一个一级分类**。
struct MediaTypeEntry: Identifiable {
    let typeId: String
    /// 显示名 = 源站自己的类名，原样展示
    let name: String
    /// 该一级分类下的子分类（只有类型/筛选用得上，首页不展示）
    let children: [TypeClass]
    let kind: MediaKind

    var id: String { typeId }

    /// 直接从源分类表生成：先恢复两级结构，再取一级分类。
    ///
    /// 分类表为空（启动瞬间 / 接口失败）时返回空数组 —— 首页这一块整体不渲染，
    /// 绝不退回写死清单：那会给出当前源根本没有的分类，点进去必然是空页。
    static func build(from classes: [TypeClass]) -> [MediaTypeEntry] {
        let normalized = ClassTree.normalized(classes)
        // Emby 的「最近添加」是首页 Feed 本身（typeId=latest），不是媒体类型
        return ClassTree.topLevel(normalized).filter { $0.typeId != "latest" }.map { item in
            MediaTypeEntry(typeId: item.typeId,
                           name: item.typeName,
                           children: ClassTree.children(of: item.typeId, in: normalized),
                           kind: MediaKind.visual(for: item.typeName))
        }
    }

    /// 圆钮封面：取当前 Feed 里属于该分类（含子分类）的第一张海报。
    func poster(in movies: [Movie]) -> String? {
        var ids = Set(children.map(\.typeId))
        ids.insert(typeId)
        return movies.first { movie in
            guard !movie.pic.isEmpty else { return false }
            if !movie.typeId.isEmpty, ids.contains(movie.typeId) { return true }
            // 少数源列表不带 typeId，只能用类名兜
            return !movie.typeName.isEmpty && movie.typeName == name
        }?.pic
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
                // 只留极轻的模糊把源站压缩噪声抹平，主体清晰可见。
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
