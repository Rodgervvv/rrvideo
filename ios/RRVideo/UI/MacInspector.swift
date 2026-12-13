import SwiftUI

#if os(macOS)

// MARK: - 检查器（≥1280pt 的三栏形态）
//
// 方案 §4.1：窗口 ≥1280pt 时「侧栏 + 内容 + 检查器」三栏，点海报就把详情回填到右侧，
// 不跳页；点击「打开完整详情」再推入整页。检查器自己持有一个 DetailModel，
// 点海报只 replace 输入，不重建视图。

@MainActor
final class MacInspectorModel: ObservableObject {
    @Published var movie: Movie?
    /// 当前窗口宽度是否够三栏（由壳层写入）。
    @Published var isEnabled = false
}

struct MacInspector: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var playback: PlaybackHost
    @StateObject private var model = DetailModel(movie: Movie())
    @State private var loadedID: String = ""

    var movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(AppTheme.divider)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppTheme.surface)
        .task(id: movie.id) {
            guard movie.id != loadedID else { return }
            loadedID = movie.id
            model.replace(movie: movie, site: store.site(for: movie.siteKey) ?? store.activeSite)
            await model.load(store: store)
        }
    }

    // MARK: 头部：海报 + 标题 + 评分 + 主按钮

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            PosterImage(urlString: model.movie.pic, movie: model.movie, hd: true)
                .frame(width: 96, height: 136)
            VStack(alignment: .leading, spacing: 6) {
                Text(model.movie.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(2)
                Text(model.movie.metaLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
                // ★空站（如自检占位）没有站点也没有片单：不显示加载态，直接说明无来源。
                if model.groups.isEmpty && !model.isLoading {
                    Text("没有可用来源")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.tertiary)
                } else if model.isLoading {
                    ProgressView().controlSize(.small).padding(.top, 2)
                } else if let error = model.errorText {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.red)
                        .lineLimit(3)
                } else {
                    playButton
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .overlay(alignment: .topTrailing) {
            Button {
                router.push(.detail(model.movie))
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 13))
                    .foregroundStyle(AppTheme.accent)
            }
            .buttonStyle(.plain)
            .help("打开完整详情")
            .padding(12)
        }
    }

    private var playButton: some View {
        Button {
            guard let request = model.makeRequest() else { return }
            store.recordOpen(movie: model.movie,
                             episodeIndex: model.episodeIndex,
                             episodeName: model.currentEpisode?.name ?? "")
            playback.start(request: request)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "play.fill").font(.system(size: 11))
                Text("播放").font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Capsule().fill(AppTheme.accent))
        }
        // macOS 用系统按钮样式（按下有原生高亮），而不是自定义缩放。
        .buttonStyle(.borderedProminent)
        .tint(AppTheme.accent)
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .disabled(model.groups.isEmpty)
        .opacity(model.groups.isEmpty ? 0.5 : 1)
    }

    // MARK: 来源与选集

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !model.groups.isEmpty {
                    Text("来源")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiary)
                    ForEach(Array(model.groups.enumerated()), id: \.offset) { index, group in
                        sourceRow(index: index, group: group)
                    }
                }
                if !model.similar.isEmpty {
                    Text("相似推荐")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(model.similar.prefix(6)) { item in
                            PosterCard(movie: item, width: 88) {
                                router.push(.detail(item))
                            }
                        }
                    }
                }
                if !model.movie.content.isEmpty {
                    Text("简介")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.top, 4)
                    Text(TitleMeta.cleanedSummary(model.movie.content))
                        .font(.system(size: 11.5))
                        .foregroundStyle(AppTheme.secondary)
                        .lineSpacing(3)
                        .lineLimit(6)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }

    private func sourceRow(index: Int, group: PlayGroup) -> some View {
        let isActive = index == model.groupIndex
        return Button {
            model.groupIndex = index
            model.episodeIndex = min(model.episodeIndex, max(0, group.episodes.count - 1))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(isActive ? AppTheme.accent : AppTheme.tertiary)
                Text(group.from)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Spacer()
                Text("\(group.episodes.count) 集")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? AppTheme.accentSoft : AppTheme.surfaceRaised)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#endif
