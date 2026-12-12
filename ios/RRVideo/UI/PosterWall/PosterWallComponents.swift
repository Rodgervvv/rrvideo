import SwiftUI

/// 海报墙共用组件：海报卡、评分角标、片单行、模式条、片单拼贴卡。
///
/// 所有卡片消费 `CatalogWork`，不依赖 `Movie`；海报走 `PosterStore` 的普通池
/// （目录海报通常是媒体站原图，无需升清），失败时自动换 `posterAlternates`。
struct CatalogPosterImage: View {
    @Environment(\.hdPosterEnabled) private var hdPosterEnabled
    var url: String
    var alts: [String] = []
    var cornerRadius: CGFloat = AppTheme.posterRadius

    @State private var failedIndex = 0

    private var candidates: [String] {
        ([url] + alts).filter { !$0.isEmpty }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AppTheme.surfaceRaised)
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
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                poster
                    .overlay(alignment: .topLeading) { rankBadge }
                    .overlay(alignment: .topTrailing) { ratingBadge }
                    .overlay(alignment: .bottomTrailing) { translatedBadge }
                Text(work.title)
                    .font(.system(size: AppTheme.fsBody, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    // 固定两行：1 行与 2 行标题的卡片高度一致，行内不会错位。
                    .lineLimit(2, reservesSpace: true)
                Text(work.metaLine.isEmpty ? " " : work.metaLine)
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            // 卡片级裁剪：任何子视图（含图片越界绘制与按压缩放）都不得超出卡片。
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.96))
        .accessibilityIdentifier("catalog-\(work.id)")
        .accessibilityLabel(accessibilityText)
    }

    // MARK: 海报

    @ViewBuilder
    private var poster: some View {
        Group {
            if let width {
                CatalogPosterImage(url: work.poster, alts: work.posterAlternates)
                    .frame(width: width, height: width * 1.5)
            } else {
                CatalogPosterImage(url: work.poster, alts: work.posterAlternates)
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

    @ViewBuilder
    private var translatedBadge: some View {
        if work.titleIsTranslated {
            Text("译")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(6)
        }
    }

    private var accessibilityText: String {
        var parts = [work.title]
        if let rating = work.rating, rating > 0 {
            parts.append("\(work.ratingSource) \(String(format: "%.1f", rating))")
        }
        if !work.metaLine.isEmpty { parts.append(work.metaLine) }
        return parts.joined(separator: "，")
    }
}

// MARK: - 片单拼贴卡

struct PlaylistMosaicCard: View {
    var playlist: CatalogPlaylist
    var works: [CatalogWork]
    var action: () -> Void

    private var posters: [String] {
        let list = playlist.mosaic.isEmpty
            ? works.compactMap { $0.poster.isEmpty ? nil : $0.poster }
            : playlist.mosaic
        return Array(list.prefix(3))
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(posters.enumerated()), id: \.offset) { _, poster in
                            CatalogPosterImage(url: poster, cornerRadius: 4)
                                .frame(width: (geo.size.width - 4) / 3)
                        }
                    }
                }
                .frame(height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(playlist.title)
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Text(playlist.subtitle)
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(1)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                    .fill(AppTheme.surface)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.97))
        .accessibilityIdentifier("playlist-\(playlist.id)")
    }
}

// MARK: - 片单行

struct CatalogRow: View {
    var playlist: CatalogPlaylist
    var works: [CatalogWork]
    var onSeeAll: () -> Void
    var onSelect: (CatalogWork) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: playlist.title, subtitle: playlist.subtitle,
                         trailing: "全部", action: onSeeAll)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                // ★纵向 .top：卡片在屏幕外/不同标题行数时，海报顶边也必须严格齐平。
                HStack(alignment: .top, spacing: 10) {
                    ForEach(works) { work in
                        CatalogPosterCard(work: work, width: 108) { onSelect(work) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

// MARK: - 模式条

struct ModeStrip<Item: Identifiable & Equatable>: View {
    var items: [Item]
    var title: (Item) -> String
    var selection: Item
    var onSelect: (Item) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    Button {
                        onSelect(item)
                    } label: {
                        Text(title(item))
                            .font(.system(size: AppTheme.fsSubtitle, weight: selection == item ? .semibold : .regular))
                            .foregroundStyle(selection == item ? AppTheme.accent : AppTheme.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(selection == item ? AppTheme.accentSoft : AppTheme.controlBackground)
                            )
                            .overlay(
                                Capsule().strokeBorder(selection == item ? AppTheme.accent.opacity(0.4) : .clear,
                                                       lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(PressScaleButtonStyle(scale: 0.92))
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// 简单字符串胶囊条。
struct StringChipStrip: View {
    var options: [String]
    var selection: String?
    var onSelect: (String?) -> Void
    var allowsAll: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if allowsAll {
                    chip("全部", selected: selection == nil) { onSelect(nil) }
                }
                ForEach(options, id: \.self) { option in
                    chip(option, selected: selection == option) { onSelect(option) }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: AppTheme.fsLabel, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? AppTheme.accent : AppTheme.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? AppTheme.accentSoft : AppTheme.controlBackground))
                .overlay(Capsule().strokeBorder(selected ? AppTheme.accent.opacity(0.4) : .clear, lineWidth: 0.5))
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.92))
    }
}
