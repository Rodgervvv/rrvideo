import SwiftUI

/// 海报墙共用组件：海报卡、评分角标、片单行、模式条、片单拼贴卡。
///
/// 所有卡片消费 `CatalogWork`，不依赖 `Movie`；海报走 `PosterStore` 的普通池
/// （目录海报通常是媒体站原图，无需升清），失败时自动换 `posterAlternates`。
struct CatalogPosterImage: View {
    @Environment(\.hdPosterEnabled) private var hdPosterEnabled
    var url: String
    var alts: [String] = []
    var fallbackTitle: String = ""
    var cornerRadius: CGFloat = AppTheme.posterRadius

    @State private var failedIndex = 0

    private var candidates: [String] {
        ([url] + alts).filter { !$0.isEmpty }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(colors: [AppTheme.surfaceRaised, AppTheme.surface],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            if !fallbackTitle.isEmpty {
                Text(fallbackTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(10)
            }
            if let candidate = candidates[safe: failedIndex] {
                SharedAsyncImage(url: candidate, hd: hdPosterEnabled,
                                 referer: Self.referer(for: candidate),
                                 onFailure: {
                                     if failedIndex + 1 < candidates.count {
                                         failedIndex += 1
                                     }
                                 })
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// TMDB 图床不需要 Referer；豆瓣图床必须有图床域名 Referer，否则 418。
    static func referer(for url: String) -> String {
        if url.contains("doubanio.com") {
            if let host = URL(string: url)?.host { return "https://\(host)/" }
        }
        return ""
    }
}

/// 极简异步图片：复用 `PosterStore`（内存 + 磁盘 LRU + 失败退避），不参与低清上报。
struct SharedAsyncImage: View {
    var url: String
    var hd: Bool = false
    var referer: String = ""
    var onFailure: () -> Void = {}
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    // ★必须裁：scaledToFill 按原始比例铺满，宽或高会画到 frame 之外。
                    //   上层若也不裁剪，就会盖到相邻的海报上（一周口碑榜实测过）。
                    .clipped()
                    .transition(.opacity)
            } else if !failed {
                ProgressView().tint(AppTheme.tertiary).scaleEffect(0.7)
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            guard !url.isEmpty else { failed = true; return }
            var loaded: UIImage?
            // 最多 3 次（1 次原始 + 2 次退避）；仍失败才换备选/报失败。
            for attempt in 0..<3 {
                guard !Task.isCancelled else { return }
                loaded = await PosterStore.shared.image(urlString: url, hd: hd, referer: referer)
                if loaded != nil { break }
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(300_000_000) * UInt64(attempt + 1))
                }
            }
            guard !Task.isCancelled else { return }
            if let loaded {
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            } else {
                failed = true
                onFailure()
            }
        }
    }
}

// MARK: - 海报卡

/// 目录海报卡。
///
/// ★布局纪律（2026-12-12 修「一周口碑榜海报重叠」）：
///   1. 海报**必须有确定尺寸**：固定宽度时 `frame(width:height:)`，网格里用 `aspectRatio` 但外层
///      已给出列宽；两种路径都 `.clipped()`。柔性尺寸会让不同海报按各自内容排版、撑出卡片边界。
///   2. 卡片自身再 `.clipped()` 一次 —— 图片、角标、按压动画都不得画到卡片外。
///   3. 标题占位固定两行（`lineLimit(2, reservesSpace: true)`），副标题为空也保留一行，
///      保证**同一行里所有卡片等高**；行容器用 `.top` 对齐，海报顶边严格齐平。
struct CatalogPosterCard: View {
    var work: CatalogWork
    /// 固定宽度；传 nil 时跟随网格列宽。
    var width: CGFloat? = 164
    var showRank: Bool = false
    /// 长按菜单：标记 / 取消「已看过」。传 nil 时不显示菜单（详情页等自有点击语义的地方）。
    var onToggleWatched: (() -> Void)? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            // ★间距 4pt：海报 → 标题 → 副标题三行贴紧。
            //   原来 6pt + 标题预留两行空位，在「标题只有一行」时会在海报下留出一大段空白，
            //   视觉上像标题和副标题被拉得很远（用户 2026-12-12 反馈）。
            VStack(alignment: .leading, spacing: 4) {
                poster
                    .overlay(alignment: .topLeading) { rankBadge }
                    .overlay(alignment: .topTrailing) { ratingBadge }
                    .overlay(alignment: .bottomLeading) { watchedBadge }
                Text(work.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(work.watched ? AppTheme.secondary : AppTheme.text)
                    .lineLimit(2)
                    .padding(.top, 2)
                if !work.metaLine.isEmpty {
                    Text(work.metaLine)
                        .font(.footnote)
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            // 卡片级裁剪：任何子视图（含图片越界绘制与按压缩放）都不得超出卡片。
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.96))
        .modifier(WatchedContextMenu(isWatched: work.watched, action: onToggleWatched))
        .accessibilityIdentifier("catalog-\(work.id)")
        .accessibilityLabel(accessibilityText)
    }

    // MARK: 海报

    @ViewBuilder
    private var poster: some View {
        Group {
            if let width {
                CatalogPosterImage(url: work.poster, alts: work.posterAlternates,
                                   fallbackTitle: work.title)
                    .frame(width: width, height: width * 1.5)
            } else {
                CatalogPosterImage(url: work.poster, alts: work.posterAlternates,
                                   fallbackTitle: work.title)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
            }
        }
        .clipped()
    }

    // MARK: 角标（overlay 不参与布局，不会改变海报尺寸）

    @ViewBuilder
    private var rankBadge: some View {
        if showRank, let rank = work.rank {
            Text("#\(rank)")
                .font(.system(size: AppTheme.fsBadge, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .padding(6)
        }
    }

    @ViewBuilder
    private var ratingBadge: some View {
        if let rating = work.rating, rating > 0 {
            Text(String(format: "%.1f", rating))
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(AppTheme.gold)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.62)))
                .padding(6)
                .accessibilityLabel("\(work.ratingSource) \(String(format: "%.1f", rating))")
        }
    }

    /// 已看过：海报左下角的小勾。★只做角标、不把海报压暗 ——
    /// 首页栏目是编辑榜单，压暗会让整行看起来像「全部失效」；
    /// 标题颜色略降一档表示状态。
    @ViewBuilder
    private var watchedBadge: some View {
        if work.watched {
            HStack(spacing: 3) {
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                Text("看过")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(AppTheme.onAccent)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(AppTheme.accent))
            .padding(6)
            .accessibilityLabel("已看过")
        }
    }

    private var accessibilityText: String {
        var parts = [work.title]
        if work.watched { parts.append("已看过") }
        if let rating = work.rating, rating > 0 {
            parts.append("\(work.ratingSource) \(String(format: "%.1f", rating))")
        }
        if !work.metaLine.isEmpty { parts.append(work.metaLine) }
        return parts.joined(separator: "，")
    }
}

/// 长按菜单：标记 / 取消「已看过」。
///
/// 单独抽成 `ViewModifier`，因为 `contextMenu` 只有在 `action` 非空时才该挂上 ——
/// 详情页、片单网格里有的地方点击语义不同，不能无条件接管长按。
private struct WatchedContextMenu: ViewModifier {
    var isWatched: Bool
    var action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.contextMenu {
                Button(action: action) {
                    Label(isWatched ? "取消已看过" : "标记已看过",
                          systemImage: isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                }
            }
        } else {
            content
        }
    }
}

// MARK: - 片单行

struct CatalogRow: View {
    var playlist: CatalogPlaylist
    var works: [CatalogWork]
    var onSeeAll: () -> Void
    var onSelect: (CatalogWork) -> Void
    /// 长按标记「已看过」。首页传入；片单详情页等不需要的地方留空。
    var onToggleWatched: ((CatalogWork) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: playlist.title, subtitle: playlist.subtitle,
                         trailing: "全部", actionIdentifier: "playlist-\(playlist.id)-all", action: onSeeAll)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                // ★纵向 .top：卡片在屏幕外/不同标题行数时，海报顶边也必须严格齐平。
                HStack(alignment: .top, spacing: 10) {
                    ForEach(works) { work in
                        CatalogPosterCard(
                            work: work, width: 108, showRank: playlist.group == .chart,
                            onToggleWatched: onToggleWatched.map { toggle in { toggle(work) } }
                        ) {
                            onSelect(work)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .compatScrollBounceBehaviorBasedOnSize()
        }
    }
}
