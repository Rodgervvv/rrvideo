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
    /// 失败重试次数（标题卡是首屏主要视觉，弱网下一次失败就空着太难看）。
    @State private var retries = 0

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else if !failed {
                ProgressView().tint(AppTheme.tertiary).scaleEffect(0.7)
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            retries = 0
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

struct CatalogPosterCard: View {
    var work: CatalogWork
    /// 固定宽度；传 nil 时跟随网格列宽。
    var width: CGFloat? = 164
    var showRank: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    CatalogPosterImage(url: work.poster, alts: work.posterAlternates)
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    if showRank, let rank = work.rank {
                        Text("#\(rank)")
                            .font(.system(size: AppTheme.fsBadge, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                            .padding(6)
                    }
                    if work.titleIsTranslated {
                        Text("译")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .padding(6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                    if let rating = work.rating, rating > 0 {
                        HStack(spacing: 2) {
                            Text(String(format: "%.1f", rating))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(AppTheme.gold)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.62)))
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .accessibilityLabel("\(work.ratingSource) \(String(format: "%.1f", rating))")
                    }
                }
                Text(work.title)
                    .font(.system(size: AppTheme.fsBody, weight: .medium))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(2)
                if !work.metaLine.isEmpty {
                    Text(work.metaLine)
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.96))
        .accessibilityIdentifier("catalog-\(work.id)")
        .accessibilityLabel(work.title)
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
                HStack(spacing: 10) {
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
