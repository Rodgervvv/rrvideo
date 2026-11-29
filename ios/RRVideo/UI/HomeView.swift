import SwiftUI

// MARK: - 首页

/// 结构：沉浸 Hero → 继续观看 → 媒体类型 → 最新影视。
///
/// 顶部不再有任何悬浮控件：搜索与「我的」是系统 TabView 的两个页签，片源胶囊浮在 Hero 左上角。
/// 所以这里没有顶栏、没有滚动渐变的玻璃条；Hero 顶部让出 28pt，再从上往下淡入。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var dialogs: DialogCenter
    @EnvironmentObject private var playback: PlaybackHost
    @StateObject private var model = HomeFeedModel()

    @State private var heroIndex = 0
    @State private var heroTimer: Timer?
    @State private var heroMeta: MetaBundle?
    /// 当前 Hero 的多平台评分（豆瓣/IMDb/烂番茄/Trakt），与详情页同一套 `RatingsApi`。
    @State private var heroRatings: RatingsInfo?
    /// 本次会话的评分内存缓存：来回轮播不重复请求。
    @State private var heroRatingsCache: [String: RatingsInfo] = [:]
    /// 评分在途任务。**不随 heroIndex 取消**：评分查询要 9–14 秒，
    /// 而轮播 5 秒就换一张；若跟着 heroKey 取消，永远查不完、也写不进缓存。
    @State private var heroRatingsTasks: [String: Task<Void, Never>] = [:]
    @State private var resolvingHistoryID: String?
    @State private var showSourceSheet = false
    /// Hero 升清后的高清封面：**按影片 id 逐张记**（对齐鸿蒙 `heroCover` map）。
    /// 旧实现只有一组单变量，轮播换页会互相覆盖，「划走再划回来又变糊」。
    @State private var heroCovers: [String: String] = [:]
    /// 每张图自己的在途任务；取消后允许重新发起（旧实现取消后 id 卡住，本次会话不再重试）。
    @State private var heroCoverTasks: [String: Task<Void, Never>] = [:]
    /// 主动预取预算（当前页 + 前后各一张，每次进首页/换片单 3 张）。
    @State private var heroUpgradeBudget = 3

    private var site: Site? { store.activeSite }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AppTheme.background.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        heroSection(width: geo.size.width)
                        // ★顺序必须是「Hero → 过渡带 → 指示器 → 继续观看 → 媒体类型」：
                        //   过渡带是纯黑单调衰减到透明，它自己占一段固定高度，
                        //   放在继续观看**之后**会把那一整段黑色压到卡片下方，看起来像一条黑带。
                        heroFadeBand
                        // ★指示器必须放在过渡带**之后**、媒体类型**之前**（2026-11-26 用户反馈
                        //   「定位条与媒体类型之间有很大间隙」）。它原来在 Hero 图内部、距图底 22pt，
                        //   而图上还压着 88pt 的纯占位渐变带 → dots 到「媒体类型」实打实隔了 112pt 空白。
                        //   Hero 从 560 收到 482 后这段露进首屏，就成了一条肉眼可见的空档。
                        heroDotsRow
                        continueWatching
                        mediaTypeSection
                        contentSection
                    }
                }
                .refreshable {
                    if let site {
                        await model.refresh(site: site, allSites: store.playableSites)
                    }
                }
                .ignoresSafeArea(edges: .top)
            }
            .onAppear {
                startHeroTimer()
                heroUpgradeBudget = 3
                seedHeroCovers()
                enqueueVisibleHeroCovers()
            }
            .onDisappear {
                heroTimer?.invalidate()
                heroTimer = nil
                heroCoverTasks.values.forEach { $0.cancel() }
                heroCoverTasks.removeAll()
            }
            // 片单换代（含评分缓存到齐后的重排）都回到第一张；只比 count 会漏掉
            // 「数量没变、顺序变了」的情况，导致指示器/标题和当前海报对不上。
            .onChange(of: model.heroMovies.map(\.id)) { _, _ in
                heroIndex = 0
                heroUpgradeBudget = 3
                seedHeroCovers()
                enqueueVisibleHeroCovers()
            }
            // 切到新一张（自动轮播或手动滑）：先补缓存，再把当前/邻位插队。
            .onChange(of: heroIndex) { _, _ in
                seedHeroCovers()
                enqueueVisibleHeroCovers()
            }
            .task(id: "\(site?.key ?? "none")|\(store.settings.aggregateEnabled)") {
                guard let site else { return }
                heroIndex = 0
                await model.start(site: site, allSites: store.playableSites,
                                  aggregate: store.settings.aggregateEnabled)
                // 首屏数据到位后立即吃一轮缓存 + 预取，别等低清上报。
                seedHeroCovers()
                enqueueVisibleHeroCovers()
            }
            .task(id: heroKey) {
                guard let movie = model.heroMovies[safe: heroIndex] else {
                    heroMeta = nil
                    heroRatings = nil
                    return
                }
                // ★豆瓣仍然只用**只读缓存**，不在首页发起豆瓣匹配。
                //   轮播每 5 秒换一张，十几张全去查 → 匿名配额十几秒内被打满
                //   （宿主机实测连打 6 次就返回 `[]`），详情页的豆瓣分就跟着一起消失。
                //   鸿蒙版同样是这个分工：首页 `cachedOnly` / 详情页才真匹配。
                let cachedMeta = await MetaService.shared.cached(movie)
                guard !Task.isCancelled else { return }
                heroMeta = cachedMeta

                // 首屏评分行：豆瓣用上面的缓存，IMDb/烂番茄/Trakt 走 RatingsApi 的 7 天缓存。
                // 已经有内存/磁盘结果时立即出；没有才发一次网络，每张片只查一次。
                // 只有内存里有才立即显示；没有就启动一个**不随轮播取消**的后台任务。
                if let cached = heroRatingsCache[movie.id] {
                    heroRatings = cached
                } else {
                    heroRatings = nil
                    startHeroRatingsFetch(movie: movie, meta: cachedMeta)
                }
            }
        }
        .background(AppTheme.background)
        // 首页片源入口交给系统导航栏（固定屏幕位置，转场时由系统刷新）。
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                sourceToolbarButton
            }
        }
        .sheet(isPresented: $showSourceSheet) {
            SourcePickerSheet()
        }
    }

    private var sourceToolbarButton: some View {
        Button {
            if store.playableSites.isEmpty {
                router.push(.configs)
            } else {
                showSourceSheet = true
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(site == nil ? AppTheme.tertiary : AppTheme.green)
                    .frame(width: 6, height: 6)
                Text(sourceToolbarTitle)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(AppTheme.glassText)
        }
        .accessibilityLabel("选择片源")
    }

    /// 顶栏片源按钮文案：单源显示当前源；聚合模式显示「全源聚合」。
    private var sourceToolbarTitle: String {
        let name = model.aggregate ? "全源聚合" : (site?.presentableName ?? "选择片源")
        return name.count > 10 ? String(name.prefix(10)) + "…" : name
    }

    // MARK: Hero

    private var heroKey: String {
        "\(heroIndex)|\(model.heroMovies[safe: heroIndex]?.id ?? "")"
    }

    private var heroMovie: Movie? { model.heroMovies[safe: heroIndex] }

    private var heroRating: Double {
        guard let heroMeta, let douban = heroMeta.douban, douban.rating > 0 else { return 0 }
        return douban.rating
    }

    private func heroSection(width: CGFloat) -> some View {
        // ★2026-11-26 二次调整（用户反馈「海报要整体往下挪，高度上尽量显示完整」）：
        //   1.32 倍/560 会把「媒体类型」顶到 76%（用户此前抱怨过），1.12 倍又让竖版海报
        //   上下各被裁掉一大截。取 1.22 倍、上限 530：430pt 宽的机器上是 525pt，
        //   配合 PosterImage 的**顶部对齐裁切**（裁切全落在底部压黑区），观感接近完整海报，
        //   同时「媒体类型」仍留在屏高约 63% 处，首屏能露出海报网格。
        //   不要再往上加到 1.3+：那就回到「首屏只有一张大图」的老问题。
        let height = min(530, max(360, width * 1.22))
        // ★2026-11-26 用户反馈「海报位置还是偏上」：整块往下让 28pt，上方留出的空隙
        //   就是页面背景（纯黑）；再给海报本身加一层顶部 alpha 遮罩，让图从黑里淡入，
        //   而不是在状态栏下直接切出一条图片硬边。
        let topShift: CGFloat = 28
        // ★统一夜间模式（2026-11-26）：顶部蒙层固定压黑，不再按 colorScheme 切白蒙层。
        let topTint: Color = .black
        let topAlpha: Double = 0.30

        return ZStack(alignment: .bottom) {
            Group {
                if model.heroMovies.isEmpty {
                    heroPlaceholder(height: height)
                } else {
                    TabView(selection: $heroIndex) {
                        ForEach(Array(model.heroMovies.enumerated()), id: \.element.id) { index, movie in
                            heroPage(movie: movie, width: width, height: height)
                                .tag(index)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .frame(width: width, height: height)
                }
            }
            // 顶部过渡遮罩：图片承担的是「从纯黑淡入」这一段，遮的是图而不是页面，
            // 所以滚动时它跟图一起走，不会在页面上留一条固定的黑带。
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.22), location: 0.06),
                    .init(color: .black.opacity(0.62), location: 0.16),
                    .init(color: .black, location: 0.30)
                ], startPoint: .top, endPoint: .bottom)
            )
            .padding(.top, topShift)

            // 海报 → 页面背景的过渡，分两段：
            //   ① 这一段只把海报底部压到**纯黑**（给信息层白字垫底，也把源站水印压掉）；
            //   ② 出图之后的 `heroFadeBand` 再从纯黑化进页面背景（背景也是纯黑），现在收到 28pt。
            // 为什么不在一段渐变里收成背景色：那样过渡只能挤在最后几个百分点里，
            //   看起来就是一道硬边（2026-11-25 用户反馈「渐变特别矮、很丑」）。
            LinearGradient(stops: [
                .init(color: topTint.opacity(topAlpha), location: 0),
                .init(color: topTint.opacity(topAlpha * 0.30), location: 0.10),
                .init(color: .clear, location: 0.24),
                // ★2026-11-26：压黑起点从 0.44 提前到 0.38（配合图外过渡带收短到 28pt）。
                //   图内的渐变不占额外高度，把它拉长是"免费"的加长渐变；
                //   图外那段是纯占位，越长越像一段空档（用户反馈"上移后中间空了一大块"）。
                .init(color: .clear, location: 0.38),
                .init(color: .black.opacity(0.30), location: 0.56),
                .init(color: .black.opacity(0.72), location: 0.76),
                .init(color: .black.opacity(0.92), location: 0.88),
                .init(color: .black.opacity(0.985), location: 0.95),
                .init(color: .black, location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)

            // 文字背后的柔光：把信息区托暗，边缘完全虚化，不会在页面上留一条黑带。
            if heroMovie != nil {
                Ellipse()
                    .fill(RadialGradient(
                        colors: [.black.opacity(0.42), .black.opacity(0.18), .clear],
                        center: .center, startRadius: 8, endRadius: width * 0.72))
                    // ★用 scaleEffect 而不是把 frame 撑到 1.25 倍：ZStack 会按最宽的子视图算宽度，
                    //   一旦这里超宽，信息层的文字会被带着一起超出屏幕、左右各切掉一截。
                    .frame(width: width, height: height * 0.52)
                    .scaleEffect(x: 1.3, y: 1.0)
                    .blur(radius: 26)
                    .offset(y: -height * 0.10)
                    .allowsHitTesting(false)
            }

            if let movie = heroMovie {
                heroInfo(movie, height: height)
            }
        }
        .frame(width: width, height: height + topShift)
        .clipped()
    }

    /// 信息层居中：片名 → 评分 / 年份 / 类型 → 三行简介 → 豆瓣徽标 → 指示器。
    /// 与参考图一致，不放「立即播放 / 详情」按钮，整张图点进详情。
    private func heroInfo(_ movie: Movie, height: CGFloat) -> some View {
        VStack(spacing: 7) {
            Text(movie.name)
                .font(.system(size: AppTheme.fsHero, weight: .heavy))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 2)
                // 供 UI 测试核对「横滑真的换了一部片」（见 HomeFlowUITests.testHeroSwipe）
                .accessibilityIdentifier("hero-title")

            if !heroMetaItems(movie).isEmpty || heroRating > 0 {
                HStack(spacing: 6) {
                    if heroRating > 0 {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(AppTheme.gold)
                        Text(String(format: "%.1f", heroRating))
                            .font(.system(size: AppTheme.fsLabel, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Text("·").foregroundStyle(.white.opacity(0.35))
                    }
                    Text(heroMetaItems(movie).joined(separator: " · "))
                        .font(.system(size: AppTheme.fsLabel, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }

            if !heroSummary(movie).isEmpty {
                Text(heroSummary(movie))
                    .font(.system(size: AppTheme.fsCaption + 0.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .lineSpacing(3)
                    .padding(.horizontal, 4)
            }

            if let ratings = heroRatings, ratings.hasAny() {
                heroRatingsRow(ratings).padding(.top, 2)
            } else if heroRating > 0 {
                // 评分还在路上时先用豆瓣缓存兜底，避免这一块突然空一截。
                doubanBadge(heroRating).padding(.top, 2)
            }
            // ★指示器不在这里（2026-11-26 移出）：它现在由 `heroDotsRow` 画在过渡带收尾处。
            //   留在图内的话，图底 22pt 留白 + 图外 88pt 渐变带 = 112pt 空档，浅色背景上很明显。
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .bottom)
        // ★这一层必须**不参与命中测试**（2026-11-26 用户反馈「整个海报墙无法滑动」）。
        //   它虽然只是底部一段文字，但 `.frame(height: height)` + `contentShape` 会把整块 Hero
        //   都变成可点击区域，压在 TabView 上面 → 横滑手势被这层截走，轮播再也划不动。
        //   点击进详情由 `heroPage` 自己的 onTapGesture 负责，这里不需要再挂一次。
        .allowsHitTesting(false)
    }

    /// Hero 的多平台评分行：豆瓣用文字徽标，IMDb / 烂番茄 / Trakt 用图标小药丸。
    /// 与详情页 `titleBlock` 同一套组件；全空时调用方不渲染，不占位。
    private func heroRatingsRow(_ ratings: RatingsInfo) -> some View {
        HStack(spacing: 5) {
            if !ratings.douban.isEmpty {
                RatingBadge(label: "豆瓣", value: ratings.douban, tint: AppTheme.green)
            }
            if !ratings.imdb.isEmpty {
                RatingChip(brand: .imdb, value: ratings.imdb)
            }
            if !ratings.rtCritics.isEmpty {
                RatingChip(brand: .rtCritics, value: ratings.rtCritics)
            }
            if !ratings.rtAudience.isEmpty {
                RatingChip(brand: .rtAudience, value: ratings.rtAudience)
            }
            if !ratings.trakt.isEmpty {
                RatingChip(brand: .trakt, value: ratings.trakt)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    private func doubanBadge(_ rating: Double) -> some View {
        HStack(spacing: 5) {
            Text("豆瓣")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(red: 0.02, green: 0.52, blue: 0.22))
                )
            Text(String(format: "%.1f", rating))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.95))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(.white.opacity(0.14)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
    }

    private func heroPage(movie: Movie, width: CGFloat, height: CGFloat) -> some View {
        let cover = heroCovers[movie.id] ?? ""
        let useHD = !cover.isEmpty
        return ZStack {
            PosterImage(urlString: useHD ? cover : movie.pic, movie: movie,
                        cornerRadius: 0,
                        hd: true,
                        heroMode: true,
                        reportLowRes: true,
                        onLowRes: { _ in promoteHero(movie) })
                .frame(width: width, height: height)
            // ★顶部压黑已上移到 `heroSection` 的 mask + 公共渐变：
            //   在这里再压一次会和它叠成一条深色带（多页轮播各画一遍还会不均匀）。
        }
        .frame(width: width, height: height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { router.push(.detail(movie)) }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(heroAccessibilityText(movie))
        .accessibilityHint("双击查看详情")
    }

    /// 读屏：片名 + 评分/年份/类型 + 简介摘要，不把整段简介念完。
    private func heroAccessibilityText(_ movie: Movie) -> String {
        var parts = [movie.name]
        if heroRating > 0 { parts.append(String(format: "评分 %.1f", heroRating)) }
        let meta = heroMetaItems(movie).joined(separator: "，")
        if !meta.isEmpty { parts.append(meta) }
        let summary = heroSummary(movie)
        if !summary.isEmpty { parts.append(String(summary.prefix(80))) }
        return parts.joined(separator: "，")
    }

    /// 启动当前 Hero 的评分查询。任务按影片 id 去重、不随 heroIndex 取消：
    /// `RatingsApi` 要访问 IMDb/烂番茄/Trakt，单次 9–14 秒，而 Hero 5 秒换一张；
    /// 旧写法直接挂在 `.task(id: heroKey)` 上，轮播一换就取消，永远刷不出非豆瓣评分。
    private func startHeroRatingsFetch(movie: Movie, meta: MetaBundle?) {
        guard heroRatingsCache[movie.id] == nil, heroRatingsTasks[movie.id] == nil else { return }
        heroRatingsTasks[movie.id] = Task {
            let info = await RatingsApi.lookup(movie, douban: meta?.douban,
                                               traktClientId: store.settings.traktClientId)
            guard !Task.isCancelled else { return }
            heroRatingsCache[movie.id] = info
            heroRatingsTasks[movie.id] = nil
            if heroMovie?.id == movie.id {
                heroRatings = info
            }
        }
    }

    /// 把 `cover_v1|` 里已解析过的高清 URL **同步**灌进 map（零网络）。
    /// 这是「打开 App 就是高清」的关键：上次会话解析成功并落盘后，本次首帧直接命中本地文件。
    private func seedHeroCovers() {
        guard !model.heroMovies.isEmpty else { return }
        var next = heroCovers
        for movie in model.heroMovies where next[movie.id] == nil {
            if let hit = CoverApi.cached(siteKey: movie.siteKey, vodId: movie.vodId) {
                next[movie.id] = hit.url
            }
        }
        if next != heroCovers { heroCovers = next }
    }

    /// 主动预取：当前页 + 前后各一张（与鸿蒙 `enqueueVisibleCovers` 对齐）。
    /// 只消耗预算，不等 `PosterImage` 报低清 —— 低清上报仍会单独触发一次。
    private func enqueueVisibleHeroCovers() {
        guard !model.heroMovies.isEmpty else { return }
        for index in [heroIndex, heroIndex + 1, heroIndex - 1] {
            guard index >= 0, index < model.heroMovies.count else { continue }
            let movie = model.heroMovies[index]
            guard heroCovers[movie.id] == nil, heroCoverTasks[movie.id] == nil else { continue }
            guard heroUpgradeBudget > 0 else { break }
            heroUpgradeBudget -= 1
            promoteHero(movie)
        }
    }

    /// 首屏大图发现源图偏小 → 走封面链补高清，**先落盘再换 URL**（换上去是瞬时的）。
    /// 按影片逐张跑、逐张记；取消/失败只清任务位，允许下次重新发起。
    private func promoteHero(_ movie: Movie) {
        guard heroCovers[movie.id] == nil, heroCoverTasks[movie.id] == nil else { return }
        heroCoverTasks[movie.id] = Task {
            defer { heroCoverTasks[movie.id] = nil }

            if let hit = CoverApi.cached(siteKey: movie.siteKey, vodId: movie.vodId) {
                if !Task.isCancelled { heroCovers[movie.id] = hit.url }
                return
            }
            var tried = Set<String>()
            for _ in 0..<5 {
                guard !Task.isCancelled else { return }
                guard let candidate = await CoverApi.next(movie, tried: &tried) else { return }
                let resolved = await CoverApi.materialize(movie, candidate, requirePortrait: true, minWidth: 700)
                guard !Task.isCancelled else { return }
                if !resolved.isEmpty {
                    heroCovers[movie.id] = resolved
                    return
                }
            }
        }
    }

    private func heroPlaceholder(height: CGFloat) -> some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.07, blue: 0.05), AppTheme.background],
                           startPoint: .top, endPoint: .bottom)
            if model.isLoading {
                ProgressView().tint(.white.opacity(0.7))
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 40, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.28))
                    Text(site == nil ? "还没有片源" : "暂无推荐内容")
                        .font(.system(size: AppTheme.fsSubtitle, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    if site == nil {
                        Button("添加配置") { router.push(.configs) }
                            .font(.system(size: AppTheme.fsBody, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(AppTheme.accent))
                            .padding(.top, 4)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    /// 轮播指示器那一行。
    ///
    /// ★2026-11-26 从 Hero 图内部移到这里：原来它距图底 22pt，图外再压 88pt 纯占位渐变带，
    ///   dots 到「媒体类型」之间就是 112pt 空白。Hero 收到 482pt 后这段进了首屏，非常显眼。
    ///   现在它落在过渡带的收尾处（那一档 alpha 0.012~0.04，实际已是页面背景），
    ///   距离「媒体类型」只剩十几 pt —— 渐变长度一点没减，只是空档里终于有内容了。
    private var heroDotsRow: some View {
        Group {
            // 只有一张海报时不画点：单点指示器没有信息量，露在页面上反而像个脏点。
            if model.heroMovies.count > 1 {
                heroDots
                    // 压进过渡带尾部 6pt，视觉上像"渐变收在指示器上"，不留一条发白的窄缝。
                    .padding(.top, -4)
                    // 到下一个区块统一留 8pt：`continueWatching` 自己还有 4pt 上边距，
                    // `mediaTypeSection` 是 4pt —— 两种情况都是 12pt，不会一边挤一边松。
                    .padding(.bottom, 8)
            }
        }
    }

    private var heroDots: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(1, model.heroMovies.count), id: \.self) { index in
                Capsule()
                    // 颜色必须跟主题走：它现在画在页面背景上而不是压在海报上，
                    // 写死白色的话浅色主题下白点落在近白底上等于消失。
                    .fill(index == heroIndex ? AppTheme.text : AppTheme.text.opacity(0.22))
                    .frame(width: index == heroIndex ? 16 : 5, height: 5)
                    .animation(.easeOut(duration: 0.22), value: heroIndex)
            }
        }
    }

    private func heroMetaItems(_ movie: Movie) -> [String] {
        var items: [String] = []
        if !movie.year.isEmpty { items.append(movie.year) }
        if !movie.typeName.isEmpty {
            items.append(movie.typeName)
        } else if !movie.area.isEmpty {
            items.append(movie.area)
        }
        if items.isEmpty, !movie.remarks.isEmpty { items.append(movie.remarks) }
        return Array(items.prefix(2))
    }

    private func heroSummary(_ movie: Movie) -> String {
        let cleaned = TitleMeta.cleanedSummary(movie.content)
        guard !cleaned.isEmpty else { return "" }
        return String(cleaned.prefix(110))
    }

    // MARK: 继续观看

    private var continueItems: [HistoryItem] {
        Array(store.history
            .filter { $0.durationMs > 0 && $0.positionMs > 0 }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(10))
    }

    @ViewBuilder
    private var continueWatching: some View {
        let items = continueItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "继续观看")
                    .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(items) { item in
                            continueCard(item)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
    }

    private func continueCard(_ item: HistoryItem) -> some View {
        let width: CGFloat = 232
        let height: CGFloat = width * 9 / 16
        let progress = item.durationMs > 0 ? min(1, max(0, item.positionMs / item.durationMs)) : 0
        let positionText = TitleMeta.durationText(item.positionMs / 1000)
        let durationText = TitleMeta.durationText(item.durationMs / 1000)

        return VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Button {
                    router.push(.detail(item.movie))
                } label: {
                    ZStack(alignment: .bottom) {
                        PosterImage(urlString: item.movie.pic, movie: item.movie, cornerRadius: 12, hd: true)
                            .frame(width: width, height: height)
                        LinearGradient(colors: [.black.opacity(0.30), .clear, .black.opacity(0.55)],
                                       startPoint: .top, endPoint: .bottom)
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            HStack {
                                Spacer()
                                Text("\(positionText) / \(durationText)")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .padding(.trailing, 9)
                                    .padding(.bottom, 7)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.white.opacity(0.26))
                                    Rectangle().fill(.white)
                                        .frame(width: max(0, geo.size.width * progress))
                                }
                            }
                            .frame(height: 2.5)
                        }
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PressScaleButtonStyle(scale: 0.97))

                Button {
                    resume(item)
                } label: {
                    ZStack {
                        Circle()
                            .fill(.ultraThinMaterial)
                            .frame(width: 46, height: 46)
                        Circle()
                            .fill(.black.opacity(0.24))
                            .frame(width: 46, height: 46)
                        Circle()
                            .strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
                            .frame(width: 46, height: 46)
                        if resolvingHistoryID == item.id {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: 1.5)
                        }
                    }
                }
                .buttonStyle(PressScaleButtonStyle(scale: 0.9))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.movie.name)
                    .font(.system(size: AppTheme.fsBody, weight: .semibold))
                    .foregroundStyle(AppTheme.text)
                    .lineLimit(1)
                Text(continueSubtitle(item))
                    .font(.system(size: AppTheme.fsCaption))
                    .foregroundStyle(AppTheme.tertiary)
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
    }

    private func continueSubtitle(_ item: HistoryItem) -> String {
        let name = item.episodeName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, name.uppercased() != "HD", name != "正片" {
            return "EP\(item.episodeIndex + 1) · \(name)"
        }
        return item.movie.year.isEmpty ? "继续播放" : item.movie.year
    }

    /// 直接起播：先拉一次详情拿线路，拿不到就退回详情页让人手动选线路。
    private func resume(_ item: HistoryItem) {
        guard resolvingHistoryID == nil else { return }
        guard let target = store.site(for: item.movie.siteKey) ?? store.activeSite else {
            dialogs.showToast("找不到该片源，可能已被删除")
            return
        }
        resolvingHistoryID = item.id

        Task {
            defer { resolvingHistoryID = nil }
            var movie = item.movie
            if let detail = try? await store.sourceService.detail(site: target, id: item.movie.vodId) {
                movie = detail
                movie.siteKey = item.movie.siteKey
                if movie.pic.isEmpty { movie.pic = item.movie.pic }
            }
            let groups = PlayListParser.parseGroups(from: movie.playFrom, playURL: movie.playUrl)
            guard let group = groups.first, !group.episodes.isEmpty else {
                dialogs.showToast("该片源暂无可用线路")
                router.push(.detail(item.movie))
                return
            }
            let index = min(max(0, item.episodeIndex), group.episodes.count - 1)
            let request = PlaybackRequest(movie: movie, site: target, groups: groups,
                                          groupIndex: 0, episodeIndex: index)
            store.recordOpen(movie: movie, episodeIndex: index,
                             episodeName: group.episodes[index].name)
            playback.start(request: request)
        }
    }

    // MARK: 媒体类型

    /// Hero 底边 → 页面背景的过渡带。
    ///
    /// ★必须是「纯黑 + 单调递减的 alpha」，不要写成「黑 → background 色」：
    ///   后者的 alpha 在 55%→88%→100% 之间跳，最后 12pt 会留下一道硬边（实测能看到）。
    ///   纯黑 alpha 一路衰减到 0，落到页面上就是背景色本身，任何高度都是连续的。
    /// ★高度写死 130pt 而不是百分比：Hero 高度随屏宽变，百分比会让过渡带在大屏上被拉长、
    ///   在小屏上挤成一道线。
    private var heroFadeBand: some View {
        LinearGradient(stops: [
            // ★首点必须是**完全不透明的纯黑**：Hero 内部那段渐变最后一点也是 `.black`（alpha 1），
            //   两段在接缝处必须同色同值。曾经写 0.98，叠在浅色背景上算出来是 RGB≈5，
            //   而 Hero 底部是 RGB 0 —— 大块平面上 5 级亮度差肉眼就能看出一条细缝（已截图实测）。
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.93), location: 0.08),
            .init(color: .black.opacity(0.86), location: 0.16),
            .init(color: .black.opacity(0.78), location: 0.24),
            .init(color: .black.opacity(0.68), location: 0.32),
            .init(color: .black.opacity(0.57), location: 0.40),
            .init(color: .black.opacity(0.46), location: 0.48),
            .init(color: .black.opacity(0.35), location: 0.56),
            .init(color: .black.opacity(0.25), location: 0.64),
            .init(color: .black.opacity(0.16), location: 0.72),
            .init(color: .black.opacity(0.09), location: 0.80),
            .init(color: .black.opacity(0.04), location: 0.88),
            .init(color: .black.opacity(0.012), location: 0.95),
            .init(color: .black.opacity(0), location: 1)
        ], startPoint: .top, endPoint: .bottom)
        // 过渡带是**纯占位**：里面没有内容，太长就等于在首屏挖一个黑洞。
        // ★2026-11-26 从 88 收到 32（用户反馈「海报区域上移后，指示条与媒体类型之间一大段间隙」）：
        //   这 88pt 里画面已经全黑，只剩从黑雾化到背景 —— 在浅色主题下就是一块明显的空档。
        //   2026-11-26 六改：信息层下面要放一行多平台评分，过渡带再收到 32pt，避免评分与圆点之间空一大块。
        //   曲线仍是单调递减；再短要重新验接缝。
        .frame(height: 28)
        .padding(.top, -1)
        .allowsHitTesting(false)
    }
    /// 首页这一排圆钮 = **源分类表里的一级分类**（见 `MediaTypeEntry.build`）。
    ///
    /// ★不再按关键词归并成「电影/电视剧/综艺…」固定几类：那是拿我们的猜测去覆盖源的结构，
    ///   会把「电影解说」混进电影、「两性课堂」塞进更多，点进去标题和内容对不上。
    ///   聚合模式（多源）不显示这一块：各源分类 id 不同，只按名字对齐必然混内容。
    private var typeEntries: [MediaTypeEntry] {
        guard !model.aggregate else { return [] }
        return MediaTypeEntry.build(from: model.classes)
    }

    @ViewBuilder
    private var mediaTypeSection: some View {
        if !typeEntries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("媒体类型")
                    .font(.system(size: AppTheme.fsTitle, weight: .bold))
                    .foregroundStyle(AppTheme.text)
                    .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(typeEntries) { entry in
                            mediaTypeButton(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            // 指示器已经挪到过渡带收尾处（`heroDotsRow`），这里只留它到标题的呼吸距离。
            // 指示器那行 8pt + 这里 4pt = 12pt，与「继续观看」那侧（8 + 4）完全一致。
            .padding(.top, 4)
            .padding(.bottom, 20)
        } else if model.isLoading && !model.aggregate && model.classes.isEmpty {
            mediaTypeSkeleton
        }
    }

    /// 分类表还没回来时的占位：保持区块高度，避免内容到达时整页往下跳
    private var mediaTypeSkeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("媒体类型")
                .font(.system(size: AppTheme.fsTitle, weight: .bold))
                .foregroundStyle(AppTheme.text)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(0..<5, id: \.self) { _ in
                        VStack(spacing: 8) {
                            Circle().fill(AppTheme.surfaceRaised).frame(width: 74, height: 74)
                            Capsule().fill(AppTheme.surfaceRaised).frame(width: 34, height: 9)
                        }
                        .frame(width: 76)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollDisabled(true)
        }
        .padding(.top, 4)
        .padding(.bottom, 20)
    }

    private func mediaTypeButton(_ entry: MediaTypeEntry) -> some View {
        Button {
            guard let site else { return }
            // 一律进二级页：类型下的全部节目 + 该类型的二级筛选器（类型/年代/地区/排序…）
            router.push(.category(CategoryRoute(siteKey: site.key,
                                                typeId: entry.typeId,
                                                title: entry.name)))
        } label: {
            VStack(spacing: 8) {
                MediaTypeCover(kind: entry.kind)
                Text(entry.name)
                    .font(.system(size: AppTheme.fsLabel))
                    .foregroundStyle(AppTheme.secondary)
                    .lineLimit(1)
            }
            .frame(width: 76)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle(scale: 0.94))
        .accessibilityIdentifier("kind-\(entry.typeId)")
        .accessibilityLabel(entry.name)
    }

    // MARK: 内容

    @ViewBuilder
    private var contentSection: some View {
        if model.isLoading && model.movies.isEmpty {
            LazyVGrid(columns: gridColumns, spacing: 16) {
                ForEach(0..<9, id: \.self) { _ in SkeletonPoster(width: 112) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 28)
        } else if let error = model.errorText, model.movies.isEmpty {
            ErrorStateView(title: "加载失败", message: error) {
                guard let site else { return }
                Task { await model.refresh(site: site, allSites: store.playableSites) }
            }
            .padding(.top, 10)
            .padding(.bottom, 28)
        } else if model.movies.isEmpty {
            EmptyStateView(icon: "popcorn", title: "暂无内容",
                           message: site == nil ? "先添加一个片源配置" : "该分类下暂时没有影片")
                .padding(.top, 10)
                .padding(.bottom, 28)
        } else {
            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    SectionTitle(title: "最新影视", subtitle: "已加载 \(model.movies.count) 部")
                    Spacer()
                }
                .padding(.horizontal, 16)

                LazyVGrid(columns: gridColumns, spacing: 16) {
                    if model.aggregate {
                        // 聚合模式：同一部剧的各季并成一张系列卡（共N季 / N个源 角标）。
                        // 单源模式仍走 PosterCard —— 单源每一季本来就是独立条目，合并会少掉入口。
                        ForEach(model.seriesGroups) { group in
                            SeriesCard(group: group, width: 112, altPics: altPics(of: group)) {
                                // 带各季进详情：合并后一张卡只带一个条目，若不带 seasons
                                // 第 2 季反而不可达（比合并前更难用）。
                                router.push(.seriesDetail(SeriesRoute(movie: group.pick,
                                                                      seasons: seasonRefs(of: group))))
                            }
                            .onAppear {
                                if group.id == model.seriesGroups.last?.id {
                                    Task { await model.loadMore() }
                                }
                            }
                        }
                    } else {
                        ForEach(model.movies) { movie in
                            PosterCard(movie: movie,
                                       showSource: model.aggregate,
                                       sourceName: store.site(for: movie.siteKey)?.name,
                                       width: 112) {
                                router.push(.detail(movie))
                            }
                            .onAppear {
                                if movie.id == model.movies.last?.id {
                                    Task { await model.loadMore() }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)

                if model.isLoadingMore {
                    ProgressView().tint(AppTheme.tertiary).padding(.vertical, 16)
                } else if !model.hasMore && model.movies.count > 12 {
                    Text("已经到底了")
                        .font(.system(size: AppTheme.fsCaption))
                        .foregroundStyle(AppTheme.tertiary)
                        .padding(.vertical, 18)
                }
            }
            .padding(.bottom, 28)
        }
    }

    private var gridColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    /// 把系列卡的各季转成 `SeasonRef`：每季取代表条目（优先当前片源）。
    /// 与鸿蒙 `NewHomeView.seasonRefsOf` 等价。
    private func seasonRefs(of group: SeriesGroup) -> [SeasonRef] {
        let current = site?.key
        return group.seasons.map { season in
            let pick = season.movies.first { $0.siteKey == current } ?? season.movies[0]
            return SeasonRef(season: season.season,
                             movie: pick,
                             label: season.label(total: group.seasonCount))
        }
    }

    /// 系列卡的备选海报：同一部剧在其它源的海报地址（最多 3 个）。
    /// 某个源图床不可达时（实测有站会「连接被重置」），换另一个源的图，避免整张卡空着。
    private func altPics(of group: SeriesGroup) -> [String] {
        var out: [String] = []
        for season in group.seasons {
            for movie in season.movies where out.count < 3 {
                let pic = movie.pic
                if !pic.isEmpty, pic != group.pic, !out.contains(pic) { out.append(pic) }
            }
        }
        return out
    }

    // MARK: 定时轮播

    private func startHeroTimer() {
        heroTimer?.invalidate()
        heroTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            Task { @MainActor in
                guard model.heroMovies.count > 1 else { return }
                heroIndex = (heroIndex + 1) % model.heroMovies.count
            }
        }
    }
}

// MARK: - 筛选面板（弹层版）

/// 通用「单选维度 → 弹层」筛选面板。
/// ⚠️ 当前没有调用点：分类页（`CategoryView`）用的是**常驻内联**筛选行（用户 2026-11-26 定稿），
/// 首页也不再按类型过滤。保留它只为「某个页面需要全屏筛选」时能直接复用，别再挂回首页。

struct FilterSheet: View {
    var groups: [FilterGroup]
    var selected: [String: String]
    var onApply: ([String: String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.name)
                                .font(.system(size: AppTheme.fsBody, weight: .semibold))
                                .foregroundStyle(AppTheme.secondary)
                            FlowLayout(spacing: 8) {
                                ChipView(title: "全部", isSelected: (values[group.key] ?? "").isEmpty) {
                                    values[group.key] = ""
                                }
                                ForEach(group.values) { value in
                                    ChipView(title: value.n, isSelected: values[group.key] == value.v) {
                                        values[group.key] = value.v
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(AppTheme.background)
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("重置") { values = [:] }
                        .foregroundStyle(AppTheme.secondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("应用") {
                        let filtered = values.filter { !$0.value.isEmpty }
                        onApply(filtered)
                        dismiss()
                    }
                    .font(.system(size: AppTheme.fsSubtitle, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                }
            }
            .onAppear { values = selected }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 流式布局

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
