import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 全 App 统一的海报组件。
///
/// 移植自鸿蒙工程 `components/PosterImage.ets`（2026-11-25），保留那些**用真机问题换来的**行为：
///  1. **加载完成渐显**：未完成时占位可见，完成后 0.2s 淡入，不会「啪」地闪一下；
///  2. **延迟 400ms 才起扫光**：磁盘缓存命中（<400ms）根本不播动画，避免每次滚动都闪一道白光；
///  3. **失败退避重试 2 次**：图床抖一下很常见，重试 URL 带 `_r=n` 绕开「负缓存」；
///  4. **重试仍失败 → 换 `alts` 里的其它源海报**（聚合首页同一部剧有多个源，一个图床挂了换另一个）；
///  5. **低清判定 + `onLowRes` 上报**：首屏大图发现源图小于实际绘制像素时上报，由封面链去补高清；
///  6. **`onLoadedSize` 上报原始像素**：横图（w > h）进竖屏 Hero 时切「模糊衬底 + Contain」，
///     否则 Cover 会把它放大到糊；
///  7. **hero 模式**：占位用深色媒体底色 + 极淡呼吸，不播扫光、失败也不显示灰图标
///     （全屏大图上放一个「图片缺失」图标很难看）。
///
/// ★不要把 `image` 的显隐绑到「是否加载完」以外的逻辑上：SwiftUI 里 `.task(id:)` 触发重载时
///   旧图会被清空，若同时把透明度写死成 0，就会出现「名字对、海报空」。
/// 设置页「高清海报」开关。`PosterImage` 里的 `hd` 只是“此地适合高清”的意图，
/// 最终是否走 1200px 池还要与用户开关相与，否则设置开关拨了也没有任何效果。
struct HdPosterEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var hdPosterEnabled: Bool {
        get { self[HdPosterEnabledKey.self] }
        set { self[HdPosterEnabledKey.self] = newValue }
    }
}

struct PosterImage: View {
    @Environment(\.hdPosterEnabled) private var hdPosterEnabled
    @Environment(\.displayScale) private var displayScale

    var urlString: String
    /// 可选影片上下文：加载到非竖屏图时用它向 CoverApi 找一张竖屏高清替换。
    var movie: Movie? = nil
    var cornerRadius: CGFloat = AppTheme.posterRadius
    /// 取高清池（1200px 降采样）而不是普通池（640px）
    var hd: Bool = false
    /// 列表小图（搜索/历史 48–64pt）：走 320px 缩略图池，减少解码与内存。
    var thumbnail: Bool = false
    var contentMode: ContentMode = .fill
    /// 全屏 / Hero 大图模式
    var heroMode: Bool = false
    /// 备选海报（其它源的同一部剧），按顺序尝试，最多 3 个
    var alts: [String] = []
    /// 是否上报「这张图偏小、放大后发虚」（只有首屏大图需要，网格卡片开了纯属浪费）
    var reportLowRes: Bool = false
    var onLowRes: (String) -> Void = { _ in }
    /// 加载完成回调：逻辑地址 + 原始像素尺寸（px 以内的点尺寸，配合 scale 计算）
    var onLoadedSize: (String, CGFloat, CGFloat) -> Void = { _, _, _ in }

    @State private var image: PlatformImage?
    @State private var failed = false
    @State private var loadedURL: String = ""
    @State private var portraitURL: String?
    @State private var portraitTask: Task<Void, Never>?
    @State private var sweep = false
    @State private var sweepX: CGFloat = -80

    /// 调用点意图与用户开关同时为真才取高清池。
    private var useHD: Bool { hd && hdPosterEnabled }
    private var useThumb: Bool { thumbnail && !useHD }

    /// 自动替换成竖屏高清后的地址；没有时仍用调用方给的 urlString。
    private var effectiveURL: String { portraitURL ?? urlString }

    /// 全屏大图上，横图（16:9 之类的剧照）用 Cover 会被夸张放大 → 切模糊衬底 + 完整呈现
    private var isLandscapeShot: Bool {
        guard let image, image.size.height > 1 else { return false }
        return image.size.width / image.size.height > 1.12
    }

    /// 低清判定：源像素 / 实际绘制像素。
    /// Cover 的放大倍率是 max(cw/w, ch/h)，实际像素比就是它的倒数取 min；Contain 反之取 max。
    /// 判定输入不可用时一律不算低清 —— 误判会导致本来清晰的图被反复请求高清。
    private func isLowRes(_ img: PlatformImage, drawn: CGSize) -> Bool {
        guard drawn.width > 1, drawn.height > 1 else { return false }
        // ★必须比「屏幕物理像素」而不是「点」：`geo.size` 是 pt，`UIImage.size` 对远程图
        //   基本等于像素；3x 机上一张 640px 的图铺 440pt 时，按 pt 算 640/440=1.45 会误判清晰，
        //   实际 640/(440×3)=0.48 已经发虚。旧实现正是踩了这个单位差，
        //   只有 270px 左右的小图才会触发升清（用户反馈「高清化好像没生效」）。
        let pixels = platformImagePixelSize(img)
        let pixelWidth = pixels.width
        let pixelHeight = pixels.height
        guard pixelWidth > 0, pixelHeight > 0 else { return false }
        let scale = max(1, displayScale)
        let sx = pixelWidth / (drawn.width * scale)
        let sy = pixelHeight / (drawn.height * scale)
        let ratio = contentMode == .fit ? max(sx, sy) : min(sx, sy)
        return ratio < 0.62
    }

    /// 竖版海报顶部对齐：`fill` 之后图比容器高，居中裁是上下各切一半，
    /// 这里把图整体下移「溢出高度的一半」，让图的**上边缘**贴住容器上边缘。
    /// 返回值只用于 `.offset(y:)`，不参与布局（不会把外层 ZStack 撑大）。
    private func topAlignedOffset(_ img: PlatformImage, drawn: CGSize) -> CGFloat {
        guard img.size.width > 1, img.size.height > 1, drawn.width > 1, drawn.height > 1 else { return 0 }
        let filledHeight = drawn.width * (img.size.height / img.size.width)
        return max(0, (filledHeight - drawn.height) / 2)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background

                if let image {
                    if heroMode && isLandscapeShot {
                        // 模糊衬底 + Contain：横图在竖屏里完整呈现，两侧用自身的模糊放大填满
                        Image(platformImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 26)
                            .overlay(Color.black.opacity(0.24))
                            .clipped()
                        Image(platformImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else if heroMode {
                        // ★竖版海报进 Hero：**顶部对齐**裁切，不再居中裁（2026-11-26 用户反馈
                        //   「海报要整体往下挪，高度上尽量显示完整」）。
                        //   fill 默认居中 → 上下各切约 84pt（440pt 宽容器放 2:3 竖图要 660pt），
                        //   人物头部经常被切掉一截，看起来像整张图往上跑了。
                        //   顶部对齐后裁切全部集中在底部，而底部正好被 Hero 那段压黑渐变盖住
                        //   （38% 起压黑、88% 已接近全黑）→ 可见区域等于完整海报。
                        //   offset 必须自己算：`.frame(alignment: .top)` 在子视图超出 frame 时不生效。
                        Image(platformImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .offset(y: topAlignedOffset(image, drawn: geo.size))
                    } else {
                        Image(platformImage: image)
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    }
                } else if failed {
                    if !heroMode {
                        Image(systemName: "photo")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(AppTheme.tertiary)
                    }
                } else if sweep && !heroMode {
                    // 扫光条：合成器位移，不触发布局
                    LinearGradient(colors: [.clear, .white.opacity(0.24), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 62)
                        .offset(x: sweepX)
                        .onAppear {
                            sweepX = -80
                            withAnimation(.linear(duration: 1.45).repeatForever(autoreverses: true)) {
                                sweepX = geo.size.width + 80
                            }
                        }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay {
                // 加载中：极淡的呼吸（大图上比扫光条体面得多）
                if heroMode && image == nil && !failed {
                    Color.black.opacity(0.18)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.22), value: image != nil)
            .task(id: taskID(geo.size)) {
                await load(drawn: geo.size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    @ViewBuilder
    private var background: some View {
        if heroMode {
            Color(red: 0.08, green: 0.08, blue: 0.10)
        } else {
            AppTheme.skeleton
        }
    }

    private func taskID(_ size: CGSize) -> String {
        "\(effectiveURL)|\(useHD)|\(useThumb)|\(heroMode)|\(Int(size.width))x\(Int(size.height))|\(alts.first ?? "")"
    }

    private func load(drawn: CGSize) async {
        // 内存命中直接上屏，不播任何占位动画
        if let cached = PosterStore.shared.memoryImage(effectiveURL, hd: useHD, thumb: useThumb) {
            image = cached
            loadedURL = effectiveURL
            failed = false
            announce(cached, url: effectiveURL, drawn: drawn)
            return
        }

        image = nil
        failed = false
        sweep = false

        // 400ms 后才起扫光：缓存图秒开时根本看不到动画
        let sweepTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { sweep = true }
        }
        defer { sweepTask.cancel() }

        var candidates: [String] = []
        if !effectiveURL.isEmpty { candidates.append(effectiveURL) }
        for alt in alts.prefix(3) where !alt.isEmpty && !candidates.contains(alt) {
            candidates.append(alt)
        }

        for base in candidates {
            for attempt in 0...2 {
                let target = attempt == 0 ? base : appendRetry(base, attempt)
                if let loaded = await PosterStore.shared.image(urlString: target,
                                                              hd: useHD, thumb: useThumb) {
                    guard !Task.isCancelled else { return }
                    sweep = false
                    image = loaded
                    loadedURL = base
                    announce(loaded, url: base, drawn: drawn)
                    return
                }
                guard !Task.isCancelled else { return }
                if attempt < 2 {
                    // 退避 500ms / 1000ms
                    try? await Task.sleep(nanoseconds: UInt64(500_000_000 * (attempt + 1)))
                }
            }
        }

        guard !Task.isCancelled else { return }
        sweep = false
        failed = true
    }

    private func announce(_ img: PlatformImage, url: String, drawn: CGSize) {
        onLoadedSize(url, img.size.width, img.size.height)
        if reportLowRes, isLowRes(img, drawn: drawn) {
            onLowRes(url)
        }
        // 所有海报位置统一：非竖屏图自动向 CoverApi 找一张竖屏版本再替换。
        // 列表小图（64pt 搜索行/历史行）不跑这条链：完整封面链要打豆瓣/百科/TVmaze，
        // 为 64×90 的缩略图做这些请求不划算，也会拖慢搜索/滚动。
        // 112pt 的网格卡仍保留自动换竖版封面。
        if drawn.width >= 100 {
            promotePortraitIfNeeded(img)
        }
    }

    private func promotePortraitIfNeeded(_ img: PlatformImage) {
        guard let movie, portraitURL == nil, portraitTask == nil else { return }
        guard img.size.width > 1, img.size.height > 1,
              img.size.width > img.size.height * 1.05 else { return }
        portraitTask = Task {
            defer { portraitTask = nil }
            if let hit = CoverApi.cached(siteKey: movie.siteKey, vodId: movie.vodId) {
                if !Task.isCancelled { portraitURL = hit.url }
                return
            }
            var tried = Set<String>()
            for _ in 0..<5 {
                guard !Task.isCancelled else { return }
                guard let candidate = await CoverApi.next(movie, tried: &tried) else { return }
                let resolved = await CoverApi.materialize(movie, candidate,
                                                          requirePortrait: true,
                                                          minWidth: 300)
                guard !Task.isCancelled else { return }
                if !resolved.isEmpty {
                    portraitURL = resolved
                    return
                }
            }
        }
    }

    /// 加查询参数强制走一次新请求（这些图床不校验查询参数）。
    private func appendRetry(_ url: String, _ n: Int) -> String {
        let sep = url.contains("?") ? "&" : "?"
        return "\(url)\(sep)_r=\(n)"
    }
}
