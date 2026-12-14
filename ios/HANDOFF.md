# RR影视 · iOS 工程交接文档

## 0. 首页 v2 海报墙（2026-12-06 已落地）

**开关**：设置 → 内容与推荐 → **新版首页**（`AppSettings.posterWallEnabled`，默认关）。
关闭时 `HomeView` 走 `ClassicHomeView`（原经典单源首页）；打开走 `PosterWallHomeView`。

**聚合模式已整块移除**：`aggregateEnabled` / `aggregateSiteLimit` / `aggregateAcrossRepos`、
`SeriesMerge.swift`、`SeriesCard`、`SourcePlanner.aggregateSites`、`.seriesDetail` 路由、
设置页两行全部删除。保留：搜索页按片聚合、分类页子类聚合、详情页自动找季、`mergeRepoLimit`。

**新增目录层** `RRVideo/Core/Discovery/`：

| 文件 | 职责 |
| --- | --- |
| `CatalogModels.swift` | `CatalogRecord` / `CatalogWork` / `CatalogPlaylist` / `CatalogQuery` |
| `CatalogTaxonomy.swift` | 中文题材 ↔ 豆瓣 tag / TMDB genre id / AniList genre；地区与年代映射 |
| `CatalogProvider.swift` | provider 协议 + `RequestGate`（单飞 / 最小间隔 / 429 退避）+ JSON 便捷读取 |
| `DoubanProvider.swift` | 片单 / 标签 / 组合检索 / 详情；空响应回退 `sort=rank`；榜单名次 |
| `TMDBProvider.swift` | discover / 榜单 / 详情 / `find` 反查；Bearer 令牌优先，v3 key 兼容 |
| `IMDbProvider.swift` | 只走 `chartTitles` 四个榜单 |
| `AniListProvider.swift` | 当季 / 年份 / 题材动画 |
| `CatalogService.swift` | 注册表 + 磁盘缓存 + 逐源失败隔离 + 中文化 |
| `CatalogMerger.swift` | 双主源合并：先把记录合成作品，再字段级择优 |
| `CatalogResolver.swift` | 目录 → 可播：标题/年份/类型/季号打分，正 24h 负 6h 缓存 |
| `TranslationService.swift` | 端侧翻译缓存 + `TextCJK`；iOS 17 无框架时为空实现 |
| `HomeCatalog.swift` | 固定片单配方（榜单 / 主题 / 当季 / 类型 / 年代） |
| `TasteProfile.swift` / `Watchlist.swift` | 口味模型；想看与收藏片单（快照字段） |

**新增 UI** `RRVideo/UI/PosterWall/`：`PosterWallHomeView`（2026-12-12 起只有「精选」一条长页）、
`PosterWallModel`、`PosterWallComponents`（目录海报卡 / 片单行）、`PlaylistDetailView`、
`PosterGridView`、`ResolveSheet`（半屏找源）、`TasteProfileView`、`WatchlistView`、
`CatalogTranslationHost`（`.translationTask` 宿主，iOS 18+）。

**关键纪律**：
- 点海报先查 `CatalogResolver` 缓存；命中直接进详情，未命中才弹半屏。**不预解析整屏**。
- 豆瓣图床必须带 Referer（`PosterStore.image(urlString:hd:referer:)`），否则 418。
- 豆瓣主题标签走 `search_subjects`（`tagList`），**不能**走 `new_search` 组合检索（会返回空）。
- `kind` 为空时豆瓣默认按电影取；剧集/动画才用 tv。
- 翻译只翻「无中文」的标题；人名不翻；TMDB `zh-CN` 本身返回中文标题/简介/演员。
- 测试：`UITests/PosterWallUITests.swift` + `scripts/rrmock/server.py`；
  启动参数 `-posterWallMock`（DEBUG）会打开开关、写入假源，`-tmdbToken <token>` 写入 Keychain。

**凭据（2026-12-12 定稿）**：
- **TMDB 只需一个凭据**：v3 API Key（`api_key=` 查询参数）与 v4 读访问令牌（`Authorization: Bearer`）是同一种授权的两种写法。
  Keychain 单槽位 `tmdb.credential`，按内容自动识别（含 `.` → Bearer），旧的双槽位读取时迁移并删除。
- **Trakt 只需 Client ID**：公开接口用 `trakt-api-key` 头，不需要 OAuth。
- 录入页 `UI/PosterWall/CredentialEditorView.swift`：输入 → 点「验证」→ 三态结果 → 通过才可保存。
  `Core/Discovery/CredentialValidator.swift` 区分 `valid` / `invalid(401/403)` / `unreachable(超时/DNS)`；
  **超时类失败允许保存**（凭据无法判定对错，国内网络下 TMDB 经常整体不可达），401/403 禁止保存。
  已有凭据打开页面会自动验证一次；输入改动会作废上一次校验结果。
- 设置页两个入口都改为推入凭据录入页，不再用 `dialogs.showPrompt` 弹窗。

**数据源与凭据页（2026-12-12）**：
- 设置 → 内容与推荐 → 「数据源与凭据」：集中承载 TMDB / Trakt 凭据、豆瓣/IMDb/AniList 开关、
  翻译缓存清理；样式照 `ConfigListView`（说明卡 → 分组 → 说明）。
- 进入页面时对已保存的 TMDB / Trakt 各在线验证一次，状态分「已验证 / 无效 / 未验证（网络不可达）」。
- 点 TMDB / Trakt 行进入 `CredentialEditorView`（输入 → 验证 → 保存）。
- 设置页原本散落的 TMDB / Trakt / IMDb / AniList / 翻译缓存五行合并为一行入口。

**豆瓣元信息与推荐一致性（2026-12-12 第三版）**：
- **元信息缺失根因**：旧的 `movie.douban.com/j/search_subjects` 与 `j/new_search_subjects`
  每条只有 `{id,title,rate,cover}` —— 没有年份 / 地区 / 题材，海报卡第二行只能空着。
  现已整体改用 `rexxar/api/v2/{movie|tv}/recommend`（`card_subtitle` 带全部元信息，
  **实测 10 种标签组合 0 条缺失**）。排序参数 `T` 综合 / `U` 近期热度 / `S` 高分。
- **热播行不能用 `tags=热门`**（rexxar 里是无效组合，total=0）：改用主题片单
  `tv_hot` / `movie_hot` / `show_hot`。这三类片单没有 `cover_url`，剧集/综艺连 `cover`
  都没有，封面链是 `cover_url → cover.url → pic.large → photos[0]`（实测 100% 有图）。
- **为你推荐两边不一致**：原来是首页从 `Dictionary` 乱序拼池、详情页另走
  `CatalogService.discover`。现在 `PosterWallModel` 是**单例**，首页与
  `RecommendView` 共用同一份 `recommendPool`（80 条候选、前 20 条上首页）。
- **推荐页刷新**：`rotateRecommendations` 把池整体旋转 `recommendHomeLimit/2` 再取前 20，
  规则不变、片子换一批，首页同步更新。
- **口味细化**：`TasteProfile` 新增 `minRating` / `minVotes` / `freshness`；
  `TasteScorer` 打分维度 = 题材 2.2 / 形态 1.6 / 地区 0.9 / 年代 0.7 / 评分 ≤0.6 /
  高票 0.3 / 新鲜度 0.6，门槛不足是**降权 1.5** 而不是删除。偏好页改成设置页版式，
  **去掉右上角「清空」**。

**跨源去重与中文展示（2026-12-13，2.2.0）**：
- **重复根因**：首页同时挂豆瓣 / TMDB / IMDb / AniList，同一部片以中文名、英文名、
  日文名各出现一次；豆瓣内部 Top 250 / 题材行 / 年代行也大量重叠
  （实测 323 条里 65 条是跨栏目重复）。
- **`Core/Discovery/CatalogIdentity.swift`**（新）：统一身份判断 —— 外部 ID
  （IMDb tt / 豆瓣 subject / TMDB id / AniList id）相同，或归一标题相同 + 年份 ±1 +
  形态兼容。归一标题**保留季号**（`TitleMeta.normalized` 会剥季号，直接用会把
  「熊家餐馆 第五季」并进「第一季」），季 0 与季 1 同档；「包含」规则只对中文名、
  短名 ≥4 字、长度差 ≤3、两边都有年份才生效。
- **首页去重**（`PosterWallModel`）：取数从每行 20 条改成 30 条（去重会砍掉一部分），
  各行到齐后按**栏目顺序**做「行内去重 → 跨行去重（保留先到的栏目）」，再落进 `rows`。
  推荐池改用同一个 `DedupeIndex`，标题归一化结果按字符串缓存（一次加载会重建十几遍）。
  `scripts/catalog-dedupe-probe` 用真实抓包 fixture 回归：323 → 258 条，任意两栏目之间
  重复对数为 0，且不同年份的特别集不会被误并。
- **中文展示**（`CatalogService.chineseRecords` / `DoubanBridge.swift`）：IMDb / AniList
  条目展示前先用豆瓣换中文条目，顺序是
  **① IMDb → TMDB `/find/{tt}`（配了凭据时最准，直接给中文标题）→
  ② 豆瓣 `subject_suggest`（前缀检索，`Frieren` → 《葬送的芙莉莲》）→
  ③ 豆瓣 `search/subjects`（相关性检索，放行「第一条通过闸门」的候选）**。
  闸门：形态兼容 + 年份 ±1 + 季号一致 + 候选标题含中文；同名同年多版本一个都不接。
  豆瓣查不到时退回 TMDB 中文记录，再不行保留原文 + 「译」。
- **限流不写负缓存**：`DoubanProvider.bridge` 在**所有查询都失败**时 throw，
  `chineseRecord` 据此区分「确认查不到」（写 7 天负缓存）与「这次不可信」（不写）。
  否则一次 403 会让整行英文条目整整一周停在英文（线上实测踩到过）。
- **首屏时间预算**：反查 12 秒总预算，超时未回的条目先按原文上屏，下次刷新命中缓存。
- **中文元信息**：`CatalogTaxonomy.regionName(isoCode:)` 把 TMDB `origin_country`、
  IMDb `countriesOfOrigin`、AniList `countryOfOrigin` 的 ISO 代码换成中文地区名；
  IMDb 图表额外取了 `genres` / `countriesOfOrigin`，AniList 取了 `countryOfOrigin`。
  卡片第二行不再出现「1994 · US · Drama」。
- **封面**：豆瓣签名图床（`qnmob3-sign` 带 `sa_ct`）会过期，`DoubanBridge.stableCover`
  归一成 `img3.doubanio.com/view/photo/l_ratio_poster/...`（`s_`/`m_` 一并升 `l_`）。
- **推荐页刷新**：从「池内旋转」改成 `rerollRecommendations` —— 绕过列表缓存重新取各榜、
  重新去重、重新打分；取数失败（离线 / 限流）才退化为旋转，保证按钮永远有反馈。
- **探针**：新增 `ios/scripts/catalog-dedupe-probe/`（真实 fixture + 桥接闸门断言）；
  `source-format` / `source-label` / `source-scheduler` 三个探针补上「编译前裁掉 `AppSettings`」。

**「已看过」标记（2026-12-13，2.3.0）**：
- **存储**：`Core/Discovery/WatchHistory.swift` 的 `WatchHistoryStore` 存进
  `AppSnapshot.watchHistory`（Optional，旧快照解码后为 nil → 空表）；
  `LooseSnapshot` 里也做了兜底，标记数据坏掉只丢标记，不让整份快照降级。
- **身份**：两边条目编号体系不同（目录是豆瓣 subject / IMDb tt，片源是 vodId），
  只能在「归一标题 + 年份 + 形态族」上对齐。`WatchKey.titleKey` **两边共用同一个函数**：
  `TitleKey.seriesKey`（会剥「国语/粤光/更新至第N集」这类片源站噪声）+ 季号后缀。
  季 0 与季 1 同档，第 2 季及以后加后缀（「熊家餐馆2」），所以「第 1 季看过」不会把第 2 季标掉。
- **自动标记**：`AppStore.updateProgress` 里 `duration > 0 && position/duration > 0.95`
  → `markWatched`（网络完成也算）。播完自动跳下一集时，上一集已经标掉了。
- **手动标记**：海报卡长按菜单、片单网格、`RecommendView`、详情页播放键旁的「标记看过」。
- **推荐过滤**：`PosterWallModel.recommendedPool(profile:excludingWatched:)` 剔除已看过；
  **只剔除「为你推荐」**，首页其它栏目是编辑榜单，把看过的藏掉会让行变短、也让用户找不到。
- **标记不参与编码**：`CatalogWork` 显式列出 `CodingKeys` 并漏掉 `watched`，
  目录缓存里永远不会落这个展示态字段（否则缓存 30 分钟内的标记会过期）。
- **刷新链路**：`store.watchHistory` 是 `@Published` 的 struct，必须**整份替换**
  （`var copy = …; copy.mark(…); watchHistory = copy`）才会触发 `objectWillChange`；
  各海报页 `onChange(of: store.watchHistory)` 重贴角标并重算推荐池，不重新取数。
- **探针**：`ios/scripts/watch-history-probe/`（24 条断言：跨源对齐、季区分、去噪、
  重复标记不膨胀、300 条上限、编码往返、`watched` 不入缓存、95% 边界、推荐池剔除）。
- **卡片间距**：`CatalogPosterCard` 的 VStack 间距 6 → 4，标题区 `padding(.top, 2)`，
  消除「单行标题时标题与副标题之间被撑开的空档」。

**精选长页（2026-12-12 第二版，用户定稿）**：
- **去掉「类型 / 年代 / 片单」切换条**，首页只剩「精选」一页，改成长页一直下滚（`PosterWallHomeView` 不再有 `ModeStrip`）。
- `HomeCatalog.rows` 是唯一编排表，20 个栏目、按角度分组：榜单（一周口碑榜 / 豆瓣 Top 250）、
  内容形态（剧集推荐 / 电影推荐 / 综艺推荐 / 纪录片）、题材（喜剧 / 剧情片 / 悬疑烧脑 / 科幻 / 动作）、
  主题（冷门佳片 / 治愈）、年代（九十年代）、地区（韩剧 / 国产剧）、动画、TMDB 高分（需凭据）、
  IMDb Top 250 / IMDb 热门、AniList 当季新番。**加栏目只改这一张表**。
- 渐进式渲染：`PosterWallModel.loadFeatured` 用 task group 逐行上屏，主推卡按
  `HomeCatalog.heroPriority` 先到先得；页面用 `LazyVStack`，不会一次性下发 20×20 张图。
- 「为你推荐」常驻第一行：口味为空也不隐藏，退化为各榜**行列轮流混排 + 去重**；
  口味非空时再按口味重排。取数不依赖 `Dictionary` 遍历顺序，每次结果一致。
- 豆瓣标签行的 `type` 由 `kind` 决定：综艺/剧集/动画 → `tv`，电影/纪录片 → `movie`
  （实测 `tv/综艺`、`tv/热门`、`movie/纪录片` 各 20 条；`tv/纪录片` 也能取到）。
- 行内 `kind` 沿用查询声明，方便「只看可播放」按正确类型解析。
- 已删除的组件：`ModeStrip`、`StringChipStrip`、`PlaylistMosaicCard`、`HomeCatalog.charts/homeRows/eraPlaylists/genrePlaylists`
  （原先只服务类型/年代/片单三种模式）；`PlaylistDetailView` / `PosterGridView` 仍由每行的「全部」进入。
- UI 回归：`testPosterWallFeaturedRowsAreRich`（至少 8 个栏目 + 能滚到末尾的 IMDb/当季行）。

**半屏找源（2026-12-12 重做，用户四点）**：
1. **按源质量排序**：`Store.resolveSites` → `SourcePlanner.resolveCandidates`，与搜索同一套排序
   （健康分 = 可用性 45% / 可靠度 25% / 延迟 20% / 吞吐 10%，来自导入与复检探测；当前源置顶）。
   ★与 `searchableSites` 的唯一区别：**不按 `searchSiteLimit` 截断**。
2. **多轮分批并发**：`CatalogResolver.resolve(_:sites:batchSize:onUpdate:)` 按 `searchConcurrency`
   切批，一批不够 2 个命中就开下一批；够 2 个就 `group.cancelAll()` 后跳出 `for await`
   （★跳出循环不会自动取消子任务，group 会一直等它们，必须主动取消）。
   批次大小 = 设置里的「并发检索数」，设置页已把原来的「搜索源数量」行删掉，只留这一行。
3. **增量结果**：每搜完一个源就 `onUpdate(Progress)`（含增量 `matches`、`tried/total`、
   `batch/batches`、还在查的源名），`ResolveSheet` 边搜边渲染，不等整轮。
4. **UI**：进度条换成头部右侧的 `ProgressView` 转圈（`resolve-spinner`）+ 一行文字
   「正在查 X · 第 2/3 批 · 已查 5/20」；命中先出结果卡，无命中且搜完才显示空态。
   ★取消（半屏关掉）时**不写解析缓存**——只搜过一小半的结果会变成 6 小时负缓存。

**卡片布局纪律（2026-12-12 修「一周口碑榜海报重叠」）**：
- 海报必须有确定尺寸：固定宽度用 `frame(width:height:)`，网格用 `aspectRatio`（列宽已定）；
  两条路径都 `.clipped()`，卡片自身再 `.clipped()` 一次。
- `SharedAsyncImage` 的图片 `.clipped()`：`scaledToFill` 会画到 frame 之外，不裁就会盖到相邻卡片。
- 标题 `lineLimit(2, reservesSpace: true)`、副标题为空也占一行 → 同行卡片等高。
- 行容器统一 `HStack(alignment: .top, spacing: 10)`；「为你推荐」已并入 `CatalogRow`，不再手写第二套行。
- 回归：`PosterWallUITests.testPosterRowLayoutIsDeterministic` 断言同行卡片**不重叠 / 顶边对齐 / 等宽**。

**设计文档**：`../docs/design/home-v2/DESIGN.md`、`wireframes.html`（已定方向版 + TMDB 实测）。

**第二轮收尾（2026-12-12）**：
- 下拉刷新走 `forceRefresh`（绕过 30 分钟列表缓存）；首屏用 `.task(id:)` 跟随数据源开关 / 口味变化。
- 「只看可播放」改为真正按需解析（并发 2、进度提示、三态缓存 `unknown/none/matches`），不再只看缓存。
- 豆瓣组合检索对「题材 + 精确年份」为空时退回去年份重试；主题标签固定走 `search_subjects`。
- IMDb 榜单游标顺序翻页（修复翻页重复）；网格/片单翻页去重；图片失败退避重试 2 次。
- 片单广场补「TMDB 高分剧集」；「为你推荐 → 全部」支持跨内容形态。
- 设置页补 IMDb / AniList 开关与翻译缓存清理；「我的」页删除重复的首页开关；设置项定名为「新版首页」。

> **本文是 iOS 侧唯一交接入口。** 读完这一篇就能接手，不需要先读别的。
>
> - 功能清单与「已知边界」→ `README.md`
> - 逐项功能盘点、平台取舍、142 条验收点、分阶段门禁 → `../docs/ios/IOS_PORT_PLAN.md`
> - 搜索链路的完整解析（含 Cloudflare 那道坎的根因）→ `../docs/ios/搜索实现解析.md`
> - 鸿蒙原工程的权威文档 → `../harmony-archive/docs/HANDOFF.md`（**已归档，仅作行为基线参考**；不要照它的 ArkUI 结论改 iOS 代码）
>
> 最后更新：**2026-11-28（第三十二批：搜索框保留关键词 / 多仓切换生效）**。当前验证到
> 「iPhoneOS 目标编译通过 + **九个 macOS 侧回归脚本**通过 + `testHomeFlow` 等 **11 条 XCUITest 全绿**
> （iPhone 18 Pro Max / iOS 27.2 模拟器）+ 真机构建成功。
> 本轮要点：`PlaybackHost.attach(store:)` 从未调用导致 store 恒 nil、进度/续播全部丢失；
> 已补上 attach；历史改「已看到第几集，mm:ss」；详情播放按钮显示「继续播放 · 上次看到 mm:ss」，
> 已看过的集数用右上角小圆点标记（不再在集数按钮上显示时间）。

---

## 0. 三分钟现状

| 项 | 值 |
|---|---|
| 当前版本 | iOS **3.0.6 (11)**：复用目录身份、批量整理磁盘缓存、合并进度写入、统一 Tab 路由。 |
| 平台范围 | 仅 iOS（iPhone-only）。macOS 端目标、桌面壳层与平台抽象已移除；历史离线探针仍可在 Mac 宿主机编译运行。 |
| 工程位置 | `ios/`（鸿蒙工程已归档到 `harmony-archive/entry/`，**互不影响**，iOS 改动不碰归档目录） |
| Bundle ID | `com.rodger.rrvideo`（与鸿蒙版相同字符串，但两者是不同平台的独立应用） |
| 目标设备 | iPhone 15 Pro Max（430 × 932 pt），iPhone-only（`TARGETED_DEVICE_FAMILY=1`） |
| 最低系统 | iOS 17.0 |
| 技术栈 | SwiftUI + UIKit 混合；无第三方 UI 库 |
| 本轮回归入口 | `Tests/IOSRegressionTests.swift`；`PosterWallUITests` 使用 `-offlinePosterWall`，搜索两项追加 `-offlineSearch`（仅 Debug，使用临时快照，模拟快慢源和旧接口回退）。仍保留 `-posterWallMock` 供联调。 |
| 工程生成 | XcodeGen（`project.yml`）→ `RRVideo.xcodeproj`（**`.xcodeproj` 可随时重新生成，不要手改**） |
| 构建状态 | 设备版与模拟器版均 `** BUILD SUCCEEDED **`（`CODE_SIGNING_ALLOWED=NO`） |
| 产物 | `RRVideo.app` ≈ 109MB（含 MobileVLCKit 动态框架 1GB 源中的 arm64 切片），`RRVideo.debug.dylib` ≈ 11.7MB |
| 功能完成度 | CMS / Emby / type3（JS 源）/ 搜索 / 详情 / 播放双内核 / 广告过滤 / 设置 / 备份 / 扫码 **已做**；XBPQ **不做** |
| 模拟器状态 | iPhone 18 Pro Max / iOS 27.2 跑通：首页 → 分类 → 详情 → 起播（横屏）→ 设置面板 → 三个 Tab 全链路，11 条 XCUITest 全绿（§8.1.1） |
| 真机状态 | 已签名安装成功（`devicectl` → `App installed`）。首页/内置源/详情已目验；VLC 真机解码、广告代理、AirPlay、PiP 悬浮窗、长时性能仍待验 |

### 一句话说清「还差什么」

> 代码侧主链路已齐且有基础真机证据，当前主要差**真实 type3 源验收 + 播放/投屏深水区验收**（§7.1、§7.4）。

---

## 1. 接手第一步（按顺序做，别跳）

### 1.1 ★ 从零开始（工程已在仓库里，只需要拉依赖）

**`ios/` 已全部入库**（2026-11-25 提交 `26c0c9b`，130 文件 / +10 万行）。新人只需：

```bash
git clone <repo> && cd RRVideo/ios
./scripts/fetch-vlckit.sh       # VLCKit 二进制 233MB → 解压 1GB（唯一不在库的大件）
xcodegen generate               # 生成 .xcodeproj（是生成物，不要手改）
```

★**仓库不携带任何片源**（2026-12-12 结项时剔除）：`BuiltinSources.json` 缺席是正常状态，
`bootstrapIfNeeded()` 找不到文件就静默跳过，App 启动后需要你自己添加订阅地址。
想在本机放一份私有清单：`bash scripts/sync-builtin-sources.sh` 会从 `../harmony-archive/entry/.../rawfile` 合并生成
`RRVideo/Resources/BuiltinSources.json`（该文件已被 `.gitignore` 排除，**不要在仓库里保留**）。

`.gitignore` 已排除：`ios/build/`、`ios/Vendor/`（VLCKit 二进制 1GB）、`xcuserdata`、`*.ipa`、
`RRVideo/Resources/BuiltinSources.json`（含源地址，**绝不能公开**）。
`ios/ThirdParty/quickjs/` 是 **有意入库** 的（MIT，源码才 1.2MB，不入库则构建不可复现）。

★**`ios/Tests/` 必须保留至少一个文件**：它是 `project.yml` 里 `RRVideoTests` target 的 `sources` 路径，
git 不跟踪空目录 —— 目录空掉/被删，`xcodegen generate` 直接报
`Target "RRVideoTests" has a missing source directory`。现在由 `Tests/PlaceholderTests.swift` 占位
（2026-11-26 补，此前一直是个坑：新人 clone 后第一次生成工程就失败）。

### 1.2 拉播放内核

```bash
cd ios
./scripts/fetch-vlckit.sh
# 国内直连会被限速到 ~14KB/s，走代理：
# HTTPS_PROXY=http://127.0.0.1:7890 ./scripts/fetch-vlckit.sh
```

下载 233MB，解压后约 1GB（含模拟器切片，无法裁剪）。**只解压不编译**，几分钟即可。

### 1.3 生成工程 + 编译

```bash
cd ios
xcodegen generate
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build CODE_SIGNING_ALLOWED=NO build
```

`xcodegen` 未安装：`brew install xcodegen`。首次编译约 3–5 分钟（QuickJS + VLCKit 链接）。
`project.yml` 已保存个人 Team 与 iPhone-only 配置；重新生成工程不会丢签名。
`BuiltinSources.json` 是**可选**的本地私有文件（已被 gitignore）：没有它 App 就是空壳，导入订阅地址后才会有内容。

### 1.4 跑回归脚本（不需要模拟器、不需要真机）

```bash
cd ios
bash scripts/adfilter-probe/run.sh      # 广告规则：8 组断言
bash scripts/jse-probe/run.sh           # QuickJS：异步结果 / 动态模块 / 超时
bash scripts/spider-config-probe/run.sh # type3 配置解析与向后兼容
bash scripts/jsspider-probe/run.sh      # type3 全入口 + HTTP 驱动与相对模块
bash scripts/series-probe/run.sh        # 多季合并：季号归一 / 基名 / 保守闸门
bash scripts/classtree-probe/run.sh     # 两级分类恢复 + 分类页筛选器装配
bash scripts/ratings-probe/run.sh       # 多平台评分清洗 / 匹配 / TTL
bash scripts/playback-recovery-probe/run.sh  # 播放重试/换线路/放弃策略
bash scripts/homehero-probe/run.sh      # 首页横幅：系列去重 / 打分 / 类型限量 / 轮转
```

全部必须全绿再动代码。它们直接在 macOS 上编译同一份源码运行，
**是这套工程唯一能自动化验证的部分** —— 改动广告、配置解析、`JSSpider.swift`、`rr_qjs.c`、
`TitleKey`、`ClassTree`、`CategoryFilters` 或 `HomeHeroPicker` 后务必重跑。

### 1.5 真机跑起来

1. Xcode 打开 `RRVideo.xcodeproj` → Target `RRVideo` → Signing & Capabilities → 选你的 Team；
2. 手机开启开发者模式（设置 → 隐私与安全性 → 开发者模式），信任本机；
3. Run。首次会请求「本地网络」权限 —— **必须允许**，否则广告代理与局域网 CMS 源都会失败。

---

## 2. 这个项目是什么，边界在哪

### 2.1 定位

鸿蒙 NEXT 应用 `RR影视` 的 **iOS 等价实现**，私有自用。同一套配置源、同一套交互、同一套内容。
**不是商业产品，不上架。** 这条决定了一堆技术选择（ATS 全放开、私有源、保留去广告）。

### 2.2 三条红线（对外展示时尤其注意）

1. **不带内置源**：`BuiltinSources.json` 不入库（2026-12-12 起连本机生成的也不再随仓库分发）。需要开箱即用就把私有文件放进 App 资源，首次启动自动导入（`AppStore.bootstrapIfNeeded()`）；没有这个文件时 App 是空壳，由用户自己添加订阅地址。
2. **不公开去广告实现细节**，不公开源域名/接口清单。
3. **不作公开分发**：ATS 全放开 + 私有源解析，不具备上架条件，也不该上架。

> 代码内部标识 `tvbox` / `TvBoxConfig` 等**有意保留**（与鸿蒙版一致），不要「优化」成别的名字 —— 配置解析要靠这些字段名对齐 TVBox 生态。

### 2.3 与鸿蒙版的关系

| | 鸿蒙版 `harmony-archive/entry/` | iOS `ios/` |
|---|---|---|
| 角色 | **行为基线**（做什么、怎么反应、文案、阈值） | 独立实现 |
| 可复用 | 业务规则、常量、正则、算法、协议契约 | —— |
| **不可复用** | ArkUI 任何代码、ArkTS 生命周期、`@State`/`@Builder` 陷阱、hvigor 配置 | —— |

一句话：**照抄规则，不照抄代码**。遇到「鸿蒙版这里有个奇怪的 workaround」，先判断它是平台缺陷还是业务规则：
前者的 iOS 版通常不需要（例如鸿蒙 AVPlayer 不接受 `127.0.0.1` 媒体源 → iOS 没这问题），后者必须保留（例如广告过滤的 `abortRatio=0.4` 安全闸）。

---

## 3. 架构：一次点击怎么走到画面

### 3.1 分层

```
UI/            SwiftUI 视图 + 各自的 @Observable / ObservableObject 模型
  │  只依赖 AppStore（全局状态）+ SourceService（取数据）
  ▼
App/           AppStore（全局状态 + 持久化）、AppRouter（单栈路由）、DialogCenter（弹层）
  │
  ▼
Core/          SourceService ──┬── CMSClient      (type 0/1：CMS JSON/XML)
                               ├── EmbyService    (type 4：Emby)
                               └── JSSpider       (type 3：QuickJS 驱动/规则调度)
               NetworkClient / CMSParser / MetaService / PosterStore / Persistence / AdFilter / HLSAdProxy
  │
  ▼
Playback/      PlaybackHost（唯一播放会话）──┬── AVPlayer（m3u8/mp4/m4v/mov）
                                            ├── VLCBridge（MKV/HEVC/DTS 等）
                                            └── AdSkipEngine（兜底跳广告）
```

**关键设计**：`SourceService` 是 **唯一的数据入口**，UI 层从不直接碰 `CMSClient` / `EmbyService` / `JSSpider`。
type3 已在 `SourceService` 的 5 个 `switch` 分支内完成接线，UI 不需要感知协议差异。

### 3.2 核心类型职责

| 类型 | 文件 | 职责 | 别让它干的事 |
|---|---|---|---|
| `AppStore` | App/AppStore.swift | 配置列表、当前源、收藏、历史、进度、设置；变更后原子写快照 | 不持有播放器、不发网络请求 |
| `Site` | Core/Models.swift | 一个源的全部描述（含 type3 的 `driver`/`ext`/`runnable`/`unsupported`） | —— |
| `SourceService` | Core/SourceService.swift | 按 `site.kind` 分发到 CMS/Emby/JS | 不含任何业务逻辑 |
| `CMSClient` | Core/CMSClient.swift | CMS 协议 4 个接口 + 缓存 TTL + 筛选解析 | 不解析播放串 |
| `ClassTree` | Core/ClassTree.swift | **纯函数**：扁平 class 表恢复两级结构、取一级分类/子分类、剔除推荐别名 | 不联网、不碰 UI（`scripts/classtree-probe` 直接编） |
| `CategoryFilters` | Core/CategoryFilters.swift | **纯函数**：分类页二级筛选器的装配（完全由源 filters 决定，不合成） | 不联网、不碰 UI |
| `SeriesSeasons` | Core/SeriesSeasons.swift | **纯函数**：把同系列条目按季号拆成 `SeasonRef`（搜索页/详情页共用） | 不联网、不碰 UI |
| `EmbyService` | Core/EmbyService.swift | 登录、分类、列表、详情、搜索；稳定 DeviceId、400ms 串行闸门 | —— |
| `PlaybackResolver` | Core/SourceService.swift | 把「播放串里的一段 URL」变成真正可播的 `PlaybackSource`（直链判定 / 落地页抽链） | 不选内核 |
| `PlaybackHost` | Playback/PlaybackHost.swift | 全局唯一播放会话：选内核、加载、进度、续播、连播、播控中心 | 不做 UI |
| `PlayerScreen` | Playback/PlayerScreen.swift | 全屏播放器 UI + 手势层 + 顶栏玻璃按钮（返回/倍速/画中画/AirPlay/设置）+ 底部原生进度条 + 横屏侧栏设置 | 不直接操作 AVPlayer |
| `OrientationManager` | App/AppOrientation.swift | 方向锁（浏览竖屏 / 播放器固定横屏）+ 窗口 safeArea/keyWindow | 不管播放状态 |
| `PiPPresenter` | Playback/PiPPresenter.swift | 系统画中画单例：常驻 source 图层 + 起停 + delegate | 只支持 AVPlayer（VLC 物理不可用） |
| `HLSAdProxy` | Core/HLSAdProxy.swift | 本机 127.0.0.1 代理，改写 m3u8 剔广告分片 | 不解析业务 |
| `AdFilter` | Core/AdFilter.swift | 纯函数规则引擎（清单文本 → 剔除结果） | **不联网、不写文件**（所以能脱离 iOS 单测） |
| `PosterStore` | Core/PosterStore.swift | 内存 NSCache + 双池磁盘 + ImageIO 降采样 | —— |
| `MetaService` | Core/MetaService.swift | 豆瓣 suggest/rexxar + 百科兜底，6h 缓存，串行闸门 | —— |
| `JSEngine` | Core/JSEngine/JSEngine.swift | QuickJS 实例封装：`eval(code, filename, timeoutMs)` | 不含蜘蛛业务 |
| `JSSpider` | Core/JSSpider.swift | type3 驱动脚本拼装、五个入口、结果映射与 `__drvKey` 生命周期 | 不改 `host.js` |
| `rr_qjs.c` | Core/JSEngine/rr_qjs.c | C 桥：注入原语 + 事件泵 + ES module + `__lastResult/__lastError` | 有回归脚本 |

### 3.3 三条主链路

**A. 首页 → 详情**
```
HomeView → HomeFeedModel.start(site:allSites:aggregate:)
        → SourceService.fetchClasses / list
        → CMSClient / EmbyService / JSSpider（按 site.kind 分发）
        → [Movie] → PosterStore 异步取图 → 卡片
点卡片 → router.push(.detail(movie, site)) → DetailView → SourceService.detail → Movie（含 playGroups）
```

**B. 详情 → 播放**
```
点选集 → PlaybackHost.shared.start(PlaybackRequest{movie, site, groupIndex, episodeIndex})
       → type3 先 JSSpider.play(flag,id) → parse:1 时走 parses → PlaybackResolver
       → type0/1/4 直接 PlaybackResolver.resolve(episode.url, site:)
       → 选内核：扩展名 ∈ {m3u8,mp4,m4v,mov} → AVPlayer，否则 → VLC
       → 广告过滤第一层：若为 m3u8 且 skipAd → HLSAdProxy.localURL(...) → 用 127.0.0.1 地址加载
       → 加载；AVPlayer .failed → forceVLC=true 自动重载一次
```

**C. 播放中的广告兜底**
```
AVPlayer 周期回调 / VLC 周期轮询 → AdSkipEngine.observe(position)
  → 命中广告区间且收益 > 1s → seek 到区间末尾 + 0.2s
  → 顶部胶囊「已跳过广告 Ns · 撤销」（4s 后消失）
```

---

## 4. 文件地图

> 行数为 **2026-11-28 实测**（56 个 `.swift` / 16,875 行），仅供判断体量，不要当精确断言。
> 判「某文件现在还有没有」一律用 `ls ios/RRVideo/**/`，别信历史段落。

| 文件 | 行 | 职责 | 动它的风险 |
|---|---:|---|---|
| `UI/HomeView.swift` | 1066 | 沉浸 Hero（信息层居中）+ 继续观看 + 媒体类型圆钮（点进分类二级页）+ 海报网格；片源胶囊在系统栏左上 | 中（Hero 定时器、滚动手势） |
| `UI/DetailView.swift` | 965 | 详情页（整图海报头 + 居中标题/评分/播放、右上换季/收藏/换源）、线路/选集、续播标记、相似推荐 | 中 |
| `Playback/PlayerScreen.swift` | 948 | 全屏播放器 UI、手势层、顶栏、原生 Slider 进度条、横屏侧栏设置、安全区手动让位 | **高**（手势必须与控件分层；顶栏 4 秒自动隐藏会从 AX 树消失） |
| `Playback/PlaybackHost.swift` | 877 | 播放会话总控 + type3 `play` 接入 + 方向/PiP 接线 | **最高**（全局唯一，改错全站不能播） |
| `UI/MineView.swift` | 819 | 我的 / 收藏历史 / 设置四页 / 诊断 / 关于 / 备份 | 低（纯 UI，但塞了 6 个页面，改前先搜 struct 名） |
| `App/AppStore.swift` | 685 | 全局状态 + 快照 + 备份包 + 多仓导入/切换 | **高**（快照不兼容 = 老用户数据全丢） |
| `UI/Theme.swift` | 667 | **夜间色板（唯一外观）**、字号、通用组件（PosterCard/SettingRow/ChipView/玻璃层/`GlassCircleButton`） | 中（改色板影响全站） |
| `UI/SearchView.swift` | 556 | 并发搜索、按片聚合（多季各占一行）、左侧节目/右侧片源、按源视图、排序、分页 | 中 |
| `Core/AdFilter.swift` | 521 | 广告规则引擎（**有回归脚本**） | 低（有脚本兜底），但改常量要同步跑脚本 |
| `UI/ConfigListView.swift` | 454 | 配置列表 + 三种添加表单 + 扫码（失败原因内联显示） | 低 |
| `Core/EmbyService.swift` | 435 | Emby 全套 | 中（DeviceId 与限频是硬要求） |
| `Core/HLSAdProxy.swift` | 433 | 本机代理（NWListener） | 中（改错 = 播放直接挂） |
| `UI/SourceManageView.swift` | 404 | 某配置下的片源清单 + **多仓仓库切换**（内联错误） | 中 |
| `Core/RatingsApi.swift` | 395 | IMDb / 烂番茄 / Trakt 评分（**有回归脚本**） | 中（正则很脆） |
| `Core/NetworkClient.swift` | 374 | HTTP、UA、超时、配置解析（明密文/多仓/type3/parses） | 中 |
| `Core/Models.swift` | 344 | 所有模型 + 枚举 + `AppSettings`（自定义解码保兼容） | **高**（模型字段改动要考虑旧快照） |
| `Core/TextUtils.swift` | 335 | 从播放串抽集数、清洗标题、去噪词 | 中（正则很脆） |
| `Core/CMSParser.swift` | 307 | CMS JSON/XML 解析 | 中 |
| `Core/TitleKey.swift` | 298 | 标题归一化（季/语种/括号） | 中（有 series-probe） |
| `Core/HomeHeroPicker.swift` | 257 | 首页横幅推荐（移植鸿蒙 `buildHeroPicks`；**有回归脚本**） | 中 |
| `App/DialogCenter.swift` | 253 | alert / prompt / toast | 低 |
| `Core/JSSpider.swift` | 252 | type3 五入口 + 结果规整 + 播放头 | 中（有离线全链路探针） |
| `Core/PosterStore.swift` | 250 | 海报缓存双池 | 中（文件名哈希勿改） |
| `UI/HomeFeedModel.swift` | 232 | 首页数据模型（单源 + 聚合共用；聚合保留跨源条目） | 中 |
| `UI/QRScannerView.swift` | 234 | 扫码加源 | 低 |
| `Playback/PiPPresenter.swift` | 193 | 系统画中画宿主（AVPlayerLayer 常驻） | 中 |
| `Playback/VLCBridge.swift` | 181 | VLC 内核桥（`canImport` 静默降级坑，见 §6.1） | 中 |
| `Playback/AdSkipEngine.swift` | 177 | 广告跳过执行层（与 AdFilter 配套） | 中 |
| `Core/SourceService.swift` | 165 | 源列表装配 / 可用性判定 | 中 |
| `Core/ClassTree.swift` | 157 | 扁平 class 表还原两级 | 中（有 classtree-probe） |
| `Core/CMSClient.swift` | 145 | 单个 CMS 源的搜索/详情/列表请求 | 中 |
| `Core/CoverApi.swift` | 149 | 封面升清链 | 中 |
| `App/AppOrientation.swift` | 141 | 方向锁（必须刷最顶层已呈现 VC） | **高**（见 §5.23） |
| `UI/RootView.swift` | 146 | 路由分发 / 各 Tab 装配 | 中（加页面要同时改 `App/Router.swift`） |
| `Core/Discovery/*` | ~2600 | 目录层（豆瓣/TMDB/IMDb/AniList + 合并 + 翻译 + 解析） | 高（新增） |
| `UI/TabBarAnimator.swift` | 123 | 二级页 Tab 栏隐藏动画（宿主 VC 必须取祖先） | 中 |
| `UI/ScrollEdgeBlur.swift` | 97 | 沉浸式滚动边缘 | 低 |
| `App/Router.swift` | 97 | `enum Route` 单栈路由 | 中 |
| `UI/SourcePickerSheet.swift` | 100 | 首页片源玻璃 sheet | 低 |
| `Core/Cache.swift` / `MetaCache.swift` | 83 / 53 | 盘缓存 / 元数据缓存键 | 中 |
| `Core/CategoryFilters.swift` | 62 | 分类筛选器装配 | 低 |
| `UI/SplashView.swift` | 51 | 启动页 | 低 |
| `App/RRVideoApp.swift` | 43 | App 入口 + 全局导航栏外观 + `playback.attach(store:)`（★别删这行，§5.45） | **高**（attach 漏掉 = 进度/续播全废） |
| `Core/PlaybackRecoveryPolicy.swift` | 41 | 播放恢复策略（**有回归脚本**） | 低 |
| `Core/SeriesSeasons.swift` | 32 | 季分组 | 低 |
| `Core/RLog.swift` | 26 | `os.Logger` 封装 | 低 |
| `Core/CMSClient/…` | — | 见上：CMS 请求在 `CMSClient.swift`，解析在 `CMSParser.swift` | — |
| `Core/JSEngine/JSEngine.swift` | ~230 | QuickJS Swift 封装 + 资源定位 | 低 |
| `Core/JSEngine/rr_qjs.c` | 445 | C 桥（**有回归脚本**） | 低（有脚本） |
| `Resources/js/host.js` | 428 | TVBox 生态 API（**原样来自鸿蒙版，勿改**） | 高（改了 type3 全废） |

---

## 5. 关键不变量（改了会连环炸）

### 5.1 播放器：全局只有一个 `PlaybackHost.shared`
`AVPlayer` 与 `VLCMediaPlayer` 在同一时刻只能有一个在跑。切内核时必须 `player.pause()` + `replaceCurrentItem(nil)`
或 `vlc.stop()`，否则会出现「两个声音叠着放」。
`stop()` 里必须复位：`isFullPlayerPresented / isPlaying / position / duration / title / episodeTitle / isIdleTimerDisabled / nowPlayingInfo`。

**症状**：退出播放器后状态栏常亮、锁屏还在播、播放器/画中画状态卡住 → 一定是某条路径漏了复位。

### 5.2 `Site.isPlayableSource` 决定一个源能不能点
当前实现：
```swift
var isPlayableSource: Bool {
    runnable && (kind == .cmsJSON || kind == .cmsXML || kind == .jsSpider || kind == .emby)
}
```
`runnable` 由配置解析决定：可识别的 JS 驱动为 `true`，`csp_*` / 无法解析的驱动为 `false`。改这一处会同时影响：
配置列表徽标、首页源选择器、搜索范围、聚合候选集。

### 5.3 快照必须向后兼容
`AppSettings` 用自定义 `init(from:)` + `try? decodeIfPresent` 逐个字段兜底。
新增设置项时**必须**沿用这个写法（给默认值），否则老用户升级后设置全部重置。
`Site` / `Movie` / `AppSnapshot` 同理：新增字段一律给默认值。

### 5.4 海报双池的文件名是哈希，别改
`posters/`（40MB，640px）+ `posters_hd/`（80MB，1200px）。`hit()` 先查 HD 再查 LOW。
改哈希算法 = 全量缓存失效（用户侧表现为「封面全部重新加载、流量暴涨」）。

### 5.5 Emby 的 DeviceId 必须稳定
变了就是新设备，服务端会 403 设备超限。DeviceId 一旦生成就写进 Keychain / 快照，**不要每次启动重新生成**。

### 5.6 广告过滤是两层，第二层不能删
- 第一层 `HLSAdProxy`：清单级剔除，覆盖「AVPlayer 能播的 HLS」。
- 第二层 `AdSkipEngine`：运行时 seek 兜底，覆盖「代理失效 / 非 HLS / 服务端拒绝回环」。

**第一层失败必须自动回退**：`PlaybackHost` 里 `proxyActive` 失败时用上游地址重试一次，并把 `adRetried = true`
防止无限重试。删掉这条回退 = 代理一挂就完全不能播。

**2026-11-27 对照鸿蒙补齐的运行时细节**：
- 鸿蒙 `Player.maybeSkipAd` 会在用户拖动进度时完全不跳；iOS `AdSkipEngine` 新增 `setUserSeeking`，
  进度条拖动开始/结束由 `PlayerScreen` 写入，避免拖到广告区被自动弹走。
- 鸿蒙每秒读一次 `AppState.adSkip()`，关开关立即撤防；iOS 在 AV/VLC 周期回调里读
  `store.settings.skipAd`，关闭时 `adSkip.reset()`。
- 鸿蒙把大清单解析下沉 TaskPool；iOS `AdSkipEngine.prepare` 改为 `Task.detached` 跑 `AdFilter.filter`，
  不再卡主线程。
- 原有参数完全保留：提前 0.5s、落点 end+0.2s、收益 <1s 只记账、最多 30 次、1.5s 冷却、撤销本集不再跳。
- 鸿蒙代理用 LAN IP + token + 自检；iOS 走 `127.0.0.1`（AVPlayer 接受回环），不暴露局域网；
  代理失败仍由 `PlaybackHost` 的 `proxyActive` 安全网回退直连。

### 5.7 `host.js` 是外部资产，不能改
这份脚本来自 TVBox 生态，配合 `lib/*.js` 提供 `req` / `pdfh` / `pdfa` / `pd` / `local` / `joinUrl` 等全局。
改一行就可能让所有 JS 源失效。**要兼容就改 `rr_qjs.c` 或 Swift 侧，别动它。**

### 5.8 `Resources/js` 必须以 folder 引用
XcodeGen 里 `type: folder`。若被当成普通文件组，`js/lib/*.js` 会被压平到 bundle 根目录，
`import('assets://js/lib/cat.js')` 就找不到文件。**症状：type3 报「模块不存在」，但文件明明在包里。**

### 5.9 iPhone 比例与方向
- 首页使用 `GeometryReader` 的可用高度 + 宽高比计算 Hero，不回到某台固定机型的常量。
- 首页**没有顶栏**：搜索与「我的」是原生 `TabView` 的两个页签（影视 / 我的 / 搜索），
  片源胶囊浮在 Hero 左上角，top inset 由 HomeView 自己的 `GeometryReader` 传入。
  ❌ 不要再自绘底部坞或把 Tab 栏做成一排玻璃圆钮 —— 用户明确要求用系统组件。
- 三个 Tab 各自一条 `NavigationStack`（`AppRouter.homePath / minePath / searchPath`）。
  ❌ 不要退回共用一个 `path`，否则切 Tab 会把别的 Tab 的下钻页带过来。
- `OrientationManager` + `RRVideoAppDelegate` 把浏览页锁竖屏；全屏播放器**收紧 mask 到横屏并主动请求**
  （默认横屏，见 **5.23**）。删除 delegate hook 会让详情/首页在横屏进入未适配布局。
- 媒体类型圆钮的视觉身份固定在 `UI/MediaTypeCatalog.swift`；**只有类型色渐变 + 图标，不叠海报**
  （2026-11-26 用户定稿）。想换配色/图标改 `MediaKind.catalog`，不要把 Feed 海报塞回圆钮。
- 详情页与搜索页隐藏了系统导航栏，必须保留 `.edgeSwipeBack { dismiss() }`；
  删除后系统左缘返回手势不会生效。
- `TARGETED_DEVICE_FAMILY=1`，不要再让 Xcode 自动改回 `1,2`（iPad 会触发方向与比例告警）。
- `PosterImage` 必须用 `GeometryReader` 把图片锁定到调用方 frame 后再 `clipped()`；
  第三方源经常把横图/方图塞进海报位，缺这一层会越出卡片边界（实测《当家爸爸的聚会2》）。
  组件本身已拆到 `UI/PosterImage.swift`，行为细节见 **5.14**。

### 5.10 JSON 清洗必须按 Unicode 标量遍历

`JSONCleaner.clean` 要先剥注释、再去尾逗号，全靠「当前在不在字符串里」这一个状态。
❌ 不要用 `for char in text`（`Character` 是扩展字形簇）：`"` 后面紧跟变体选择符（U+FE0F）时
两者会合并成一个 `Character`，`char == "\""` 判不出来，引号状态一翻，URL 里的 `//` 就被当行注释整段吃掉。
实测某个源叫 `️天堂┃采集`（key 以一个 U+FE0F 开头），整份配置直接解析失败，**内置源一个都导不进来**，
界面表现是「还没有片源」——看着像没打包资源，其实是解析器在吃自己。
✅ 一律 `Array(text.unicodeScalars)` + `Unicode.Scalar` 比较；空白判断用 `scalar.properties.isWhitespace`。

### 5.11 媒体类型 = 源分类表的一级分类（2026-11-26 重写）

⚠️ 这一版**推翻了 5.11/5.12 的旧设计**（旧版把源分类按关键词归并成「电影/电视剧/综艺…」几个固定桶）。
用户 2026-11-26 的原话：「媒体类型的解析方式是不是不对啊？按理说应该根据每个源本身的数据动态变化。」

现在的唯一入口是 `MediaTypeEntry.build(from:)`：
1. `ClassTree.normalized(classes)` 先恢复两级结构（纯函数，见下）；
2. 取**一级分类**（`typePid == "0"/空`；整表没有层级才平铺全给）；
3. 剔除「推荐/精选/首页/热门推荐…」这类与 App 自身「推荐」流重复的别名；
4. 剔除 Emby 的 `latest`（它是首页 Feed，不是媒体类型）。

- 圆钮名字**原样用源类名**，不做任何改名/归并。源叫「连续剧」就显示连续剧，源有「邵氏电影」就显示邵氏电影。
- `MediaKind` 已降级为**纯视觉皮肤**（配色/图标）：`MediaKind.visual(for:)` 只按名字挑一套颜色，
  **不参与归并、不决定显示什么**。认不出语义的分类给一套按名字稳定取色的备用配色。
- 分类表为空时**整块不渲染**（加载中显示骨架圆钮），❌ 不要再退回写死清单：
  那会给出当前源根本没有的分类，点进去必然是空页。
- 聚合模式（多源）不显示这一排：各源 typeId 不同，只按名字对齐必然混内容。
- 圆钮**只留类型色渐变 + 图标**，不再叠 Feed 里的真实海报（2026-11-26 用户二次定稿）：
  叠海报会让这排看起来像第二面海报墙，和下方网格抢视觉。海报只属于 Hero 和信息流。

### 5.11.1 首页横幅推荐（`HomeHeroPicker`，移植鸿蒙 `buildHeroPicks`）

首页横幅不是「取推荐流前 12 个」，而是按信号打分后混排（`Core/HomeHeroPicker.swift`）：

1. **候选过滤**：必须有海报、片名非空、备注不是「预告/花絮/片花/片段/抢先/特辑/解读/剪辑/混剪」。
2. **系列去重**：`seriesKey` 归一掉季标记、括号、语种结尾词与结尾年份；
   同一部剧只留**分最高的一季**（先打分排序，再去重；不是保留源站先出现的那季）。
3. **打分**：更新新鲜度（`updateMs`，7 档）> 年份（当年/去年/近三年）> 豆瓣热度（评分人数，只读缓存）
   > 豆瓣评分 > 连载中（「更新至/连载」+0.6）。源站没给更新时间给 1.2 中性分。
4. **同类型限量**：`cap = max(2, ceil(limit/3))`；候选不足时第二轮回补，不硬凑空位。
5. **类型轮转**：最终按 `typeName` 轮转输出，相邻尽量不同类；组内保持分数顺序。
6. **零网络**：豆瓣只用 `MetaService.cached` 的本地快照（`HomeFeedModel.loadHeroRatings`），
   与鸿蒙分工一致。首页轮播每 5 秒换一张，若每张都真查，匿名配额十几秒就会打满。
7. 片单 12 条；评分快照晚到会重算一次，`heroRevision` 保证旧任务不能覆盖新片单。
8. **类型闸门**（2026-11-27）：只收电影/电视剧/综艺/动漫/纪录片；短剧、微短剧、篮球/足球/体育赛事、
   预告/花絮/解说/影评等一律不进横幅。源站没给 `typeName` 时不硬拦。`homehero-probe` 有断言。

⚠️ 改这里必须跑 `scripts/homehero-probe/run.sh`；不要在 `HomeFeedModel` 里退回 `prefix(8)`。

### 5.12 两级结构恢复（ClassTree）与分类页

**为什么需要**：部分 Apple CMS 源的 `ac=list` 只回扁平 class 数组（没有 `type_pid`）。
不恢复层级，首页会堆几十个平级分类；按关键词硬归并又会把源的结构揉碎。
策略与鸿蒙 `common/ClassTree.ets` **完全一致**（两边不要各自演化）：

1. 只在「表里确实缺 pid（≥2 条为空）」时启用，源给了明确父级的分支一律不动；
2. 一级大类名只在**开头连续块**里精确匹配（电影/连续剧/综艺/动漫/…），块 <2 就放弃；
3. 子项按名字关键词归属（动作片→电影、国产剧→连续剧、国产动漫→动漫）；
4. 名字以独立标记开头（体育/赛事/预告/演唱会/4K/两性…）的条目提升为一级；
5. 关键词不命中 → 沿用上一个已归属条目的父级。

**分类页（`UI/CategoryView.swift`）**：点圆钮一律进二级页（不再弹 sheet 选子分类、不再替换首页 Feed）。
- 上方是**独立浮在页面上的单行筛选按钮**（2026-11-26 用户三次定稿）：每个维度一颗 iOS 原生
  `Menu` 下拉（`CategoryFilterMenu`），平时只显示维度名，选中后显示「类型 · 动作片」；选项在系统
  菜单里展开（内联 `Picker`，选中项带原生勾），维度多时整行横滑。
  - **不套卡片**：筛选区下面没有任何底色/圆角容器（用户明确「下方无需放这个底色」）。
  - **iOS 26+ 用系统 Liquid Glass**：`glassEffect(.regular.interactive(), in: Capsule())`，
    整行包在 `GlassEffectContainer(spacing: 8)` 里让相邻玻璃自然融合；选中态用
    `.tint(accent)` + 描边。低版本兜底为实色胶囊（`FilterGlassCapsule`）。
  - ❌ 不要再退回「一个维度一行 + 全部胶囊铺开」，也不要把选项直接铺在页面上 ——
    用户明确要求默认不展示全部筛选项。
- 维度装配见 `CategoryFilters.build`（2026-11-26 六改，**完全源驱动**）：`t`（源分类表的子分类，
  ≥2 个才出）→ 源 `filters` 里的 `by`/年代/地区/语言/字母…（键名映射 `class→t`、`order→by`）。
  **源没给的维度不再本地合成**；源给几个就显示几个，数量多时整行横滑。
- `t` 不放进请求参数，它替换当前 `typeId`（与鸿蒙 `curTid` 同义）；`CMSClient.list` 也会跳过 `t`。
- **必须先把 class 表拿到再取列表**：父类「薄」时要用 children 判断走子类聚合。
  实测漏了这一步，点「电影」只显示 3 部（父类返回 3 条），子分类里的 15 部全丢。
- 父类第一页 <4 条 → 并发聚合子分类（≤10 个）并轮转交错合并（≤60 条），
  与鸿蒙 `listViaChildren` 同策略；结论按 `siteKey#typeId` 记住，翻页不再重复试探。
- Emby 的 `latest` 不参与媒体类型，但分类页本身仍可接收任意 viewId。

### 5.13 首屏两段式渐变（别改回单段）

用户 2026-11-25 明确否掉了两版单段渐变（"渐变特别矮，只有一小部分，很丑"）：

| 版本 | 做法 | 失败原因 |
|---|---|---|
| v1 | 单段压到 96.5% 再跳到 `background` | 过渡全挤在最后 3%（约 17pt），浅色主题下是一道**硬边** |
| v2 | 84pt 黑→background 色带 | 末尾 12pt 仍有台阶（alpha 在 0.55→0.88→1 之间跳） |
| v3 | Hero 内部压到**纯黑**；出图后接一段 **130pt「纯黑单调递减到 alpha 0」**的过渡带 | 渐变本身对了，但首屏被吃掉太多 |
| v4（2026-11-26 上午） | Hero 高 `min(500, max(350, width*1.12))`；过渡带 **88pt** | 海报被裁掉一大截、指示器离媒体类型太远 |
| v5（2026-11-26 晚） | Hero 高 `min(530, max(360, width*1.22))`；过渡带 **56pt**；**指示器移出 Hero**，画在过渡带收尾处；`PosterImage` 竖图**顶部对齐裁切** | ✅ 见下 |
| **v6（定稿，2026-11-26 二次反馈）** | 在 v5 基础上：整块海报**下沉 28pt**（`topShift`），图片用顶部 alpha 遮罩从纯黑淡入（0→30% 高度），片源胶囊跟随 topInset | ✅ 见下 |
| **v7（定稿，2026-11-26 六改）** | 信息层底部留白 22→8、VStack spacing 9→7；过渡带 56→**28pt**；评分固定一行放在简介下方 | ✅ 见下 |

> 注：表里提到「浅色主题」的是当时的判断背景。2026-11-26 起已**统一夜间模式**（见 §5.22），
> 现在整条链路只走黑色分支。

v4 的由来：用户 2026-11-26 反馈「上方的海报墙距离下方的媒体类型空出了一大段」。
实测 430pt 宽的机器上 v3 是 `560(hero) + 130(带) = 690pt`，「媒体类型」被顶到屏幕 76% 处，
首屏一张海报都看不到。v4 是 `482 + 88 = 570pt`（约 61%），网格能露出一排。

v5 的由来：v4 上线后用户连提两条 —— ①「指示条与媒体类型之间产生了很大的间隙」；
②「这个海报也要整体往下挪，我希望把这个海报在高度上尽量显示完整」。
根因是两件事叠在一起：
- **指示器原来在 Hero 图内部、距图底 22pt**，图外又压 88pt **纯占位**渐变带
  → dots 到「媒体类型」实打实 112pt 空白。Hero 从 560 收到 482 后这段进了首屏，非常扎眼。
- **竖版海报在 `fill` + 居中裁切下上下各被切 84pt**（440pt 宽容器放 2:3 竖图要 660pt），
  人物头部经常被切掉一截，看起来像「整张图往上跑了」。
v5 的三处对应改法：指示器挪到过渡带收尾（`heroDotsRow`）；过渡带 88→56；
`PosterImage` 对 hero 模式的竖图改成**顶部对齐**（裁切全落在底部，而底部正好被压黑渐变盖住，
可见区域等于完整海报）。同时 Hero 高度 1.12→1.22 把画面让回来一点。

实测（iPhone 18 Pro Max，1320×2868，440pt 宽）：过渡带可见长度 **52.7pt**（改前 83pt），
「媒体类型」在 **562pt**（改前 594pt），Hero 底边到「媒体类型」共 100pt，其中 53pt 是渐变、20pt 是指示器与间距。

v6 的由来：v5 上线后用户仍觉得「海报位置偏上」，希望「往下挪一点，并在上方做一个过渡的遮罩」。
做法是 Hero 外层高度加 `topShift = 28pt`，海报用 `.padding(.top, 28)` 下移；被让出来的 28pt
就是页面背景（纯黑），所以不会露白。海报本身再用 `mask(LinearGradient)` 做顶部 alpha 淡入
（0 → 30% 高度从透明到不透明），和原来的底部压黑是同一思路、不同方向。
⚠️ 遮罩必须挂在**图片**上而不是页面固定位置：它要跟图一起滚走，否则首页会多一条固定的黑带。
⚠️ 顶部公共渐变（`topAlpha`）只负责胶囊/状态栏垫底，已从 0.50 降到 0.30；
`heroPage` 里原来那条 0.24 的顶部渐变已删除，**不要再加回去**，否则三层叠加会出现一条深色横带。

**别再往上调 Hero 高度**：回到 1.32 倍就会重演「首屏只有一张大图」。

四条不能改的细节：
- **过渡带必须是纯黑 + 单调递减**，不能写成「黑 → background 色」：后者的 alpha 跳变一定留硬边，
  而纯黑 alpha 一路衰减到 0 落到页面上就是背景色本身，任何高度都连续。
- **过渡带首点的 alpha 必须是 1.0（`.black`），不能写 0.98**：Hero 内部最后一点是 alpha 1 的黑，
  0.98 叠在浅色背景上算出来是 RGB≈5、Hero 底部是 RGB 0，大块平面上 5 级差肉眼就是一条缝
  （已用截图逐行采样验证：1575→1593 行出现 +7 的跳变，改后全程 Δ≤3）。
- **过渡带高度写死点数，不写百分比**：Hero 高度随屏宽变，百分比会让它在大屏上被拉长、小屏上挤成线。
- **DOM 顺序必须是 `heroSection → heroFadeBand → heroDotsRow → continueWatching → mediaTypeSection`**：
  过渡带是纯黑落地，放到「继续观看」之后会把卡片压黑一块（改前就是这样）。
- ★**指示器 `heroDots` 不在 `heroInfo` 里**（2026-11-26 移出）：它画在过渡带收尾处，
  距离「媒体类型」约 12pt。v7 已把图底留白收到 8pt、过渡带收到 28pt，只留一行评分的位置。
  颜色必须走 `AppTheme.text`（不再写死白色）—— 它现在落在页面背景上，写死白色在浅底上会看不见
  （现在虽已统一夜间，这条仍要遵守：token 化才经得起以后换皮）。
  只有一张海报时不画点（单点没有信息量，露在页面上像个脏点）。
- ★**`heroInfo` 这一层必须 `.allowsHitTesting(false)`**（2026-11-26）：它虽然只是底部一段文字，
  但 `.frame(height: height)` + `contentShape(Rectangle())` 会把**整块 Hero 变成可点击区域**压在
  TabView 上，横滑手势全被它截走 —— 表现就是「轮播怎么也划不动」。点击进详情由 `heroPage` 自己负责。

### 5.14 海报 `PosterImage`（从 `Theme.swift` 拆出，坑最多）

`UI/PosterImage.swift`，参数：`urlString / cornerRadius / hd / contentMode / heroMode / alts / reportLowRes / onLowRes / onLoadedSize`。
四个用真机问题换来的行为，**删任何一条都会复发**：

1. **失败退避重试**：`for base in candidates { for attempt in 0...2 }`，首轮原 URL，第 2/3 轮加 `_r=n`。
   源站会**负缓存**失败的 URL（同一 URL 再请求也是 404），不换 query 就永远失败。
   退避 500ms / 1000ms。
2. **`alts` 兜底换源**：调用方把同一部片在其它源的海报塞进 `alts`（最多取前 3 个），主 URL 全失败才用。
3. **低清上报 + 升清链**：`isLowRes` 阈值 0.62，**必须按 contentMode 分叉**：
   `.fill` 取 `min(sx, sy)`、`.contain` 取 `max(sx, sy)`（横图铺满竖框时只有一边缩放，取 min 会误判）。
   低清时回调 `onLowRes`，由 `CoverApi` 决定升不清。
4. **`heroMode` 特殊化**：占位是 `Color(red:0.08,green:0.08,blue:0.10)`（不用 skeleton 灰），
   失败**不显示**破图图标，也**不播** 400ms 延迟扫光（首屏大图扫光很出戏）。
5. 回调里改状态**一律 `setTimeout(…,0)` / `Task { @MainActor }`**，在 `onComplete` 里直接写
   `@State` 会触发 "Modifying state during view update"。

### 5.15 豆瓣配额：串行闸门 + 金丝雀 + 落盘

豆瓣匿名配额按 IP 算，**只有十几次**（2026-11-25 宿主机 `curl` 实测：连打 5 次正常，第 6 次开始
返回 `200 + []`，静默约 1–3 分钟恢复）。iOS 版一开始没有防护，症状是「详情页豆瓣分时有时无」。

三条必须保留（`Core/MetaService.swift`）：
1. **串行闸门**：`acquireGate/releaseGate` 让所有豆瓣/百科请求排队，任意时刻只有 1 个在飞。
   并发才是打爆配额的主因 —— 首屏大图 + 详情页 + 海报升清同时来，几个请求同时睡完 0.38s 一起发出去。
2. **金丝雀（`canaryAlive()`）**：`200 + []` 与「确认没有这部片」响应**完全一样**。
   空结果必须再探一次「庆余年」（必定存在），它也空 → 判软限流、静默 3 分钟、**不写缓存**。
   少了这一步就会把"限流"记成"豆瓣没有这部片"，锁死 6 小时（鸿蒙版 2026-10-16 踩过）。
   `lookupDouban` 因此返回三态 `DoubanLookup`（`hit / miss / unavailable`），不要退回 `DoubanInfo?`。
3. **落盘缓存（`meta_v1|`）**：命中存 30 天，只有百科存 6 小时。App 冷启一次就重问一屏，
   不落盘等于每次启动都把配额打满。
4. **首页轮播只读缓存**：`HomeView` 用 `MetaService.shared.cached(movie)`（不联网），
   `enrich` 只在详情页/封面链调用。鸿蒙版是同一分工（`cachedOnly` vs `matched`）。
   改回轮播调 `enrich` → 5 秒一张、十几张，配额十几秒内清零。

### 5.16 多平台评分（IMDb / 烂番茄 / Trakt）

`Core/RatingsApi.swift`，三条渠道各自独立、失败只影响自己：

- **身份识别三层兜底**：① 学习缓存（`titlemeta|`，一次识别永久记住）→ ② 源站片名直连 IMDb 联想
  （中文名也能命中，走 `q` 桶）→ ③ 豆瓣外文名。
- **两层硬护栏**：类型（`TitleCleaner.kindHint`：电影↔`qid=movie`、剧集↔`tvSeries`）与年份（差 >1 年跳过）。
  IMDb 联想对"马登""街头霸王2026"这类中文名会返回完全不相关的片（`Street Fighter` 1994 等），
  没有年份护栏就会显示错分。
- **IMDb GraphQL 请求体里 `title(id: "tt…")` 的引号必须转义成 `\"`**：写成裸引号 → 非法 JSON → 400，
  症状是「联想命中但永远没分」。
- **烂番茄**：搜索页收集 ≤12 条 `/(m|tv)/xxx` 链接，类型匹配排前，逐个页面年份护栏，
  最多试 3 页。年份字段有两种：`"dateCreated":"2026-02-06"`（后面紧跟 `-`，正则**不能**写成
  `([0-9]{4})"`，那样永远匹配不到、护栏形同虚设）与 `"releaseYear":"2010"`。
- **Trakt 是唯一需要凭据的渠道**：`GET https://api.trakt.tv/{movies|shows}/{tt…}/ratings`，
  头要 `trakt-api-key: <client_id>` + `trakt-api-version: 2`。**没填 client_id 就根本不发请求**
  （不是发了拿 401）——凭据在设置页「评分来源 → Trakt Client ID」填，存进 `AppSettings.traktClientId`。
  ★缓存键里**不含 client_id**（它是可后填的选填项）：所以命中缓存时若发现「有凭据 + 有 tt ID +
  缓存里 trakt 为空」，会单独补一枪 Trakt 再返回，否则后填凭据的瞬间永远看不到分。
- **TTL 三层**：全渠道 7 天 / 部分 6 小时 / **全空 30 分钟**。全空存 6 小时 = 「被限流一次 → 这部片一整天没分」。
- `inout` **不能**跨 `async let` 并发写：三条渠道一律「返回 Optional + 统一回填」。

### 5.17 封面升清链 `CoverApi`

顺序（每步都可能提前返回）：① 源站 URL 原地升清（0 网络）→ ② 豆瓣（只认 `matchLevel >= 2`，
且升清后 URL 必须含 `l_ratio_poster`）→ ③ 百科（`confidence >= 2`）→ ④ TVmaze
（唯一候选过阈值；多候选并列**全拒**，"宁可低清，不可张冠李戴"）。

- **每个候选都必须下载成功才换 UI**（`materialize()` 里 `PosterStore.shared.image(...)` 非 nil 才 commit）：
  豆瓣 `l_ratio` 有概率 403/404，拼出 URL 不等于能看。
- **先落盘再换 URL**：换上去是命中的本地文件，解码快、不闪网络等待。
- 首屏大图 `promoteHero` 一个影片只跑一轮，全链失败就清标记（下次进首页还能再试）。

### 5.18 返回手势：只用系统 interactivePopGestureRecognizer（2026-11-28 定稿）

- **当前状态**：全站页面都用系统导航栏，系统返回手势**开箱可用**，没有任何自绘的滑动/拖拽实现。
  三个历史实现（`EdgeSwipeBack.swift` 左缘 26pt 拖拽、`UI/NativePopGesture.swift` 零尺寸 controller
  换共享 delegate、`UI/SystemPopGesture.swift` 重新启用系统手势）**都已删除**；项目里 grep 不到它们。
- **不要再造第二套**：用户 2026-11-27 明确要求「所有返回上级页面的操作都用系统的
  `interactivePopGestureRecognizer`，不需要自己再做一套」。谁再加全屏 `UIPanGestureRecognizer`，
  就会出现「每个页面各挂一份 → 一次滑动被多个 recognizer 各 pop 一次 → 详情页直接回首页」，
  这正是之前那个 bug。回归用例 `testSystemSwipeBackPopsOneLevel` 锁死这条。
- 旧的 `edgeSwipeBack(haptic:)` 与设置页「左滑返回震动」已移除；系统手势没有自定义震动。
- **左滑返回不能触发自动起播**（2026-11-26 用户反馈「详情页左滑返回会自动进播放器」）：
  `DetailView` 的 `.task` 在 `model.load` 之后才执行「进入详情自动播放」，而 `load` 末尾还要拉
  豆瓣/IMDb/烂番茄，耗时以秒计；用户在这段窗口左滑返回时 `.task` 虽已取消，`await` 之后的代码
  仍会继续跑，`playback.start` 就把播放器盖到上一页上。
  现在有三道闸：① 页面退场时 `onDisappear` 把 `isOnScreen` 置 false；② `.task` 在 `await` 后
  检查 `Task.isCancelled && isOnScreen`；③ `play()` 自身拒绝离场后的调用。
  另：`play()` 会把 `didAutoPlay` 置 true，避免手动起播后从播放器返回详情页、`.task` 重跑又弹一次。
  ⚠️ 改自动起播 / 延迟加载逻辑时不要绕过这三道闸；`isOnScreen` 由 `onAppear`/`onDisappear` 成对维护。

### 5.19 设置项形态：多选项一律用菜单 Picker

- 「默认倍速」2026-11-26 改成**单行** `SettingRow` + `Picker(.menu)`，不再是六行平铺 + "已选择"。
  用户原话："采用 iPhone 的多选项选择器来选择，不要采用这种纯页面展示的形式。"
- `SettingRow.Accessory` 为此加了 `.custom(AnyView)`；SettingRow 有几十处调用，**不要改成泛型参数**。
- ★倍速文案用 `%g`，**不是 `%.2g`**：`%.2g` 只保留 2 位有效数字，1.25 会被显示成「1.2×」。
  三处（设置页、播放器标题、播放器倍速条）都已改，新增显示点别再用 `%.2g`。

### 5.20 搜索：两个胶囊并排 + 结果流式上屏

- 「按片 / 按源」不再是独立的一整行 segmented，而是与「默认排序」并排的**同款胶囊菜单**
  （`chipMenu(title:icon:items:)` → `Menu { Picker }`），右侧一行放两个。
- ★`SearchModel.fetch` 必须**每拿到一个源就写 `siteResults[key]`**。旧实现先攒进局部 `merged`、
  等 `withTaskGroup` 全结束才赋值 —— 18 个源里有一个慢，整页就得等它。
  头部在 `isSearching` 时显示「N 个结果 · 搜索中…」，让增量可见。
- 结果按 `TitleMeta.normalized` 聚合成「部」，`siteCount > 1` 显示「N 个片源」。

#### 键盘严格跟随搜索框焦点（2026-11-26 用户要求）

用户原话：「搜索页，如果不是聚焦在搜索框，就应该收起键盘」。收键盘的触发点一共六个，
**漏一个就会出现「手指已经在看结果了，键盘还杵在下面半屏」**：

| 触发 | 实现 |
|---|---|
| 滚动结果/骨架列表 | 两个 `ScrollView` 各挂 `.scrollDismissesKeyboard(.immediately)` |
| 按下键盘「搜索」 | `.onSubmit { focused = false }`（`.submitLabel(.search)` 已有） |
| 点「按片/按源」「排序」胶囊 | `resultsHeader` 加 `.simultaneousGesture(TapGesture().onEnded { focused = false })`（不能用 `.onTapGesture`，会拦掉 `Menu`） |
| 点结果行进详情 | 两个列表的 `Button` 里先 `focused = false` 再 `router.push` |
| 点「加载更多」 | 同上 |
| 切 Tab / 返回上一页 | `.onDisappear { focused = false }`；返回箭头里也加了一次 |

- `scrollDismissesKeyboard` 只**收键盘**，不改 `@FocusState`（模拟器实测：收键盘后
  `focused` 仍为 true，点回输入框会立刻重弹）。
  所以只要有别的路径依赖 `focused`，就必须**同时**写 `focused = false`，否则两边状态漂移。
- `onAppear` 的自动聚焦改成**只做一次**（`didAutoFocus` + `query.isEmpty` 两道闸）：
  旧实现每次 onAppear 都抢焦点，从详情页返回、切回 Tab 都把键盘重新顶出来。
- ★清空按钮（输入框右侧叉）**不再夺回焦点**：键盘已经收起时点叉不该突然弹出键盘。
- 回归：`UITests` 新增 `testSearchKeyboardFollowsFocus`（滚动收 / 点回能重弹 / 回车收 / 切 Tab 收，
  四段都断言 `app.keyboards.count`）。**模拟器首次运行键盘上会压一条「滑动输入」教学气泡，
  它会盖住结果区**，测试里先点掉 `Continue`；拖动起点必须在键盘上沿之上（约 0.52 处），
  写成 0.68 会落在键盘里 → 列表没滚 → 假失败。

### 5.21 片源列表：内置源可改名 / 可删 / 可恢复

- 入口：`片源与配置` 每行右侧的 `chevron` → `Route.sources(configID)` → `SourceManageView`。
  行主体仍是「切换配置」，箭头才是「管理单个片源」——两件事都常用，不做成互斥。
- `AppStore` 新增：
  - `updateSite(configID:siteKey:name:api:searchable:)` —— **`key` 一律不动**：收藏、历史、续播点、
    Keychain 凭据全按 key 关联，改 key 等于把这些数据全变孤儿。
  - `removeSite(configID:siteKey:)` —— 同时清 Keychain；当前源被删就顺位选下一个。
  - `restoreBuiltinSources()` —— 只有用户点「恢复内置源」才调用。
- ★★`bootstrapIfNeeded()` **不再覆盖已存在配置的 `sites`**（旧实现每次启动按 bundle 重写，
  用户删掉的源下次启动又回来）。现在只给旧版本配置补 `builtin://` 标记，`sites` 一律不动。
- ★删空一个配置时**保留空配置**：一旦 `configs` 变空，下次启动又会把内置源整套灌回来，
  用户会以为删除没生效。
- Emby 源的 `api` 是登录结果生成的，**不提供编辑**（改了必然失效）；只允许改名与「参与搜索」。

### 5.22 ★统一夜间模式（2026-11-26 用户定稿，别再恢复日夜双套）

- 用户原话：「不需要日间模式，统一采用夜间模式」。日间色板、`ThemeMode` 三态、`AppearanceView`、
  `Route.appearance`、`AppSettings.theme` **全部删除**，不要以「兼容老用户」为理由加回来。
- 色值三层同时锁死，缺一层都会漏浅色：
  1. `UI/Theme.swift`：`AppTheme` 的 token 直接写夜间值（`background = hex(0x000000)` 等），
     不再有 `adaptive(light:dark:)` —— 它就是过去日夜分叉的唯一源头。
  2. `App/RRVideoApp.swift`：根视图 `.preferredColorScheme(.dark)`。
  3. `Resources/Info.plist`：`UIUserInterfaceStyle = Dark`。**这条不能省**：
     `.preferredColorScheme` 管不到系统级 sheet / 键盘 / 分享面板 / 上下文菜单，只有 plist 能压住。
- 旧快照里残留的 `"theme": "light"` 会被 `JSONDecoder` 当未知键忽略，**不需要迁移代码**；
  但 `CodingKeys` 里也不能再留 `theme`，否则 `init(from:)` 少写一行会编译不过。
- `HomeView` 里原先按 `colorScheme` 分叉的顶部蒙层/柔光已固定为黑色；`@Environment(\.colorScheme)` 已删。
- 验收方式：模拟器 `xcrun simctl ui booted appearance light` 把系统设成浅色，
  再跑 `testHomeFlow` + `testSettingsAndSources`，截图里必须**全黑**、且「我的」页没有「外观」行。

### 5.23 ★播放器：固定横屏 + 系统栏同步 + 独立画中画（2026-11-26 定稿）

历史需求原话：「点击播放默认横屏，且自带横竖屏切换按钮，竖屏下需要显示系统状态栏；
播放界面左上角返回默认不启用小窗模式，小窗模式单独在右上角放置 icon 进入，
且调用 iOS 悬浮窗播放能力来播放」。拆成四件事，各自有坑：

**① 默认横屏**（`App/AppOrientation.swift`）

- 只放开 mask **不等于** 会转屏。iPhone 上 `supportedInterfaceOrientations` 返回
  `.allButUpsideDown` 只表示「允许」，系统仍保持当前方向。必须**主动请求** `requestGeometryUpdate`。
- ★★★**这是本轮最大的坑，连错三轮才定位**（2026-11-26 实测日志）：
  ```
  geometry update failed: 所有已请求的方向均不受视图控制器支持。
  已请求：landscapeRight；受支持：portrait
  ```
  原因不是「发得太早被吞」，而是**发给了错的 VC**：`start()` 时 `fullScreenCover` 还没呈现，
  但更要紧的是 —— `setNeedsUpdateOfSupportedInterfaceOrientations()` 只调了
  `window.rootViewController`。系统问的是**最顶层已呈现**的那个控制器
  （`fullScreenCover` 的宿主），它依旧回答「只支持 portrait」。
  ✅ 正解：`refreshOrientationLock(in:)` 沿 `presentedViewController` 链一路刷到最顶层（深度上限 8），
  **根控制器和每一层 presented 都要刷**。
- `enterPlayer()` **只设 mask、不发请求**；请求由 `ensurePlayerLandscape()` 在
  `PlayerScreen.onAppear` 里发，且**带重试**（0.25s × 4 次，见到横屏就停）。
- ★`errorHandler` **绝不能写 `{ _ in }`**。转屏失败是**完全静默**的：不抛错、不弹窗、界面原地不动，
  只走 errorHandler。把它写成空闭包，等于把唯一的诊断线索扔掉 —— 本轮就是靠它一行日志定案的。
- 用 `.landscapeRight` 不用 `.landscapeLeft`：刘海在左侧，右侧那排按钮（PiP / 旋转 / AirPlay）不受影响。
- 离开播放器（`collapse()` / `stop()`）必须 `exitPlayer()` 回 `.portrait`。
  退出时也会出现一次 `已请求：portrait；受支持：landscapeRight` 的报错，随后自然回正 —— 属正常。
- 验收（模拟器实测通过）：`[ui] 进播放器后 方向=横屏 956x440` / `退出播放器后 方向=竖屏 440x956`。

**② 固定横屏（2026-11-26 五改）**

- **竖屏播放与横竖屏切换按钮已移除**，播放器只允许横屏（mask `.landscape`），
  进入播放立即请求 `.landscapeRight`；退出回竖屏浏览。顶栏不再有 `player-rotate`。

**③ 系统状态栏 / Home 指示条跟控件同步**

- 根部 `.ignoresSafeArea()` 拿**整屏**尺寸，安全区**手动让位**（2026-11-26 第二批改法，见 ⑤）。
  早先「根部不忽略安全区、控件自动落在安全区内」的写法在横屏下失效：
  `GeometryReader` 拿到的是扣掉刘海之后的尺寸，画幅换算与手势映射都会偏。
- 方向判断用几何而不是 `OrientationManager.isLandscape`：`screen.width > screen.height`。
  **旋转动画期间几何和 `interfaceOrientation` 会短暂不一致**，用几何判断不会来回跳。
- 2026-11-26 四改：`.statusBarHidden(!controlsVisible)` + `.persistentSystemOverlays(controlsVisible ? .visible : .hidden)`。
  控件出现时状态栏/Home 指示条一起出现，控件自动隐藏时一起隐藏。
  iPhone 横屏是否绘制状态栏由系统决定（模拟器横屏截图里没有，属系统行为，不是代码隐藏）。
- 控件显隐切换后会延迟 0.35s 重读 `windowInsets`（状态栏出现/消失会改 top inset）。
- 画幅换算（16:9 / 4:3 居中）要用 `screen` 而不是 `geo.size`（根部忽略安全区后两者相等，
  但仍按 `screen` 写，避免将来有人把根部 `.ignoresSafeArea()` 拿掉时静默算窄 27pt）。
- ★**不要拿 `app.statusBars` 断言状态栏**：iOS 17+ 状态栏归 SpringBoard 进程，
  XCUITest 侧 `app.statusBars.count` **恒为 0**（实测竖屏有状态栏时也是 0）。
  判据只能是**导出截图看顶部有没有那条时间/电量栏**。

**④ 独立画中画（`Playback/PiPPresenter.swift`）**

- ★**返回 = 退出播放**（2026-11-26 四改）：`player-back` → `exitPlayback()` → `host.stop()`，
  停止内核、清空 request、收起全屏，**不再回 MiniPlayer/后台**。PiP 是独立按钮，`player-pip` → `PiPPresenter.start()`；
  从 PiP 按「返回 App」仍走 `.rrOpenPlayer` → `playback.presentFull()` 拉回全屏。
- ★★**PiP 只吃 `AVPlayerLayer`**（或 sampleBufferDisplayLayer），这是 `ContentSource` 唯一两种形态。
  VLC 内核是自绘 CVPixelBuffer，**物理上进不了 PiP** —— VLC 下按钮置灰 + 明确 toast，不做假按钮。
- ★★**源图层必须在窗口里且 `isReadyForDisplay == true`**。两个连带约束：
  1. **不能复用播放页那块 `PlayerLayerView`**：播放页一收起，视图连同图层一起销毁，PiP 立刻断。
     所以自建 `PiPHostLayerView` 常驻 key window（2×2 点、`sendSubviewToBack`、不可交互）。
  2. **不能 hidden、alpha 不能为 0**：隐藏图层 `isReadyForDisplay` 恒为 false，
     `startPictureInPicture` 直接失败。用 `alpha = 0.01`，肉眼等于不存在。
- PiP 后台续播依赖：`Info.plist` 的 `UIBackgroundModes = [audio]` +
  `AVAudioSession` 的 `.playback`（`PlaybackHost.configureAudioSession` 已设）。少一样就「退出 App 就停」。
- `canStartPictureInPictureAutomaticallyFromInline = false`：用户没点按钮，切后台不该自己弹。
- delegate 的 `restoreUserInterfaceFor…` post `.rrOpenPlayer` → `RootView` 收 →
  `playback.presentFull()`（重新 `enterPlayer()`，回横屏）。
- 失败原因走 `lastError` + `onChange`，`togglePiP()` 延迟 0.4s 读一次再 toast
  （`startPictureInPicture` 的失败是异步回转的，同步读一定读到 nil）。
  每个 guard 分支都打了一行 `pip unavailable: <原因>` 日志，含
  `status` / `inWindow` / `ready` / `playing` 等上下文 —— 真机排查直接看这几行。
- ★★**模拟器上 `AVPictureInPictureController.isPictureInPictureSupported()` 恒为 `false`**（实测），
  所以模拟器只能验「按钮存在、点击走到 `togglePiP`、给了不支持 toast」；
  悬浮窗真伪**只能真机验**。

**⑤ 播放器 UI 收敛 + 手势分层 + 安全区手动让位（2026-11-26 第二批，用户三连要求）**

用户原话：「播放器界面所有 UI 需要大调一下，很多功能都点不出来」/「我只希望在右下角的设置功能里面
去切换这些杂七杂八的东西，其他内容不需要显示在播放器控件里面」/「不管是横屏还是竖屏，
都要适配系统的导航条和菜单栏」。三件事，三个坑：

**a. 「点不出来」的真因是容器手势吃掉了按钮**

- 旧实现把 `.onTapGesture`（显隐控件）和 `.gesture(DragGesture)`（横滑跳转）**直接挂在 ZStack 上**，
  而按钮也在同一个 ZStack 里。SwiftUI 的手势识别在容器上生效后，视觉在下层的按钮点击
  会被容器抢走 → 表现为按钮时灵时不灵（用户说的「很多功能都点不出来」）。
- ✅ 正解：**手势与控件彻底分层**。最底下铺一层 `Color.clear.contentShape(Rectangle())` 的
  `interactionLayer`，点按 / 双击 / 横滑**只挂这一层**；控件层在上面，不挂任何容器手势。
  层级顺序：`Color.black → videoSurface → interactionLayer → loading/error/hint → controls → AdSkipTipPill`。
- ★`AdSkipTipPill` 旧写法 `.frame(maxWidth: .infinity, maxHeight: .infinity)` 会**整屏吃点击** ——
  它在最上层，人在画面任意位置点一下都被它吞。改成 `.frame(..., alignment: .top)` 只占顶部一条。

**b. 顶栏 / 底部 / 设置（2026-11-26 四改定稿）**

- 播放器控件只保留：左上**返回**、中间标题、右上角**倍速 / PiP / AirPlay / 设置**、
  中央播放暂停、底部**一条原生 `Slider` 进度条**（时间标签在下方）。
  倍速是 38pt 玻璃圆钮，中间只显示倍数，不显示箭头/胶囊。
- **横向拖动进度**：`interactionLayer` 新增水平 `DragGesture`（屏宽映射总时长，拖动时显示进度条与
  时间胶囊）；松手后 `seekHold` 保持目标位置 1s，seek 成功就停在目标，失败/超时才退回真实进度。
- **快进/快退彻底移除**：双击画面改为暂停/播放（`ExclusiveGesture`：双击优先，单击显隐控件）；
  横滑 seek 也删掉。设置页里的快进步长、双击快进两行同步删除。
- **倍速独立成右上角按钮**（`player-speed`，`Menu + inline Picker`），不再放在设置面板里。
- **设置面板**：播放器只允许横屏，设置固定从右侧滑出**侧边栏**（宽约 44%，不动整屏），不再用 `.sheet`。
  内容统一成系统 `Form`：单选项用 `.menu` Picker（线路/剧集/画幅/音轨/字幕/关闭时间），
  开关用 Toggle；与 iOS 设置页同一套交互。
- 顶栏所有按钮（返回、倍速、PiP、转屏、AirPlay、设置）在 iOS 26+ 用系统 Liquid Glass
  （`.glassEffect(.regular.interactive(), in: Circle()/Capsule())`），低版本回退黑圈。
- **系统栏跟控件同步**：`.statusBarHidden(!controlsVisible)` + `.persistentSystemOverlays(...)`；
  控件出现时请求状态栏/Home 指示条，控件隐藏时一起隐藏；横屏是否绘制由系统决定。
- **返回 = 直接退出播放**（`exitPlayback()` → `host.stop()`），不再回 MiniPlayer/后台；
  RootView 的三个 `safeAreaInset` 迷你条与 `MiniPlayerBar` 已删除。PiP 仍由右上角按钮单独控制。
- 底部进度条拖动的**滑块正上方**固定显示「当前 / 总时长」胶囊，位置跟随滑块；
  2 秒一档的拖动预览图在其上方（VLC 没有帧生成器，取不到就不显示）。

**c. 横屏让位不足 —— body 里现读 `windowInsets` 不会重渲染**

- ★★本轮最隐蔽的坑：旋转瞬间 SwiftUI 按**旧窗口**的安全区算一次布局，window 的 insets
  要等转场结束才更新；而 `body` 不会因为「系统 insets 变了」重算。
  于是横屏一直沿用竖屏的 `l=0 r=0` → `padSide` 实际只有 16pt（应为 70pt），
  **左上返回键直接压在刘海下面**（截图实测）。
- ✅ 正解：`@State private var safeInsets = UIEdgeInsets.zero`，
  `refreshInsets(stage:)` 在 **`onAppear`** 与 **`onChange(of: geo.size)`** 各读一次，
  并各自 `+0.35s` 再读一次收尾值。读的是 `OrientationManager.shared.windowInsets`（keyWindow 真实 insets）。
- 两套让位值分开算（数字按实测 insets 定，iPhone 18 Pro Max：竖 `t=62 b=34 l=0 r=0`，
  横 `t=0 b=20 l=62 r=62`，**横屏刘海在侧边，左右都要让**）：
  ```swift
  let padTop    = insets.top    + (landscape ? 6 : 7)
  let padBottom = insets.bottom + (landscape ? 10 : 16)
  let padSide   = (landscape ? max(insets.left, insets.right) + 8 : 16)
  ```
- 验收日志（四段全对，转屏来回各一次）：
  ```
  insets[appear]          t=62 b=34 l=0  r=0
  insets[size 956x440]    t=0  b=20 l=62 r=62
  insets[size 440x956]    t=62 b=34 l=0  r=0
  insets[size 956x440]    t=0  b=20 l=62 r=62
  ```
- 截图判据：横屏返回键离左边缘约 70pt、右侧三个圆钮不再贴边、设置胶囊距底 ≥18pt。

**⑥ 回归点 / 测试坑**

`UITests` `testHomeFlow` 播放段落现在断言：
`player-pip` / `player-back` / `player-settings` / `player-speed` 四个标识都存在；
进播放器后窗口 `956x440`（横屏），且 `player-rotate` **必须不存在**（竖屏播放已移除）；
按 `player-settings` 打开横屏右侧栏、断言「完成」与「画幅」存在 + 截图 `06f-player-panel`；
退出后回 `440x956`、`player-back` 消失且 `player-playpause` 不存在（证明**返回已停止播放**、没有后台小窗）。

- ★★**控制条 4 秒自动隐藏，隐藏时 `player-*` 全部从无障碍树消失**。
  测试里点按钮前必须 `ensurePlayerControls()`（查不到就点一下画面叫回来）。
  不这么做会得到「播放器按钮不存在」的**假失败**。
- ★**不要为了「露出控件」去点画面**：那一下是**切换**，控件本来是显示的，点一下反而把它藏了。
  `05-player` 截图之前什么都不用点。
- 真机额外验：PiP 悬浮窗在 App 退后台后继续播、VLC 下 PiP 按钮 toast、AirPlay。

### 5.24 首屏高清封面（2026-11-26 补齐，对齐鸿蒙）

用户反馈「鸿蒙有首屏海报高清化，iOS 看起来没做到」。iOS 不是没有链，而是旧接线只有
「单张 + 被动触发 + 点与像素混比」三处退化，现已按鸿蒙 `HomeView` / `CoverApi` 补齐：

1. **按影片逐张记**：`HomeView.heroCovers: [movie.id: url]`（替代旧 `heroCoverURL` 单变量）。
   换页/相邻页预加载不会互相覆盖，划回来仍是高清。
2. **预置缓存**：`seedHeroCovers()` 从 `CoverApi.cached`（`cover_v1|`）同步灌入，零网络；
   上次解析成功过的高清，冷启动首帧就能用。
3. **主动预取**：`enqueueVisibleHeroCovers()` 补当前页 + 前后各一张，每次片单/进首页预算 3 张；
   不再等 `PosterImage` 低清上报才启动。低清上报仍会单独触发（插队）。
4. **低清阈值按物理像素**：`PosterImage.isLowRes` 现在把 `geo.size(pt) × displayScale`
   与图片像素比，3x 屏上 640px 图铺 440pt 的比例是 0.48（旧实现按 pt 算成 1.45，
   永远判清晰 → 链不启动）。阈值仍为 0.62。
5. **任务可重试**：每张图独立 `heroCoverTasks`，取消/失败只清任务位，不再出现
   「ID 卡住 → 本次会话永不重试」；`onDisappear` 统一取消在途任务。
6. 源链仍是 `CoverApi` 的 origin 升清 → 豆瓣 → 百科 → TVmaze，候选必须下载成功并落盘才换 URL。
7. **首屏评分行**（2026-11-26 补）：Hero 简介下方用 `RatingsApi.lookup` 取豆瓣缓存 + IMDb/烂番茄/Trakt，
   组件复用详情页的 `RatingBadge` / `RatingChip`；内存 + 7 天磁盘缓存，当前片每次会话只查一次。
   豆瓣仍不发起首页匹配，只读 `MetaService.cached`；全空时整行不渲染。
   - ★评分任务**不挂在 `.task(id: heroKey)` 上**：IMDb/RT 单次 9–14 秒，而 Hero 5 秒轮播一次；
     旧实现每换一张就取消在途任务，永远查不完也写不进缓存（用户反馈「非豆瓣评分很难刷出来」）。
     现在按 `movie.id` 起独立任务，结果写 `heroRatingsCache`，轮播回来直接命中。
   - `RatingsApi.lookup` 的缓存命中不再「部分就 return」：缺 IMDb/RT/Trakt 时继续补查，成功项才覆盖旧值。
   - 品牌标识：IMDb 黄底黑字、🍅 烂番茄影评人、🍿 烂番茄观众、trakt 红底白字；
     ❌ 不要退回 film.fill / checkmark.seal.fill / chart.bar.fill 这类看不出渠道的通用图标。
   - Trakt 仍需设置页填 `client_id`，未填时该渠道静默不显示（不伪造 0 分）。

⚠️ 改首屏封面时不要退回单变量；`heroCovers` 的 key 用 `movie.id`（含 siteKey），跨源不会串图。

### 5.25 工程收整与保洁约定（2026-11-26）

这一批只做收整，**没改功能代码**。留几条长期有效的约定：

- **`scripts/clean.sh` 现在管两侧**：`soft` 只清日志/DS_Store/`swbuild.tmp.*`（**不动增量缓存**），
  `deep` 连 `ios/build` 一起清。日常跑 `soft`，交接前跑 `deep`。★`ios/Vendor` 977MB
  永远不自动删 —— 它是 VLCKit 二进制，重下要代理。
- **三个 `derivedDataPath` 别混**：`build/dev`（真机）/ `build/sim`（模拟器测试）。
  混用会互相踩缓存，出现「找不到模块」这类假故障。
- **`ios/Tests/` 不能空**（§1.1 已详述）。git 不跟踪空目录，目录一空 `xcodegen generate` 就报
  `missing source directory`。现在有 `Tests/PlaceholderTests.swift` 占位，`build-for-testing` 已验证可编译。
- **`ios/build` 里只该有两个子目录**：`dev` 与 `sim`。若出现 `Build/`、`Index.noindex/`、
  `ModuleCache.noindex/` 这类同级残留，说明曾经用 `-derivedDataPath ./build` 直接构建过（旧命令），
  它们与 dev/sim 完全重复，可以直接删（本次清了 707M + 230M）。
- **文档里的地址/端口要当场核实**：本轮发现两处过期事实 —— 远端仓库
  `studyguy/rrvideo` 实为 `Rodgervvv/rrvideo`；代理端口写 `7897` 实为 `7890`
  （且已写进仓库级 git config，不用再加环境变量）。改 git 相关文档前先跑 `git remote -v` / `nc -z`。

---

> **以下 §5.26–§5.47 是逐批改动记录**（按时间倒序追加，共二十二次改动）。
> ★其中提到的 `PageTopBar.swift` / `SystemPopGesture.swift` / `NativePopGesture.swift` /
> `WebKitTransport.swift` / `WebKitProbe.swift` **后来都已删除**（顶栏回到系统导航栏、Cloudflare 方案回退）。
> **判断当前实现请看 §4 文件地图与 §5.1–§5.25**，这一块只用于追溯「当时为什么那么改」。

### 5.26 详情页海报式头部（2026-11-26 七改）

用户给了一张参考图，要求详情页按「整张海报铺满顶部、信息压在渐变上」的方式展示：

- `DetailView.header` 不再用「模糊背景 + 左侧 116×164 小海报 + 左对齐标题」；
  改成 `PosterImage` 整宽 600pt（`heroMode` 顶部对齐裁切），上方 navBar 玻璃按钮浮在海报上。
- 底部渐变从透明过渡到 `AppTheme.background`；信息层**居中对齐**：
  片名 → 星级/豆瓣分 + 年份/地区/类型 → 集数/备注 → 白色胶囊「播放」按钮。
- 播放按钮进入头部后，原来的独立 `actionRow` 删除；`titleBlock` 只保留多平台评分与 Emby 徽标，
  不再重复展示类型/地区胶囊。
- 右上角恢复**收藏**与**换源**两个玻璃圆钮：收藏走 AppStore，换源打开 `SourceSwitchSheet`；分享入口移除。
- 参考图里的 heart/flag 和资源规格行没有对应数据模型，这次不伪造；集数/备注用真实字段拼接。
- 线路切换收进「选集」标题同一行右侧（纯文字 + 下拉，无卡片底色）；简介在选集上方。
- **简介上移 + Apple 风格统一**（2026-11-26 八改）：简介排到选集/季/线路之前；
  季与线路改为系统 `Menu` 行（不再铺自绘胶囊）；选集/简介/相似推荐统一用 `SectionTitle`；
  卡片统一 `AppTheme.surfaceRaised`（简介、季/线路、未选中的集数同一灰度）+ `AppTheme.divider`，
  选中/链接/播放按钮只用 `AppTheme.accent`（品牌橙），评分品牌色只用于评分渠道本身。
  选集标题「N 集」与「选集」同一行右侧，不再用 `SectionTitle` 的副标题换行。
- **详情头图高清**（2026-11-26 七改）：`hdCoverURL` + `CoverApi` 源链（源站升清 → 豆瓣 → 百科 → TVmaze）；
  `seedHDCover()` 先读 `cover_v1|` 缓存，`PosterImage` 的 `onLowRes` 触发 `promoteCover()`，下载成功并落盘后才换 URL。
  与首页 Hero 共用同一套封面链，不再只把源站 270px 海报放大到 600pt。

### 5.27 多季识别与搜索（2026-11-27 九改）

用户反馈：搜索《纸牌屋》只显示一季，详情页也没有多季入口；部分剧集评分刷不出。

- **搜索页（2026-11-27 十改）**：**不合并多季**。分组 key = `seriesKey#seasonOf`，
  「纸牌屋 第一季」「第二季」各自一行；同季跨源仍合并。分组行 badge 只显示片源数；
  点击任意季走普通 `.detail`，详情页再自动发现其它季。搜索页不再生成 `.seriesDetail`。
- **详情页**：`seasonRefs` 状态（入口传入 + 自动发现）+ 右上角玻璃 `detail-seasons` 按钮。
  `SeriesSeasons.refs` 统一按季号排序、同季去重、优先当前源选代表。
  单季入口在 `.task` 开头就启动 `discoverSeasons()`（**不再等 `model.load` 的豆瓣/IMDb/RT**）：
  先搜当前源，拿到 ≥2 季后立刻显示按钮；其余源并发搜索，每返回一个就重算一次，
  不再等最慢源。严格按 `TitleKey.seriesKey` 对齐；搜索页带进来 >1 季时跳过。
- **季菜单（2026-11-27 十四改）**：回到系统原生 `Menu`（Liquid Glass 菜单），但**不用**
  `Label`/`Picker` 的 leading checkmark —— 被选中项只用品牌色 + 半粗体标识，
  所有选项文字左对齐，不会再出现「勾和第一个字对齐、名字被顶开」。
- **评分**：IMDb 联想和 Rotten Tomatoes 的年份硬护栏对「类型已知为剧」放开——
  源站季条目的 `vod_year` 是当季年份，而 IMDb/RT 页面是开播年（如《纸牌屋》2013 首播 vs 第 5 季 2017），
  旧逻辑会把整部剧的 IMDb/RT 评分误杀。电影仍保持严格年份护栏。
- `SeriesSeasons` 是纯 Foundation 文件，`scripts/series-probe` 新增多季拆分断言。

### 5.28 红牛类源详情回退 + 换源列表流式（2026-11-27 十二改）

- **详情播放串兜底**：有些源（红牛《掩耳盗邻 第二季》实测）搜索可用，但 `ac=videolist&ids` /
  `ac=detail&ids` 详情端点会返回空/超时。`DetailModel.load` 在 `groups` 为空时用片名回同源
  `search` 再找同 `vodId`/同名条目，取它的 `vodPlayURL` 重新 `PlayListParser`；成功即清掉错误。
  解析器本身对红牛返回的 `hnyun$$$hnm3u8` + `第N集$URL#...` 已用真实响应验证（10 集 × 2 线路）。
- **换源面板**：`SourceSwitchSheet` 流式搜索，但**只渲染有结果的源**；
  搜到结果的源出现，无结果/失败的源不占列表；全部还在搜时显示「正在搜索可用片源…」。
  当前源结果仍标「当前」。

### 5.29 搜索行双栏 + 全源聚合（2026-11-27 十三改）

**搜索行**：`SearchRow` 改为两栏，左栏只放节目本身（海报/名称/年份地区类型/备注），
右栏放「N 个片源」+ 片源名称列表（最多 3 个）；箭头仍固定在行尾垂直居中，源信息不占箭头位置，选项文字也不会被顶开。

**全源聚合模式**（设置页「聚合首页」开关，`AppSettings.aggregateEnabled`）—— **2026-12-06 已整块移除，以下为历史记录**：
1. `HomeFeedModel.start` 传 `allSites: store.playableSites`，并发取每个源第一页；
2. **只去同源同 vodId 重复**，不再按片名去重 —— 跨源同名条目必须全部保留；
3. `SeriesMerge.merge` 按系列基名合并各源各季，`sourceCount` 反映真实源数；
   聚合网格用 `SeriesCard`，显示「共N季 / N个源」；
4. 聚合模式下首页左上角胶囊改为「全源聚合」入口；点开可关闭聚合，单源模式才显示源列表。
   媒体类型/分类也隐藏（各源分类 ID 不同）；
5. 详情页仍通过右上角「换源」搜索所有源并切换；多季切换用 `seasonRefs`；
   详情简介按实际卡片宽度测量，只有 4 行装不下才出现「展开全部」；
6. 聚合只做首页推荐流，不把各源分类 ID 混在一起（各源分类结构不同，按名字对齐会混内容）。

**边界**：聚合详情入口携带的是每季代表条（当前源优先）；切换源靠 `SourceSwitchSheet` 全源搜索，
不预先把每季的全部源实例塞进路由。这样路由轻、源变化时也不会拿到过期条目。

### 5.30 原生返回 / 统一点击尺寸 / 历史进度 / 启动页（2026-11-27 十五改）

- **详情/搜索左滑返回**：不再用 `EdgeSwipeBack` 的 26pt 热区 + `onEnded`（要松手才动）。
  新增 `UI/NativePopGesture.swift`，在页面里放一个零尺寸 controller，接管
  `UINavigationController.interactivePopGestureRecognizer`，并额外挂一个全屏水平 `UIPanGestureRecognizer`：
  页面任意位置向右滑超过 72pt 即开始原生 pop 动画，不需要从屏幕边缘起手；
  触摸落在横向 `UIScrollView`（筛选器/海报条）时拒绝，避免误触。根页面 stack=1 不会误弹。
  ⚠️**该全屏 pan 已于二十二改删除**（每页一份会一次弹多层，详见 §5.18 / §5.38）；现在只保留系统手势。
- **顶部按钮尺寸**：`GlassCircleButton` 默认 44pt；详情返回/收藏/换源、播放器顶栏、搜索返回
  全部统一到 44×44（Apple 最小点击目标），详情顶栏图标统一 16pt。
- **播放历史**：在进度条下方增加「已看 N 分钟 · P%」；时长未知时只显示分钟。
- **启动页**：使用新 App 图标（`SplashIcon.imageset`），副标题改为「你的私人影院」。

### 5.31 二级页 Tab 栏 / 分类沉浸 / 评分缓存（2026-11-27 十六改）

- **Tab 栏只在一级页**：`RootView.destination` 统一加 `.toolbar(.hidden, for: .tabBar)`；
  详情、分类、设置等所有二级页不再显示底部 Tab 栏，返回一级后恢复。
- **分类页沉浸式**：隐藏系统导航栏，ScrollView 忽略顶部安全区，内容从自定义顶栏下滚过；
  顶部只保留「返回 + 标题」一排悬浮玻璃按钮，页面向下滚动。
- **播放历史**：只在真正起播时记录；`DetailModel.load` 里的 `recordOpen` 已删除。
  历史行显示「已看 N 分钟 · P%」。
- **评分缓存**：`RatingsInfo` 全渠道 7 天、部分渠道 30 分钟、全空 30 分钟；
  缓存命中直接返回，不再每次打开详情都重查缺失渠道（避免反复请求/loading）。
- **评分匹配修复**：`TitleCleaner.kindHint` 先判「片」再判剧集 —— `动画片`/`剧情片` 是电影，
  不能被当成 TV 错配到同名剧（疯狂动物城 → Zootopia+）；TV 剧在 IMDb 联想失手时用 TVmaze
  英文主名再试一次。
- **分类筛选器「只有类型」**：实测无尽/光速/红牛等 CMS 源的 `ac=list|videolist` 响应**没有
  `filters` 字段**，只有源分类表；因此只显示「类型」是正常的，不是解析丢失。源真返回 filters
  时（如 rrmock）会照常显示年代/地区等维度。

### 5.32 详情简介兜底 / 顶栏按钮尺寸（2026-11-27 十七改）

- 红牛《掩耳盗邻 第二季》的简介在 `vod_blurb`，`vod_content` 为空；旧 `CMSJSONParser` 只读
  `vod_content`，导致简介整段消失。现在 `content` 为空时回退 `vod_blurb`；XML 源再回退 `<des>`。
  用真实响应验证：红牛该片能取到 74 字简介。
- 详情顶栏返回/收藏/换源统一 `GlassCircleButton(size: 44)`，图标字号统一 16；换源不再显得偏小。

### 5.33 全局透明导航栏（2026-11-27 十八改）

- 全局 `UINavigationBarAppearance` 改为透明背景、无阴影、白色标题/返回；
  各页面的 `.toolbarBackground(AppTheme.background, ...)` 全部移除。
- 系统导航栏不再出现一条纯黑 title bar 底色；标题和返回按钮直接浮在页面背景上。
- 分类页保留自己的沉浸式顶栏（没有系统导航栏），内容从顶栏下滚动。

### 5.34 播放历史 / 竖屏海报 / 自定义 Tab 动画（2026-11-27 十九改）

- **播放历史只认真实起播**：彻底删除 `DetailModel.load` 末尾的 `recordOpen`；
  进入详情、拉详情数据、自动播放关闭时的加载都不再写历史。只有 `play()` / `PlaybackHost`
  真正启动内核后才 `recordOpen`。
- **详情/全局海报高清**：`CoverApi.materialize` 增加竖屏与最小宽度闸门
  （`requirePortrait` / `minWidth`）；详情与首页 Hero 要求竖屏且 ≥700px，避免把横图/小图当高清。
- **全局非竖屏替换**：`PosterImage` 新增可选 `movie` 上下文；加载到的图若是横图/方图，
  自动走 `CoverApi` 找竖屏版本并替换。海报卡、首页 Hero、继续观看、搜索行、历史、换源结果都传入 movie。
- **Tab 栏动画**：保留系统原生 Liquid Glass TabBar；新增 `UI/TabBarAnimator.swift`
  找到底层 `UITabBarController`，二级页推入/返回时用 UIKit spring 控制 TabBar 的
  alpha + transform —— 隐藏向下收起，出现从底部弹回。不再用 SwiftUI toolbar 的闪现。
- **全局透明导航栏**：`UINavigationBarAppearance` 透明、无阴影、白色标题/返回；各页移除
  黑色 `toolbarBackground`，顶部不再出现纯黑标题栏底色。

### 5.35 豆瓣评分缓存与限流（2026-11-27 二十改）

- `MetaService` 串行闸门最小间隔从 0.38s 放宽到 **1.2s**；豆瓣软限流的静默期从 3 分钟放宽到 5 分钟。
- 豆瓣检索词增加 `TitleKey.displayBase`，季名/`S02` 等写法漏主条目时用基名兜底。
- 缓存保持：豆瓣命中 30 天、未命中 6 小时；不可信结果不写缓存。
  `RatingsInfo`：全渠道 7 天、部分渠道 30 分钟、全空 30 分钟；缓存命中不再重复请求外部评分。
- 实测矩阵：纸牌屋 / 掩耳盗邻 / 怪奇物语 / 三体 / 甄嬛传 / 请回答1988 / 海豹突击队 /
  流浪地球2 / 奥本海默 / 疯狂动物城 / 周处除三害 / 繁花 / 漫长的季节 / 狂飙 / 花开如梦
  均能命中豆瓣；只有确实查不到的片名返回空。

### 5.36 顶栏对齐 / 换季按钮尺寸 / 沉浸式滚动边缘（2026-11-27 二十一改）

用户反馈两句：「每个界面上面这排按钮的位置没有对齐，特别是像返回按钮这种」；
「节目详情页切换不同季的按钮尺寸和其他按钮不一样」。

实测（iPhone 18 Pro Max 模拟器，XCUITest 读取 AX frame）暴露的两个根因：

| 页面 | 改前 | 改后 |
|---|---|---|
| 系统导航栏页（我的/设置…，54pt 栏） | 返回 x=20，中心 y=84 | 基准 |
| 分类页自绘返回 | x=14 → 中心 y=84 但左移 6pt | x=20，y=62，与系统完全重合 |
| 详情页自绘返回 | x=14 | x=20 |
| 详情页换季按钮 | **38pt** 圆（比其它小一圈） | 44pt，与收藏/换源一致 |
| 首页片源胶囊 | x=14，行高 35.7（中心 y=84.2） | x=20，行固定 44pt |
| 搜索页搜索框 | 左右 14pt，高 37 | 左右 20pt，行固定 44pt |

- 新增 `Theme.TopBar`（`buttonSize 44 / iconSize 17 / horizontal 20 / top 0`）与
  `TopBarBackButton`，详情 / 分类 / 搜索的返回全部换成它；所有自绘顶栏统一从这些常量取尺寸，
  以后不要再在页面里写死 14/16/38/44。
- 详情换季 Menu、收藏、换源统一 `GlassCircleButton(size: TopBar.buttonSize)`，图标 17pt。
- **沉浸式滚动边缘**：`UI/ScrollEdgeBlur.swift` 提供两套入口
  - `immersiveScrollEdge()`：系统导航栏页（我的/收藏/历史/设置/播放设置/数据管理/诊断/关于/
    片源与配置/片源列表）。iOS 26+ 用 `scrollEdgeEffectStyle(.soft, for: .top)`，低版本渐进模糊兜底。
  - `customTopBarScrollEdge()`：自绘顶栏页（详情/分类）。**必须用自绘版本**：
    `.toolbar(.hidden)` 之后系统 `.soft` 在 iOS 27 模拟器上完全不画（实测截图空白），
    这里始终用 `UIVisualEffectView + CAGradientLayer` 渐变 mask 自己画渐进模糊。
  - 分类页顶部原来那条 92pt 黑色渐变已删除（跟模糊带叠在一起就是一条黑边）。
- 分类页标题改用柔和投影（不加胶囊/块状底），滚动内容压到下面时仍可读。

验证：临时 XCUITest（已删除）逐页读取 AX frame，四类页面按钮中心统一为 **(42, 84)**；
5 条 UI 回归全绿；9 个离线探针不受影响（本次只动 UI）。

> **2026-11-27 二十四改已推翻本节的「自绘顶栏」部分**：详情/分类改为系统导航栏
> （`ToolbarItem` + 系统返回键），`customTopBarScrollEdge()` 已删除；
> `TopBar` / `TopBarBackButton` 也在二十五改（全站系统栏）中删除。详见 §5.39 / §5.40。

### 5.37 二级页 Tab 栏真实隐藏（2026-11-27 二十二改）

**回归**：§5.34 的 Tab 栏动画上线后，整页截图里分类页/详情页的底部仍露着 Liquid Glass Tab 栏 ——
`TabBarAnimator` 实际从未执行过隐藏。

- **根因**：`configure()` 把 guard 解出的局部 `host` 丢掉，写成了
  `self.hostTabBarController = tabBarController`。后者是 `UIViewController.tabBarController`，
  查的是**祖先链**上的 `UITabBarController`；而 animator 控制器挂在 TabView 内容层，
  祖先链上并没有它 → 赋值恒为 nil → `setVisible()` 每次都在 `guard let tabBar` 处 return。
- **修复**：`self.hostTabBarController = host`。
- **新增回归用例** `testTabBarHidesOnSecondaryPages`（第 6 条 XCUITest）：
  一级页 `app.tabBars` 存在 → 分类页 `count == 0` → 详情页 `count == 0` → 返回分类仍 0
  → 回到一级页 Tab 栏恢复。隐藏完成后 Tab 栏会从 AX 树消失，所以用 count 断言最稳。
- **验证**：单测 33s 通过；截图 `31-category-tabbar-hidden` / `32-detail-tabbar-hidden`
  底部无 Tab 栏、内容可延伸到底；`33-root-tabbar-restored` 显示系统 Tab 栏弹回。
- **收尾全量回归**（rrmock 8799 必须在跑）：6 条 XCUITest 全绿（`** TEST SUCCEEDED **`，
  testHomeFlow 含播放器/横屏/设置面板全链路）；9 个离线探针全绿（adfilter / jse /
  spider-config / jsspider / series / classtree / ratings / playback-recovery / homehero）。
  截图基线一并重刷（见 §8.1 的截图表）。

### 5.38 返回手势只保留系统 interactivePopGestureRecognizer（2026-11-27 二十三改）

**用户反馈**：详情页手势返回「和设置页的二级页不一样，而且会一直回到底，不是只回 1 级」。
用户定稿：**所有返回上级都用系统的 `interactivePopGestureRecognizer`，不再自己实现一套。**

- **根因**：旧实现（§5.18 / §5.30）在每个 destination 上各放一个零尺寸 controller，
  每个 controller 都往**同一个** `navigationController.view` 挂一个全屏 `UIPanGestureRecognizer`。
  已 push 的页面不会销毁，它们的 pan 与 target 都还在；栈深 2 时一次滑动会被两个 recognizer
  各调用一次 `popViewController` → 详情直接回到首页。`didPop` 只拦单个 recognizer，拦不住叠加的。
- **新实现**：删掉全屏 pan 与 `restore()`；`UI/NativePopGesture.swift` 只做两件事：
  1. `gesture.delegate = SystemPopGestureDelegate.shared`；
  2. `gesture.isEnabled = true`。
  共享 delegate 的 `gestureRecognizerShouldBegin` 从手势的 responder 链反查所属
  `UINavigationController`，只有 `viewControllers.count > 1` 才放行 —— 三个 Tab 各自一条
  NavigationStack 也不会串。**全站只有一个手势、一次滑动最多 pop 一层。**
- **行为**：与系统一致——左缘起手、跟手、可中途取消；不再是「超过 72pt 才跳一下」。
  代价是只认左缘（系统行为）；若要「屏幕任意位置右滑」，必须再挂一个 pan，
  但那正是本次删掉的复杂度，**不要再加**。
- **回归** `testSystemSwipeBackPopsOneLevel`（第 7 条 XCUITest）：
  首页 → 分类 → 详情，左缘右滑一次必须停在分类页（`filter-menu-t` 在、`detail-source` 无），
  再滑一次才回首页。
- **验证**：7 条 XCUITest 全绿（`** TEST SUCCEEDED **`，rrmock 8799 在跑）；
  新用例单跑 36s 通过；真机重新构建并 `App installed`。

### 5.39 详情/分类改用系统导航栏，消除转场双顶栏（2026-11-27 二十四改）

**用户反馈**：从观看历史进详情，手势返回过程中会同时露出两组顶栏
（两个返回键 + 收藏 + 换源 + 历史页的「管理」）。

- **根因**：历史/收藏/设置等页用**系统导航栏**，详情/分类用**页内自绘顶栏**。
  系统栏是导航控制器共用的顶层元素，转场时停在原地淡入；自绘栏随页面滑出 ——
  两者在同一位置重叠。系统手势改成跟手后，这个中间态停留更久，所以一眼就看到了。
- **定稿（用户选择：统一用系统顶栏）**：
  - 详情/分类移除 `.toolbar(.hidden, for: .navigationBar)` 与页内 `navBar`；
    改用系统透明导航栏：返回键交给系统，分类标题走 `navigationTitle`。
  - 详情右上角收藏/换源/换季改为 `ToolbarItemGroup(placement: .topBarTrailing)`；
    iOS 26 会把它们排进同一颗原生玻璃胶囊（系统行为，不再是一排独立圆钮）。
  - 顶部滚动边缘改回 `immersiveScrollEdge()`：导航栏重新挂上后，iOS 26 的 `.soft`
    正常渲染，`customTopBarScrollEdge()` 已删除。
  - 返回键**复用系统那一个**：历史 → 详情 → 历史 的转场里只有一条导航栏，
    工具项在栏内交叉淡入淡出，不会再出现两组按钮。
- **测试适配**：自绘 `detail-back` / `category-back` 标识随按钮一起移除；
  UI 回归改为点系统导航栏返回键，页面用稳定标识判断（`detail-source` / `filter-menu-t`）。
  左缘返回手势仍由 `NativePopGesture` 保证（系统栏可见时本身也可用）。
- **不要再做**：详情/分类重新隐藏系统栏并自绘顶栏；`TopBar`/`TopBarBackButton` 已在
  二十五改删除，不要为顶栏另造一套组件（首页/搜索也已并入系统栏）。
- ⚠️ **2026-11-28 二十六改已推翻「按钮进系统栏」**：系统栏的 back button / ToolbarItem
  在互动返回转场里钉在屏幕左侧、不随页面滑动。现在控件改回**页面内**绘制
  （`UI/PageTopBar.swift`），系统栏只显示标题；详见 §5.41。
- **验证**：7 条 XCUITest 全绿（`** TEST SUCCEEDED **`，rrmock 8799 在跑）；真机构建
  `BUILD SUCCEEDED`。本次 `devicectl install` 时设备报 `unavailable`（4016），
  属设备锁屏/离线状态，解锁后按 §3.1 的命令重装即可。

### 5.40 全站顶栏统一为系统导航栏（2026-11-27 二十五改）

用户验收「详情/分类用系统顶栏」后要求：**所有页面都改成这种交互和 UI 设计**。

> ⚠️ **2026-11-28 二十六改**：系统栏按钮在互动返回转场里不跟页面滑动，本节把「首页片源项」
> 等控件放进系统栏的做法已被 §5.41 的**页面内顶栏控件**取代；搜索页的 `.searchable` 保留
> （搜索框需要系统栏交互，且搜索页没有返回键）。

- **审计结果**：带标题/返回键的页面已全部是系统导航栏（我的、收藏/历史、设置、播放设置、
  数据管理、诊断、关于、片源与配置、片源列表、详情、分类，以及各配置/换源/片源选择 sheet）。
  剩下只有两处自定义顶控件，本次一并改掉：
  - **搜索页**：删除自绘搜索行与 `.toolbar(.hidden)`，改系统
    `.searchable(text:isPresented:placement:.navigationBarDrawer(displayMode: .always), prompt:)`。
    `@FocusState focused` 全部换成 `searchPresented`（iOS 17 `searchable(isPresented:)`）；
    自动聚焦、换排序/展示收键盘、滚动收键盘、点空白收键盘行为保持不变。
  - **首页**：左上角片源胶囊从 Hero 内的自绘 `SourcePill` 改为
    `ToolbarItem(placement: .topBarLeading)`（绿点 + 源名，系统玻璃胶囊）；
    聚合模式仍显示「全源聚合」。Hero 布局、44pt/20pt 位置不变。
- **清理**：`Theme.TopBar`、`TopBarBackButton`、`SourcePill` 已无引用，全部删除；
  `customTopBarScrollEdge` 上一批已删除。
- **保留的例外（不是导航页，不要硬套导航栏）**：
  - 播放器：全屏横屏视频控件层，返回/设置/倍速是视频 chrome，不是导航栏；
  - 扫码：全屏相机取景（`statusBarHidden`），改成导航栏会遮住取景；
  - 启动页：无 chrome；
  - 弹层 sheet：内部均已使用系统 `NavigationStack` + 系统栏。
- **测试适配**：搜索输入框在 AX 树里是 `searchField`；新增 `searchInput()` 兜底 textField。
  7 条 XCUITest 全绿（含两条键盘行为用例）；截图 01-home / 07-search 已重刷。
- **验证**：7 条 XCUITest 全绿（含 `testSearchStreaming` / `testSearchKeyboardFollowsFocus`，
  rrmock 8799 在跑）；真机构建 `BUILD SUCCEEDED`；本次 `devicectl install` 时设备
  `unavailable`（4016），解锁/重新插线后按 §3.1 重装。

### 5.41 顶栏控件改为页面内绘制（转场时跟随页面）（2026-11-28 二十六改）

> ⚠️ **二十八改已回退本节**：页面内顶栏控件（`PageTopBar`）全部删除，改回原生共享导航栏；
> 详见 §5.43。保留本节只作为当时的排查记录。

**用户反馈**：分类页触发返回手势时，最上方返回键/标题栏直接贴住屏幕左边、不跟页面滑动；
随着手指右移，它应该和这一层一起走、保留左边距。并补充「所有位置都能复现」。

- **实测定位**（录屏逐帧 + 多组对照）：iOS 26 的系统导航栏是**共享浮层**，
  互动返回转场里 **标题会随页面滑，但 back button / ToolbarItem 钉在屏幕左边不动**。
  依次排除了：自定义透明外观、系统返回键 vs 自绘 ToolbarItem、`contentSwipe` 手势、
  `NativePopGesture` 的 delegate —— 全都照样钉住。结论是系统栏的控件行不参与页面平移。
- **正解**：控件画进**页面自身**，系统导航栏只负责显示标题（不接收点击）：
  - 新增 `UI/PageTopBar.swift`：`pageTopBar { leading } trailing: { … }`
    在页面顶部叠一排 44pt / 20pt 的控件；用「页面安全区顶 − 窗口状态栏高」反推导航栏高度，
    把它向上对齐到系统栏。控件随页面转场平移，返回键保持 20pt 左边距。
  - `PageBackButton` / `PageTopIconButton` 提供统一的玻璃圆钮（44pt，图标 17pt）。
  - `navigationBarNonInteractive()`：系统栏只剩标题，必须关掉它的 hit testing，
    否则会吞掉页面内同位置的按钮点击（实测过：按钮能找到但点不动）。
- **应用范围**：
  - 首页：片源胶囊（页面内玻璃胶囊，随页面滑动）；分类：返回键（标题仍在系统栏）；
  - 详情：返回 + 换季/收藏/换源（全部页面内圆钮）；收藏/历史：返回 + 管理；
  - 设置 / 播放设置 / 数据管理 / 诊断 / 关于 / 片源与配置 / 片源列表：返回。
  - 搜索页保持系统 `.searchable`（搜索框需要系统栏交互，且没有返回键）。
- **系统手势**：隐藏系统 back button 会连带禁用 `interactivePopGestureRecognizer`；
  `UI/SystemPopGesture.swift` 只把它**重新启用**（共享 delegate，栈深 >1 放行），
  **没有自绘 pan** —— 跟手/取消/边缘识别仍是系统的。
- **回归**：新增 `testCategoryBackButtonTappable`（第 8 条 XCUITest）；
  `goBack()` 改为优先点页面内「返回」；左缘返回仍只回一层。
- **验证**：8 条 XCUITest 全绿（含 `testCategoryBackButtonTappable` / 左缘只回一层 /
  Tab 栏隐藏 / 搜索键盘行为）；01/02/03/04 截图按新顶栏重刷；真机构建 `BUILD SUCCEEDED`
  并已 `App installed`（设备解锁后启动；锁屏时 `process launch` 报 `Locked` 属正常）。

### 5.42 首页片源面板改为系统玻璃 sheet（2026-11-28 二十七改）

**用户反馈**：首页换源弹出的片源面板是纯黑色，边界不清晰；往上拖时所有选项底色都会变；
既然能上下拖拽开关，右上角「关闭」多余。要求尽量用 iOS 原生组件/样式。

- **改动**（`UI/SourcePickerSheet.swift`）：
  - 删除纯黑 `.background(AppTheme.background)` 与右上角「关闭」按钮；
    sheet 使用系统 `.presentationDetents([.medium, .large])` + `.presentationDragIndicator(.visible)`，
    靠拖拽开关。
  - 背景改为系统材质：`.presentationBackground { thickMaterial + 固定 60% 黑 }`。
    固定深色是为了压住「材质采样首页海报」导致的展开变色——纯材质在 medium / large
    下会分别采样到海报和黑底，行底色会整体跳变。
  - List 改 `.listStyle(.plain)` + `.scrollContentBackground(.hidden)`，并给**每一行**
    `.listRowBackground(Color.clear)`：默认行背景是固定灰块，sheet 变暗后会和背景形成色带
    （实测：只给 List 加 `.listRowBackground` 不生效，必须逐行加）。
  - 原来的 footer 文案并入「全源聚合」的副标题，避免 footer 自带的一条灰带。
- **保留的原生件**：系统 sheet detents / 抓手 / 圆角阴影 / 原生 Toggle / 原生 Section 头。
- **回归**：新增 `testSourceSheetNativeLook`（第 9 条 XCUITest）：打开面板断言无「关闭」按钮，
  从顶部上拖切到 large detent 并截图；medium / large 底色一致。

### 5.43 回退到原生共享导航栏（2026-11-28 二十八改，用户定稿）

用户观察 iOS 系统 App：**标题和按钮固定在屏幕位置，页面切换时由系统刷新导航项**。
确认这是原生导航栏模型后，决定全站采用它，并把能统一的位置全部统一。

- **撤销页面内顶栏**：删除 `UI/PageTopBar.swift`、`UI/SystemPopGesture.swift`；
  不再有页面内返回键/工具项；顶栏控件全部交回系统导航栏：
  - 首页片源入口 → `ToolbarItem(.topBarLeading)`；
  - 详情换季/收藏/换源 → `ToolbarItemGroup(.topBarTrailing)`（iOS 26 原生玻璃胶囊分组）；
  - 收藏/历史「管理」→ `ToolbarItem(.topBarTrailing)`；
  - 分类/设置/播放设置/数据管理/诊断/关于/片源与配置/片源列表 → 系统返回键 + `navigationTitle`。
  - 搜索页保持系统 `.searchable`。
  - 例外不变：播放器（视频 chrome）、扫码（全屏相机）、启动页、弹层 sheet（内部已是系统栏）。
- **行为**：导航栏固定在屏幕坐标，页面在下面滑动；转场时系统切换/淡入淡出导航项。
  之前「返回键贴住屏幕左边、不跟页面走」**正是该原生行为**，不是 bug；
  上一轮把它改成页面内控件（§5.41）属于自定义视觉，本次按用户要求回退。
- **为什么不会再有「两组顶栏」**：所有页面统一用同一条系统栏；之前的重影来自
  「系统栏页 + 自绘栏页」混用，现在没有自绘栏。
- **测试**：`testCategoryBackButtonTappable` 改为 `testCategorySystemBackTappable`；
  `goBack()` 统一点系统导航栏返回键；9 条 XCUITest 全绿。
- **取舍**：系统栏不随页面平移；这是平台语义。若将来一定要「栏跟页面一起滑」，
  只能走页面内绘制（PageTopBar 方案），二者不可兼得。

### 5.44 搜索只有红牛/百度有结果（ATS 配置陷阱，2026-11-28 二十九改）

**用户反馈**：全站搜索只在红牛、百度两个源出结果，其他源全空；要求对照鸿蒙搜索实现修复。

- **先排除了搜索逻辑**：iOS `CMSClient.search` 与鸿蒙 `CmsApi.search` 一致
  （先 `ac=videolist&wd=`，空则回退 `ac=list&wd=`；JSON/XML 按响应嗅探），
  用同一份 18 源配置在模拟器复现并打点，发现**请求根本没发出去**：
  `量子 / 非凡 / 新浪 / 电影天堂 / 天涯 / 天堂` 等 **HTTP 源**全部报
  `App Transport Security policy requires the use of a secure connection`；
  HTTPS 源（红牛、百度、光速、极速、暴风…）正常。这就是「只有红牛/百度」的原因。
- **根因**：`Info.plist` 同时写了
  `NSAllowsArbitraryLoads = true` 和 `NSAllowsLocalNetworking = true`。
  自 iOS 10 起，只要出现 `NSAllowsLocalNetworking`（或
  `NSAllowsArbitraryLoadsInWebContent` / `…ForMedia`），**`NSAllowsArbitraryLoads` 会被忽略**，
  ATS 回到默认「只许 HTTPS」。鸿蒙没有 ATS，所以同一批源在鸿蒙端正常。
- **修复**：删掉 `NSAllowsLocalNetworking`，只保留 `NSAllowsArbitraryLoads = true`。
  `http://127.0.0.1`（广告代理 / rrmock）与局域网 Emby 仍走 HTTP；
  本地网络权限弹窗由 `NSLocalNetworkUsageDescription` 负责，和这个键无关。
- **验证**：用 18 源配置实测，HTTP 源（量子/非凡/新浪/电影天堂/天堂/极速…）全部返回结果；
  剩下 `无尽`（Cloudflare 403）、`闪电/天涯/索尼/率率`（服务端返回非 JSON/空）属源站问题，
  不是搜索代码问题。9 条 XCUITest（mock 走本机 HTTP）仍全绿。
- ⚠️ 以后加 ATS 子键前先看这条：**不要让 `NSAllowsLocalNetworking` 和
  `NSAllowsArbitraryLoads` 共存**；需要按域放行时改用 `NSExceptionDomains`。

### 5.45 播放历史 / 续播 / 上次看到的集（2026-11-28 三十改）

**用户反馈**：①观看历史没正确记录观看时间；②历史仍显示「已看 x 分钟」，要改成「已看到 mm:ss」；
③详情页要对看过的节目显示「上次看到 mm:ss」（放进播放按钮）并默认选中上次那一集。

- **根因（①③的根子）**：`PlaybackHost` 里定义了 `attach(store:)`，但**全工程没有任何地方调用**。
  `private weak var store` 始终为 nil：
  - `saveProgress` 里 `store?.updateProgress(...)` 永远空转 → 历史里的 position/duration 一直是 0；
  - `start` 里的 `store?.resume(...)` 也永远拿不到 → 自动续播失效；
  - 历史条目只是 `DetailView.play()` 直接 `recordOpen` 建的，position/duration 为 0。
- **修复**：`RRVideoApp` 根视图 `.onAppear { playback.attach(store: store) }`。之后
  saveProgress（每 12s + 退出强制）正常写 `history` 与 `resumes`，续播/默认集也随之生效。
- **历史文案**：`historyProgressText` 改为「已看到第几集，mm:ss」（用 `episodeName`，
  空则「第 N 集」+ `TitleMeta.durationText`）；**不再显示百分比**。
- **详情页**：
  - 播放按钮有续播点时显示「继续播放 · 上次看到 mm:ss」；
  - **已看过的集数在集数按钮右上角打一个小圆点**（历史最后观看集 + 所有有续播点的集）；
    集数按钮上**不再显示**「看到几分几秒」，时间只在选中后的播放按钮里出现；
  - `apply(groups:)` 用历史里的集号选中该集；★修正了旧实现把 `groupIndex` 也设成集号的问题
    （多线路时会选错线路），现在只在当前线路内定位集号。
- **边界**：剩余 ≤10s 视为看完，不写 resume（设计如此），但 history 仍记录位置。
- **回归**：新增 `testPlaybackProgressHistory`（第 10 条 XCUITest）：播放 mock 24s 视频 8s 后退出，
  断言详情按钮出现「上次看到」；落盘检查 history position≈10s、resumes 有续播点。
- **UI 测试隔离**：`AppStore` 在 DEBUG 下识别启动参数 `-resetPlaybackHistory`
  （`HomeFlowUITests.setUp` 固定传入），每次用例启动清空历史/续播，避免上一个用例的进度改变播放起点。
- **验证**：`testPlaybackProgressHistory` 通过；历史实测文案「已看到第01集，00:09」，
  详情播放按钮出现「上次看到」，看过的集数 AX 值为「已看过」；落盘 history position≈10s / duration 24s、resumes 有续播点。
  10 条 XCUITest 全绿；真机已安装并启动。

### 5.46 撤销 WebKit 方案 / 添加源反馈 / 多仓自动首选与切换（2026-11-28 三十一改）

用户定稿：
1. **去掉 WebKit 方案，恢复 URLSession**；
2. 添加片源（TVBox / CMS / Emby）失败时，原因必须当场可见，不能取消弹层后才看到；
3. 多仓配置后**不再让用户先选**，自动用第一个可用仓库，事后可在仓库列表里切换；
4. 修正确认「配置完提示格式不支持」的兼容问题。

- **撤销 WebKit**：删除 `UI/WebKitTransport.swift`、`UI/WebKitProbe.swift`，`CMSClient`
  恢复为纯 URLSession；Cloudflare 挑战源重新变回不可搜（这是预期，方案由用户主动回退）。
- **添加源反馈**：弹层里的错误原来走根视图 `DialogOverlay`，而 sheet 盖在它上面 → 看不到。
  现在 TVBox / CMS / Emby 三个表单都用**表单内联错误条** `FormErrorBanner`；
  成功后先 `dismiss()`，再延迟 0.25s 弹 toast（避免 toast 被 sheet 遮挡）。
- **多仓**：
  - `ConfigEntry` 增加 `repos: [ConfigRepo]?` 与 `repoURL: String?`（可选，兼容旧快照）；
  - `importTVBox` 识别到多仓后**自动逐个尝试前 6 个仓库**，第一个能解析出片源的直接导入；
  - 仓库本身又是多仓时自动展开一层（最多 2 层），子仓名字加「父 / 子」前缀；
  - 新增 `AppStore.switchRepo(configID:repo:)`；`SourceManageView` 顶部新增「仓库」列表，
    当前仓打勾，点其它仓即重新抓取替换片源。
- **兼容性**：仓库 URL 返回 HTML（下载页/导航页）时，不再报含糊的「格式/解析失败」，
  而是跳过它并最终提示「返回的是网页，不是 TVBox 配置」；实测 `xhztv.top/DC.txt`
  前几个仓都是 HTML，自动顺延到「寳盒」（71 个片源 / 9 个可播放）导入成功。
- **回归**：新增 `testAddSourceErrorVisibleInSheet`（第 11 条）：CMS 表单输入 `http://`
  提交后，断言错误文案出现在当前弹层且弹层不关闭。

### 5.47 搜索框保留关键词 / 多仓切换生效（2026-11-28 三十二改）

- **搜索框看不到已输入的关键词**：旧实现所有交互（onSubmit、滚动、点结果行、换排序）都会
  `searchPresented = false`，在 `.searchable(isPresented:)` 下等于**收起搜索框**，关键词随之不可见。
  现在统一改调 `hideKeyboard()`（只 resign 第一响应者），搜索框和关键词保持可见；
  只有离开页面/清空关键词才收起。
- **多仓切换「转一圈就没了」**，三个原因一起修：
  1. `ConfigRepo.id` 原来是 **url**，而多仓里常有「两个名字同一地址」（DC.txt 里
     🚀小盒子 与 菜妮丝线路 都是 tv.菜妮丝.top）→ 重复 id 让 ForEach 渲染/点击错乱，
     改为 `name|url`；
  2. 切换后没有重新选中配置，`activeSiteKey` 可能还指向旧仓的源 → 首页/搜索不刷新；
     现在切完会 `selectConfig(updated)`，把 activeSiteKey 指到新仓第一个可用源；
  3. 仓库返回 HTML 时 `switchRepo` 直接抛「格式不正确」；现在与导入逻辑一致，
     返回**网页**的仓库会明确提示「返回的是网页（下载页/导航页），不是配置」，且错误直接
     显示在仓库列表下方（内联，不等转场）。

### 5.48 仓库目录收整（2026-11-28，不改任何功能代码）

多设备多 Agent 长期维护后，仓库根堆了十几种东西（`HANDOFF.md`、`tools/`、`scripts/`、
`archive/`、`brand/`、`docs/` 三个平台的文档混在一起）。这次只搬文件与改引用，**一行功能代码没动**。

**新布局**（★2026-12-12 再调整：`entry/` 是 hvigor 工程根要求的固定结构，不能拆开重建，
但可以整棵搬 —— 现在它在 `harmony-archive/`，仓库根只剩 iOS 与它的文档）：

```text
RRVideo/
├── ios/            iOS 工程（RRVideo / ThirdParty / Tests / UITests / scripts）
├── docs/           ios/（IOS_PORT_PLAN、搜索实现解析）· archive/ · brand/logo/ · screenshots/ios/
├── scripts/clean.sh  ★跨平台清理（两侧产物一起管）
└── harmony-archive/        鸿蒙（2026-12-12 归档，只读）
    ├── entry/              鸿蒙工程根（ets / cpp / rawfile）—— 结构与 hvigor 要求绑定
    ├── AppScope/ hvigor/ *.json5 hvigorfile.ts .clangd .clang-tidy
    ├── HANDOFF-总览.md       两平台合并时代的交接总览（历史）
    └── docs/
        ├── HANDOFF.md        ★鸿蒙权威交接文档
        ├── HarmonyDocs/      影视仓逆向移植规划 / AbilityKit 评估 / 附录(DoH·审计·核对)
        ├── tools/            jshost_test / ad_filter_check / cover_chain / 图标 / 源合并
        └── scripts/          build.sh / genicon.py
```

**顺带修的真实缺陷**：`scripts/build.sh` 一直是 **CRLF 行尾**（Windows 时代遗留），
`/bin/bash` 读不懂 `fi\r` → 这个「一键构建」脚本其实从来跑不起来。已转 LF 并实测
`BUILD SUCCESSFUL`（17.4s，产物 `entry-default-signed.hap`）。

**搬家的连带改动**：所有脚本的 root 推导（`__file__` 往上几层）、`build_jshost_test.sh` 的
`.cpp` 路径、`clean.sh` 的 `build/jshost_obj`、五份文档的交叉链接、`.gitignore` 头部说明、
`.workbuddy/memory/MEMORY.md` 的入口行都已同步。

**验证**：九个 iOS 离线探针全绿；鸿蒙 `BUILD SUCCESSFUL`；iOS `xcodegen generate` + 编译
`BUILD SUCCEEDED`；鸿蒙 JS 测试台 `01_basic` 用例通过（用例路径 `harmony-archive/docs/tools/jshost_cases/`）。

---

### 5.48.1 鸿蒙归档到 `harmony-archive/`（2026-12-12 结项）

用户要求：「鸿蒙版本暂不更新，先归档。现在暂时只更新 iOS 体系的内容，同时将鸿蒙的项目归档到统一的文件夹里，
不要暴露在顶层根目录」。执行如下（**只搬目录与改引用，不动任何功能代码**）：

- `entry/`、`AppScope/`、`hvigor/`、`hvigorfile.ts`、`oh-package.json5`、`build-profile.json5`、
  `.clangd`、`.clang-tidy` → `harmony-archive/`；`harmony/` → `harmony-archive/docs/`
  （其中 `harmony/docs/` → `harmony-archive/docs/HarmonyDocs/`）；`HANDOFF-总览.md` 一并归档。
- 仓库根现在只剩 `ios/`、`docs/`、`scripts/`、`README.md`、`.gitignore`。
- 连带改动：`harmony-archive/docs/{scripts,tools}` 的 root 推导（多上提一层到仓库根再进归档目录）、
  `clean.sh` 与 `.gitignore` 的鸿蒙路径、`ios/scripts/sync-builtin-sources.sh` 的输入路径
  （找不到本地清单时**安静退出**，不再报错）。
- **鸿蒙版本号保持 1.0.0 不变**（用户明确：鸿蒙暂不更新）；iOS 版本为 2.0.0。

### 5.49 搜索页原生重构（2026-11-29 三十三改）

用户反馈：搜索页「关闭按钮、上下滑、布局间隙的响应都有问题」，要求按现有入口
（首页右上角按钮 → sheet）规划并**尽量用原生组件**重构。

**旧实现的三个病根**（都是自绘/手包造成的）：
1. 搜索框是手包 `UISearchBar`（`.minimal` + delegate），取消键走「delegate → 闭包 →
   sheet dismiss + router 复位」链路，时序竞态 → 关闭按钮响应不可靠；
2. 整页挂 `simultaneousGesture(DragGesture)` 收键盘 —— 与原生滚动手势互相打架 → 上下滑迟滞；
3. 搜索框手工 52pt 高 + 各处手工 padding + 底部 28pt 占位 → 间隙不齐。

**新结构**（`SearchView.swift` 整层重写，`SearchModel` 流式上屏/缓存/分页不动；同日三改定稿）：

| 关注点 | 实现 |
|---|---|
| 搜索行 | **手搭原生组件**：放大镜 + SwiftUI `TextField` + 常驻「取消」文字钮，同一行。★不再用 `.searchable`——它无法跨版本保证「右侧常驻关闭」与搜索框同行（iOS 26.x 会把 toolbar 关闭钮拆到搜索框上方单独一行，即用户反馈的「搜索栏顶部的关闭按钮」；`.automatic` 在 sheet 里又会把搜索框挪到键盘上方）。自动聚焦用 `@FocusState` |
| 关闭 | 右侧「取消」钮聚焦与否**常驻**，点它 = 关掉整个搜索弹窗（`close()`：复位 router.showSearch + dismiss）；下滑手势同样可关。系统导航栏整体隐藏（`.toolbar(.hidden)`），不留空行 |
| 结果区 | 原生 `List`（`.plain` + `.scrollContentBackground(.hidden)`），滚动物理、`scrollDismissesKeyboard` 全系统管理；按源模式用原生 `Section`（自动吸顶） |
| 键盘 | `@FocusState` 一个状态管全部：滚动收键盘、点胶囊收、选中结果收；回车（搜索键）也收 |
| 布局 | 行高归 List、分组头归 Section，搜索行高度自控（Capsule 底 + 11pt 垂直内边距），无手工补差 |

**连带改动**：`RootView` 的 sheet 内容包一层 `NavigationStack`（`.searchable` 必须依附导航栏）；
`testSearchKeyboardFollowsFocus` 的关页步骤改为优先点「关闭」→ 点「取消」收键盘再点「关闭」→
下拉兜底。`SearchRow` 行样式（用户已认可）原样保留。

---

### 5.50 播放器提示规范化 / 投屏专属控件 / 分辨率标签（2026-11-29 三十四改）

用户三点要求：①提示规范化（该弹窗弹窗、该 toast toast，别放屏幕正中被播放键挡住）；
②投屏时用**投屏专属控件**，不复用普通播放器；③解析出片源后展示当前片源分辨率。

| 项 | 实现 |
|---|---|
| 提示规范化 | toast（换线/重试/投屏提示/PiP 提示等）统一移到**顶栏下方**一条线，与广告跳过胶囊共用一个顶部堆叠（`PlayerScreen` 顶部 VStack），不再放屏幕正中；时长 0.65s → 2s（「已切换到线路2」读不完）。**播放失败（自动恢复用尽）改系统 `.alert`**：重试 / 切换线路（`host.canSwitchLineManually` 条件显示）/ 返回；自绘 `errorOverlay` 已删。两个 alert 必须挂在**不同 view 节点**（同一节点两个 `.alert` 会互相顶掉）—— 失败 alert 挂外层、AirPlay 提示 alert 挂 ZStack 链 |
| 投屏专属控件 | `host.isExternalPlayback == true` 时 `PlayerScreen` 整体切换为 `castScreen`（遥控器页，2026-12-01 三改）：**返回**=结束播放、标题/集名/分辨率、大播放暂停键（三态）+ 下方一句「正在通过 AirPlay 播放」（无图标）、**底部进度条回到本机播放的位置**（拖动中不回写，松手才 seek）、广告跳过胶囊与 toast 在顶部浮层；右上角=**系统路由选择器 + 设置按钮**（与正常播放同一个 `showPanel` 面板，投屏时隐藏「画幅」分组）。**「断开投屏」按钮已删除**（`disconnectExternalPlayback` 一并删除）—— 断开/换设备统一走系统路由选择器 |
| 分辨率标签 | `PlaybackHost.resolution`：AV 从 `item.presentationSize`（readyToPlay + 时间观察者逐拍兜底，HLS 常要首帧才非零）；VLC 从 `player.videoSize`（`VLCBridge.videoSize` 新暴露，进度回调里逐拍兜底）。`resolutionLabel(from:)`：短边 2160→4K / 1440→2K / 1080 / 720 / 480 / 其它「NP」，竖屏按短边算。换集清空重算。展示：播放器顶栏集名旁的小胶囊 + 投屏遥控页标题旁 |

---

### 5.51 全局提示规范化 / 播放器状态行 / 网速显示（2026-11-29 三十五改）

用户两点要求：①全 App 的报警/提醒/提示统一样式并分级（toast / 弹窗 / 通知），适配多场景与横竖屏；
②播放器最上方显示时间与电量（控件设置里给常驻开关）；③加载/卡缓冲时显示网速（正常播放不显示）。

**提示三级体系**（规范写在 `DialogCenter.swift` 头部注释，改提示前先读）：

| 级别 | 形式 | 用在哪 |
|---|---|---|
| toast | 全局唯一 `ToastView` 胶囊（`Theme.swift`，level: info/success/warning 决定图标与配色）——页面底部居中（`DialogOverlay`）、播放器顶栏下方（`PlayerScreen`），2.2s 自动消失 | 瞬时无需决策：已复制/已切换/画中画不可用… |
| 弹窗 | **系统 `.alert`** —— `DialogCenter.showAlert`/`confirm`/`showPrompt` 统一托管（`DialogOverlay` 内两个 alert 挂**两个不同视图节点**，同一节点挂两个会互相顶掉）；`AlertItem` 动作上限 2 个（静态 builder 限制，当前用满 1~2 个） | 需要决策：删除确认/导入确认/重命名输入（TextField 内嵌系统 alert）/播放失败（PlayerScreen 原生 alert） |
| 通知/状态纽 | 页面内持久胶囊（`AdSkipTipPill`、投屏徽标） | 持续状态：广告跳过中/正在投屏 |

- 自绘 `AlertCard`/`PromptCard` 已删 —— 系统 alert 自带横竖屏/深色/动态字体/VoiceOver 适配。
- 播放器（fullScreenCover）会盖住 RootView 的 `DialogOverlay`：播放器内 toast 由 `PlayerScreen`
  用**同一个 `ToastView`** 自渲染（顶部），PiP 提示等已从 `dialogs.showToast` 改为 `showHint(level:)`；
  `PlayerScreen` 不再依赖 DialogCenter。

**播放器状态行（`PlayerStatusRow`）**：
- 播放器里系统状态栏**始终隐藏**（`.statusBarHidden(true)`，此前是跟控件同步显隐），
  时间/电量改由自绘状态行固定在顶部中央 —— 横竖屏同一位置，Home 指示条仍跟控件同步。
- 电量：`UIDevice.isBatteryMonitoringEnabled` + `batteryLevelDidChange/batteryStateDidChange` 通知；
  充电/满电显示 bolt 符号。时间：`TimelineView` 30s 刷新。
- 常驻开关：`AppSettings.playerStatusPersistent`（默认关）→ 播放设置「画面与声音 → 常驻时间与电量」。
  开 = 控件隐藏后状态行仍在；关 = 跟控件一起隐。投屏遥控页始终显示。
- 控件激活时状态行末尾自动追加**网速**。

**网速（`PlaybackHost.speedText`）**：
- AV：按 `AVPlayerItem.accessLog` 的**累计媒体字节数差分**算真实视频下载速度
  （`numberOfBytesTransferred` / 采样间隔，不是手机全局网速；首拍用 `observedBitrate` 兜底）；
- VLC：`VLCMedia.statistics.inputBitrate`（字节/秒，`VLCBridge.statisticsSpeedText`，注意 media 引用要自己留存）；
- 采样：`timeObserver` 1 秒一拍 + watchdog 2 秒兜底；**从进入播放器（解析/起播）就开始采样**，
  不依赖真正开播。每次 `loadCurrentEpisode` 重置差分基线。
- 显示：状态行固定在播放器最上方，**进入播放器即显示**时间、电量、网速；控件隐藏后只有开启
  「常驻时间与电量」才保留。**正常播放且控件隐藏时不显示**。
- 中央播放键三态（2026-11-29 三十八改）：`isLoading` → 系统转圈；否则按 `isPlaying` 显示播放/暂停。
  起播/卡缓冲不再额外叠加居中转圈。

---

### 5.52 搜索栏玻璃质感 + 顶行重叠（2026-11-29 三十六改）

用户反馈：手搭搜索行的「放大镜 + TextField + 半透明胶囊」不是原生液态玻璃，且搜索行与上方横条重叠。

**最终改法（只动 `SearchView.swift`）**：
- 新增 `SearchGlassCapsule` ViewModifier：iOS 26+ 用系统 `glassEffect(.regular.interactive(), in: Capsule())`，
  iOS 17–25 用 `.ultraThinMaterial` + `AppTheme.glassThin/glassLine` 兜底；搜索框与「取消」按钮
  都套用，聚焦/非聚焦同行常驻。
- 顶行 padding `.top 6 → 24`。sheet 的 drag indicator 浮在 safe area 内且不占布局，12pt 时
  截图仍压线；24pt 实测完全分离。搜索框与取消钮统一 `minHeight: 44`。
- 交互不变：FocusState、点取消关整个 sheet、下拉关页、流式搜索、List 滚动物理全保留。
- ★不要改回 `.searchable`：iOS 26.x 会把 toolbar 取消钮拆到搜索框上方一行（被用户否决）。

**SDK 依据**（只读调查核实）：`glassEffect` 声明在 SwiftUICore.swiftinterface:3082-3086（iOS 26+）；
UIKit 有 `UIGlassEffect`（iOS 26）；不存在公开 `liquidGlass` API；UISearchBar 的玻璃由系统上下文
自动给、无强制开关。

**验证**：`testSearchStreaming` + `testSearchKeyboardFollowsFocus` 2/2 通过；xcresulttool 导出截图
（`20-search-landing`、`23-search-done`、`25-search-keyboard-after-scroll`）确认 drag indicator 与
搜索行分离、两枚玻璃胶囊一致。

---

### 5.53 占位底色 / 菜单 / 圆角统一为 iOS 标准（2026-11-29 三十七改）

用户要求参考 iOS 原生设置页（分组卡片底色、圆角 10–14pt）统一全项目占位底色、菜单与圆角。

**`Theme.swift` 设计令牌（单一真相源）**：
- 底色改用 UIKit 系统分组色（App 强制 dark 自动取深色值）：`background = .systemGroupedBackground`、
  `surface = .secondarySystemGroupedBackground`（卡片）、`surfaceRaised = .tertiarySystemGroupedBackground`
  （控件/胶囊高一级）；旧名保留兼容，另加语义别名 `groupedBackground/groupedCard/controlBackground`。
  `divider = .separator@0.35`、`skeleton = .tertiarySystemFill`。
- 圆角阶梯：`radiusCard=12`（分组卡）、`radiusControl=10`（输入框/按钮）、`radiusPanel=14`、
  `radiusBadge=4`（小徽标/骨架文字条）、海报继续 12；`Capsule` 保留给药丸。
- 设置列表：`SettingRow` 用 44pt **最低**行高 + 左右 16pt 内边距（上下仍保留 13pt padding，
  主副两行的选项会自然增高，不能改成固定 44）；`RowDivider` 0.33pt（1/scale）+ 50pt 缩进；
  `SettingsGroup` 用 `groupedCard` + 12pt 连续圆角——MineView(17 处)、ConfigListView、SourceManageView、
  PreferenceView 的调用点自动受益，无需逐页重写。
- 调用点令牌化：`ConfigListView`/`DetailView`/`SourceManageView`/`MineView`/`HomeView`/`SplashView`
  的写死圆角（3/6/9/10/14/20）与半透明底色换成 token；Toast 黑胶囊与既有 Liquid Glass
  组件（GlassCircleChrome 等）不变。SearchView 的 chipMenu 按任务边界未动（与 CategoryView
  的玻璃菜单外观差异是已知遗留）。

**验证**：模拟器 BUILD SUCCEEDED；XCUITest `testSettingsAndSources` + `testTabBarHidesOnSecondaryPages`
2/2 全绿；截图目视确认「我的」页卡片为系统深灰分组底 + 12pt 连续圆角，橙 accent 未变。

---

### 5.54 设置重组 / 播放器面板收拢 / 首页切换片源（2026-11-29 三十八改）

用户四点：①播放器中央键接管加载图标（加载/播放/暂停三态）；②网速从进入播放器就显示且必须是
**当前视频的下载速度**；③连播/续播/跳广告等播放开关多处重复，只留一份，且大部分播放设置要在
播放器面板里实时调；④首页左上角「片源设置」改「切换片源」：只选首页源、打开即测速排序、
不可用源收起进二级页。设置页也按用途重新归类。

**设置页结构（`MineView.swift` SettingsView）**：内容与推荐（海报墙首页、TMDB 令牌、Trakt）→ 播放（只留
「播放偏好」入口）→ 片源（片源与配置入口、搜索源数量、聚合源数量、并发检索数）→ 数据与其它。
- 连播/续播/跳过广告/本机过滤代理/投屏关闭广告过滤/常亮/常驻时间电量**全部收进播放器
  `PlayerSettingsPanel`**（播放行为 + 显示两组），设置页不再有同名开关。
- `PlaybackSettingsView` 改名「播放偏好」，只留「起播」（默认倍速、进入详情自动播放）与「画面」
  （高清海报）。
- 「源体检」4 个体检开关迁到 `ConfigListView`（片源与配置页）底部；其中 `probeOnWiFiOnly`
  已真正接线（片源列表测速 + 源管理手动测速都会在蜂窝下跳过 T2 抽样吞吐）；
  `sourceProbeOnForeground` / `autoSourceFallback` 目前仍是预留字段（无业务读取）。

**播放器三态 + 网速**：见 §5.51 更新。普通播放页的状态行是 ZStack 里**唯一常驻实例**
（控件可见或开启常驻时显示，`controls()` 用 `statusRowHeight` 等高占位让位）；投屏遥控页
`castScreen()` 保留自己的状态行。网速用 `accessLog.numberOfBytesTransferred`
差分，watchdog 从 `start()` 起 2 秒兜底采样。

**首页「切换片源」（`SourcePickerSheet.swift` 重写）**：
- 标题「切换片源」，删除全源聚合开关与配置管理出口（聚合开关在「设置 → 内容与推荐」）。
- 标题下方搜索框只按**片源名称**做本地模糊筛选（`localizedStandardContains`），不发网络请求；
  不可用二级页也沿用同一筛选词。
- 新增 `SourceListModel`：先用 `SourceHealthStore` 缓存出可用/不可用两组并排序；后台按
  `settings.searchConcurrency` 限并发跑 `SourceProbe` T1 延迟，可播 CMS 源再跑 T2 吞吐
  （缓存新鲜则跳过 T2）；每个结果回来即更新行、重排，失败源**立即移入不可用组**。
  排序：吞吐降序 → 延迟升序 → 健康分降序 → 原始顺序。
- 可用行显示测速摘要（KB/s 或 MB/s + 延迟），当前源打勾；点击选中并关闭 sheet；
  若当前是聚合模式，选单源会同时关闭聚合。
- 「不可用片源（N）」是二级页入口：展示原因与上次测速；**每行有「选用」按钮可强行选用**
  （2026-11-30 用户改稿，覆盖此前「只读不操作」）——`AppStore.selectSite(_:force:)` 跳过
  结构不可运行的拦截，选死源后首页会显示 加载失败+重试，后果由用户自担。
- sheet 关闭时取消在途探测；`.task` 挂在 NavigationStack 上，避免进二级页返回后重新测速。

**状态行闪烁修复（2026-11-30）**：开启「常驻时间与电量」后切换控件显隐，旧实现是
controls 里的状态行淡出 + 另一个新建的状态行淡入，新实例的 `@State` 电量先回到 -1，看起来闪一下。
现在状态行只保留 **ZStack 里唯一常驻实例**（`controlsVisible || playerStatusPersistent` 时显示），
controls / castScreen 用 `statusRowHeight` 等高占位让位，不再重建。设置页三个数量项的副标题
也去掉了「（当前 N 个）」重复信息（右侧 value 已显示）。

**详情页换源搜索（2026-11-30）**：`DetailView.SourceSwitchSheet` 的搜索框改为筛选**片源名称**
（`localizedStandardContains`）；换源检索词始终是当前节目名 `movie.name`，输入框不再触发网络搜索。
首页切换片源的搜索框同样只筛片源名，二者行为一致。

**播放键加载态彻查（2026-11-30）**：旧实现 `isLoading` 在 `replaceCurrentItem` / `vlc.load` 之后
立刻清掉，只覆盖「解析地址」的极短窗口；失败自动换线重载、手动重试、AirPlay 代理重载、
媒体服务重置等路径都没把它撑到真正就绪，所以中央键会闪回播放/暂停图标。
现在：
- `isLoading` 一直保持到 AV `item.status == .readyToPlay`（KVO 用 `[.initial,.new]`）
  或 VLC `onPlayingChanged(true)` 才清除；VLC 的 opening/buffering 由新增的
  `VLCBridge.onBufferingChanged` 驱动 `isBuffering`。
- UI 统一读 `PlaybackHost.isPreparingPlayback`（`isLoading || isBuffering`）：
  中央键/投屏键转圈、禁点，无障碍 label「加载中」。
- 所有恢复入口（`handlePlaybackFailure` 重试/换线、`switchToNextLine`、手动重试/切换线路/
  原生内核重试、AirPlay 代理重载、媒体服务重置、换集/选集 `beginEpisodeLoad`、`start`）
  都会**同步**置 `isLoading = true`，失败放弃/停止时清 false。
- watchdog 增加「加载超时」兜底：`isLoading` 超过 45 秒仍没 ready/playing 就清闸门并走恢复策略，
  防止 VLC 一直 opening 时中央键永久转圈。

**测试**：`testSettingsAndSources` 改为点「设置」Tab、找「播放偏好」；`testSourceSheetNativeLook`
增加「切换片源」标题断言。★UI 测试必须先在 `ios/` 下启动 `python3 scripts/rrmock/server.py`
（8799），否则首页加载失败、媒体类型入口不存在（2026-11-29 本批踩到）。

**片源可用性误判修复（2026-11-30）**：用户反馈「首页正常加载、能播放的源却出现在不可用列表」。
三个根因与修复：
1. `SourceHealthStore.recordSuccess` 只清失败计数、**不清 demotedUntil**——源被降权后即使
   一直成功也判 demoted。现在成功即解除降权（demoteCount 保留用于下次退避档位）。
2. 当前选中源（`store.activeSiteKey`）永不进「不可用」：它正在给首页供数，健康库的降权
   必然是历史误伤。`SourceListModel.reload` 增加 `activeSiteKey` 参数做豁免。
3. `SourceProbe.probeLatency` 只认 `ac=list` 的 class，只支持 videolist 的正常 CMS 被误杀；
   现在 class 为空时退回 `ac=videolist&pg=1` 再试一次（对齐 `CMSClient.fetchClasses`）。
另：type4 修复见上文（NetworkClient 按 CMS 解析）；JS/Emby 不再走 CMS 探测
（`SourceListModel.probe` 按 kind 分流，`probeSkipped` 行显示「· 不支持测速」、保持原顺序排在
CMS 源之后；`SourceManageView.retest` 同步只探 CMS 源）。

**片源列表性能（2026-11-30）**：`SourceManageView.siteSection` 的 1000+ 行从 SettingsGroup
（普通 VStack 一次性全建）改为 LazyVStack 惰性构建；首页切换片源面板同样 LazyVStack +
探测结果 300ms 批量刷新（一次 rank 替代 N 次逐条排序）。

**验证**：模拟器 BUILD SUCCEEDED；`testHomeFlow` / `testSettingsAndSources` /
`testSourceSheetNativeLook` / `testTabBarHidesOnSecondaryPages` 全绿（rrmock 在跑）；
2026-11-30 状态行闪烁修复后 `testHomeFlow` + `testSettingsAndSources` 再次 2/2 全绿；
签名包装机。

**★2026-11-30 真机「任何视频都播不出来」定位（分享页相对路径）**：第二台 iPhone
（iOS 26.6.2，iPhone 15）上所有视频都失败，同源同片在 iPhone 15 Pro Max 上正常。
取证路径（记住这一套，比猜快得多，且**系统日志归档在非 root 下拿不到**）：
- `devicectl device copy from --domain-type appDataContainer --domain-identifier <bundle>`
  拉出 App 容器，直接读 `snapshot.json` / `source-health.v1.json` / `Preferences/*.plist`
  —— 能还原「用户今天到底点了什么、进度走到哪、哪些源被标失败」。
- `devicectl device copy from --domain-type systemCrashLogs` 拉崩溃日志：**无 RRVideo 条目，
  也无 Jetsam 击杀** → App 没崩，是播放链路静默失败。
- `/usr/bin/log collect -u <UDID>` **必须 root**（报 `Must be root`），`device sysdiagnose` /
  `diagnose` 在本机报 `DiagnoseError error 0` 且产出为空 —— 这条路走不通。
- 可用替代：`DEVICECTL_CHILD_OS_ACTIVITY_DT_MODE=YES xcrun devicectl device process launch
  --console --terminate-existing --device <UDID> com.rodger.rrvideo` —— `print` 与
  `Logger`（os_log）都会打到 stdout/err，能实时看到 `[src]` 与 `load:` / `load failed:`。
- `devicectl device capture screenshot` 可截她手机当前画面；`devicectl device info apps`
  核对安装（版本号恒为 1.0.0/1，**只能用安装时间区分新包**）。

**根因**：非凡资源（ffzy）这类源的播放页只给**页面相对路径**
`const url = "/20261117/45761_3bcc8997/index.m3u8?sign=…"`，而
`PlaybackResolver.extractMediaURL` 的正则 `(?:https?:)?//[^\s"'<>]+` 只认绝对/协议相对地址，
一条都匹配不上 → 必然抛 `noPlayableURL` → **该源下所有视频都不可播**（不是编码问题：
实测分片是 H.264 High + AAC LC，iPhone 15 完全能解）。

**修复**（`SourceService.swift` `extractMediaURL`）：三条扫描并联 ——
① 原绝对/协议相对；② 引号包裹的页面相对路径（`"/…m3u8"`/`"/…mp4"`）；
③ 无引号裸相对路径（`(?<![:/])/…\.(m3u8|mp4)`）。相对路径一律以**分享页自身 origin**
（`URL(string:relativeTo: baseURL)?.absoluteURL`）补成绝对地址。
新增回归探针 `scripts/playback-resolve-probe/run.sh`（8 条用例，含那天的真实分享页样本，
离线、无需模拟器）。

**她的网络侧还有一条独立事实**：`[src] csp_xml_非凡资源 OK 20721ms` 之后又
`FAIL net: 网络连接失败：已取消`，同时对 `cj.ffzyapi.com` 出现
`-1001 请求超时`、`-1200 TLS错误`、`-1005 连接中断` —— 她所在网络到这批源站既慢又易断，
与上面 bug 叠加。源接口本身在别处可达（`ffzy-online6` 分享页与分片均 200）。

### 5.55 投屏遥控页收敛 / 换源列表测速列（2026-12-01 三十九改）

**投屏遥控页（`PlayerScreen.castScreen`）三处改动，按用户逐条要求**：
1. **删掉底部「断开投屏」按钮**（连带删除 `PlaybackHost.disconnectExternalPlayback()`）。
   断开/换设备统一走顶栏的系统路由选择器（`AirPlayButton`），不再有第二个入口。
2. **进度条回到本机播放的位置**：贴底 + 时间标签，`padding(.bottom, padBottom)`；
   广告跳过胶囊和 toast 一起挪到**顶部浮层**（不参与布局，否则出现/消失会把播放键顶来顶去）。
3. **AirPlay 提示降级为一句文字**：去掉 40pt 的 `airplayvideo` 图标，
   只在中央播放/暂停键**正下方**显示 `正在通过 AirPlay 播放`（`fsCaption`，白 55%）。
4. **设置入口复用正常播放的按钮**：顶栏路由选择器右侧加 `slider.horizontal.3`，
   `showPanel = true` 打开同一个 `PlayerSettingsPanel`；该面板从「本机播放」分支里
   提到 ZStack 层，两种模式共用一层。

**投屏下可显示 / 可设置（现状清单，用户问「还有哪些」）**：
- 显示：时间、电量、实时网速（`PlayerStatusRow`）；标题、剧集名、分辨率；播放/暂停/加载三态键；
  进度条 + 当前/总时长；广告跳过胶囊；临时 toast（含「投屏中继续使用广告过滤」「已断开投屏」）。
- 可设置（设置面板里对投屏有意义的）：选集（线路/剧集）、定时关闭、
  自动连播/自动续播/自动跳过广告/本机过滤代理、保持屏幕常亮、常驻时间与电量。
  「画幅」在投屏时隐藏（画面由电视端决定）；音轨/字幕只在 VLC 分支出现，投屏用不了 VLC，天然不显示。

**顺带修的两件事**：
- **投屏中换集/换线会丢广告过滤**：`loadCurrentEpisode` 里 `wantLAN` 只看
  `preferLANProxy`（只有投送那一刻传 true），`select`/`nextEpisode` 走默认 false →
  一换集就退回直连。现在 `isExternalPlayback` 为真也走 LAN 代理（拿不到 IP 仍自动回直连）。
- **删除死开关 `airplayDisablesAdFilter`**（「投屏时关闭广告过滤」）：全仓没有任何读取处，
  局域网代理方案上线后语义也已过时。UI、模型字段、解码、文档注释全部清掉。

**换源列表测速列（`DetailView.SourceSwitchSheet`）**：用户要求「方便判断选哪个」。
`SourceSwitchRow` 增加 `latencyMs` / `throughputKBps` + `speedText`（与「切换片源」面板
同一套格式：`1.2 MB/s · 320ms`），显示在片源名称行右侧；初始值取健康库历史数据，
每次搜索返回后回读健康库刷新为**本次实测**值。

**延迟口径修正（`SourceService.scheduled`）**：原实现从 `SourceScheduler.acquire` **之前**
开始计时，29 个源并发搜索时后排源会被排队时间拖成「慢源」，换源列表和健康评分都被污染。
现在用 `@Sendable` 闭包内的 `LatencyBox` 只统计真正发请求的时长（`LatencyBox` 定义在
文件级 —— Swift 不允许在泛型函数里嵌类型）。

**验证**：模拟器 BUILD SUCCEEDED；`playback-resolve` / `source-format` 探针通过；
UI 回归 `testPlayerAirPlayButtonAlwaysVisible` + `testSettingsAndSources` 2/2 全绿（rrmock 在跑）；
真机构建成功，两台手机（Rodger / jingyi）均已装机。

### 5.56 投屏双模式（AirPlay / DLNA）+ AirPlay 残留连接修复（2026-12-01 四十改）

**问题一（用户实测）**：从电视端结束投屏、或关掉手机 App 后，AirPlay 仍连着，
手机其它 App 的声音继续被送到电视。
根因与修复（`PlaybackHost`）：
1. 以前 `isExternalPlaybackActive` 变 false 会**立刻在本机外放续播**（用户听到「手机突然出声」）。
   现在：回到本机但**保持暂停**（`loadCurrentEpisode(autoPlay: false)`），提示「投屏已结束，已在本机暂停」。
2. 投屏结束分支**立即** `AVAudioSession.setActive(false, .notifyOthersOnDeactivation)` ——
   AirPlay 路由跟着会话走，晚放一步别的 App 的声音就继续走电视。
3. 新增两个生命周期观察：`didEnterBackground` 时若非播放中则释放会话；
   `willTerminate` 时先让 DLNA 电视停下再释放会话。
4. 续播前 `ensureAudioSessionActive()`（`togglePlay` 里）重新激活，不会因为释放过会话而没声音。

**问题二（新功能，用户指定要做）**：投屏做成双模式，点投屏按钮时二选一 —— AirPlay / DLNA。

- 新文件 `Playback/DLNACaster.swift`：
  · **发现**：SSDP M-SEARCH。iOS 14+ 组播需要特批 entitlement（个人签名没有），
    所以走**单播扫段**（本机 /24 每个地址发一份），再向 `239.255.255.250` 组播发一次（失败忽略）。
  · **描述解析**：`XMLParser` 抓 `friendlyName` / `UDN` / AVTransport 的 `controlURL`，按 UDN 去重。
  · **控制**：SOAP `SetAVTransportURI` + `Play` / `Pause` / `Seek` / `Stop` /
    `GetTransportInfo` / `GetPositionInfo`（位置与时长靠轮询，2s 一拍）。
  · `SilentAudioKeepAlive`：DLNA + 局域网广告代理时，电视拉的是手机上的流，
    用一段静音音频（`.mixWithOthers`）把 App 留在后台继续供流，**不抢音频路由**。
- `PlaybackHost` 新增 `isDLNACasting` / `dlnaDeviceName` / `isCasting`（= 任一投屏）：
  · `startDLNACast(device:resumeAt:)`：解析播放地址 → 可选包进 LAN 广告代理 → 推给电视 →
    暂停本机内核 → 起轮询。
  · **起投进度同步（2026-12-01 补齐）**：起投前本机已有进度时，把位置带到电视上。三条纪律：
    ① 起投位置三级取值 —— 调用方指定（换集传 0）> 本机 `position` > （还在加载时）历史续播点；
       已加载完但进度是 0 视为用户自己拉回开头，不拿历史覆盖。
    ② **不能投完立刻 Seek**：电视这时多数还在 TRANSITIONING，会回 UPnP 701 → 表现「没同步、从头播」。
       改为记 `dlnaPendingSeek`，由 2s 轮询看到 `PLAYING/PAUSED_PLAYBACK` 后再补 Seek，最多试 4 次，
       4 次都失败提示「电视端不支持跳转进度」。
    ③ Seek 成功后开 8 秒「落地窗口」（`dlnaSeekFloor`）：电视从收命令到真正跳过去有 1–3 拍延迟，
       期间回报的旧位置（通常是 0）不写回 UI，避免进度条「先掉回 0 再跳上去」。
    ④ 兜底：20 秒一直等不到可 Seek 状态（个别机型常驻 TRANSITIONING）就放弃并提示
       「电视端不支持跳转进度」，位置恢复跟电视走，不让 UI 冻在目标位置。
  · `stopDLNACast()` / `stop()` / `pauseForSleep()` / `togglePlay()` / `seek()` / 换集换线
    全部分支处理 DLNA（换集时继续推给电视，绝不在本机偷偷起播）。
  · 电视端停止（`STOPPED`）→ 存进度、结束投屏、回到本机暂停。
- UI（**全部系统原生组件**，用户 2026-12-01 要求）：
  · 新文件 `Playback/CastSheet.swift` 的 `CastMenu`：`List + Section + Label + Button +
    ProgressView`，用 **原生 popover** 呈现（锚在投屏按钮上、
    `.presentationCompactAdaptation(.popover)` 强制 iPhone 也用气泡，不弹底部 sheet），
    只遮按钮旁一小块；高度按设备数估算并夹在 220–360pt（横屏可用高度 ~390pt）。
    AirPlay 行内嵌**真的** `AVRoutePickerView`（无公开 API 可用代码弹设备列表）。
  · `scheduleHide()` 增加 `!showCastSheet` 守卫：气泡开着时控件不能自动收，
    否则按钮消失会把 popover 一起带没；关闭后 `onChange` 恢复隐藏节奏。
  · 播放器顶栏投屏按钮改为打开该 sheet（`player-airplay` 标识保留，两内核都可用；
    VLC 时面板里显示「不支持 AirPlay」+「用原生内核重试」）。
  · 投屏遥控页顶栏同样换成投屏面板入口；中央文案按模式区分
    「正在通过 AirPlay 播放」/「正在通过 DLNA 播放到「设备名」」。
  · 设置面板里「画幅 / 常驻时间与电量」改用 `isCasting` 判断（DLNA 下同样隐藏）。

**控制中心接管（2026-12-01 三改）**：DLNA 投屏现在能被 iOS 播控（控制中心/锁屏）接管。
关键在音频会话模式（Apple 论坛 44842 确认：**混音会话永远拿不到 Now Playing 位**）：
- `SilentAudioKeepAlive.start(exclusive:)`：DLNA 起投时若手机上**没有**别的音频在放 →
  用**独占** `.playback`（非 mixWithOthers）的静音保活 —— 系统才把本 App 当 Now Playing，
  控制中心出现卡片、`MPRemoteCommandCenter` 的远程命令才会路由过来；
  若有别的音频 → 用混音保活让路（不打断听歌/抖音，此时控制中心归音乐 App）。
- 远程命令全部映射到 DLNA：play/pause → SOAP Play/Pause；拖动/快进快退 → SOAP Seek；
  上一集/下一集 → 重新推流。倍速命令在 DLNA 下置灰（倍速由电视决定）。
- `MPNowPlayingInfoCenter.playbackState` 跟随播放态；轮询每拍把电视的进度 merge 到锁屏；
  时长第一次拿到时全量刷一次（拖动条 `isEnabled` 依赖 duration > 0）。
- 音频中断处理对 DLNA 特殊化：`.began`（用户开始放歌/抖音）切混音保活、**不 pause 电视**；
  `.ended` 后若还在投屏，按「有没有别的音频」重新拿回独占。
- 保活自愈：每拍轮询调用 `SilentAudioKeepAlive.restartIfNeeded()`，被系统中断停掉的
  静音播放器会自动重建，后台供流与控制中心卡片不会因为一次抢会话就永久消失。

**已知边界**：DLNA 依赖电视端对 HLS 的支持；不支持 HLS 的电视只推 MP4。发现与投送都是局域网，
iOS 会触发本地网络权限弹窗（`NSLocalNetworkUsageDescription` 已有）。另：独占静音保活会
顶掉正在播放的其它 App 音频；若用户正在听歌则自动退回混音模式（放弃控制中心卡片）。

**验证**：模拟器 BUILD SUCCEEDED；11 个离线探针全过
（adfilter / jse / spider-config / jsspider / series / classtree / ratings / playback-recovery /
homehero / source-format / playback-resolve）；UI 回归 `testPlayerAirPlayButtonAlwaysVisible` +
`testSettingsAndSources` 2/2 全绿（rrmock 在跑）；真机构建成功，两台手机均已装机。
### 5.57 配置长按「重命名」升级为「编辑配置」（2026-12-01 四十一改）

**需求**：片源配置页长按菜单里原来的「重命名」改成「编辑配置」——除了改名，
还能改订阅地址等信息；**弹窗里显示哪些项由添加方式决定**。

**实现**：
- `ConfigListView`：长按项改成「编辑配置」，`@State editingConfig: ConfigEntry?` +
  `.sheet(item:)` → 新 `EditConfigSheet`（`ConfigListView.swift` 内私有）。
- 字段按 `ConfigEntry.kind` 与内置标记决定：
  | 添加方式 | 可编辑项 |
  |---|---|
  | 内置片源（`sourceURL` 前缀 `builtin://`） | 仅名称 |
  | TVBox 订阅 | 名称 + 订阅地址 |
  | CMS 接口 | 名称 + 接口地址 |
  | Emby 服务器 | 名称 + 服务器地址 + 用户名 + 密码（留空不改）+ 设备 ID |
- `AppStore` 新增：
  · `isBuiltinConfig(_:)`
  · `updateTVBoxConfig(id:name:urlString:)` —— **只改名时零网络请求**；地址变了才重新抓取，
    并复用导入同一条解析链（`importTVBox` 已拆成 `makeTVBoxEntry` + 落库两步，
    多仓同理拆出 `makeMultiRepoEntry`）。配置 `id` / `createdAt` / `deletedKeys` 保留，
    收藏、历史、续播按 `siteKey` 关联，key 没变的源天然保留。
  · `updateCMSConfig(id:name:apiURL:)` —— 只改配置接口地址，**站点显示名保持独立**
    （仍可在「查看片源列表」里单独改）。
  · `updateEmbyConfig(id:name:host:account:password:deviceID:)` —— 保存时重新登录换 token，
    密码留空沿用旧密码；设备 ID 留空沿用当前值。凭据仍只写 Keychain。
- 安全边界：编辑**永远不改 `site.key`**（收藏/历史/续播/健康记录都按它关联）。

**验证**：模拟器/真机构建 `BUILD SUCCEEDED`；`testSettingsAndSources` UI 回归通过；
两台手机已装机。


### 5.58 内置片源换成 YM 上游清单（2026-12-05 四十二改）

用户指定：内置源改成
`https://gh-proxy.com/https://raw.githubusercontent.com/YiMing918/ym-tvbox/main/peter_tvbox_pro.json`

- **关键取舍**：该包 219 个站里 **195 个是 `type:3` 且 `api` 形如 `csp_XXX`** ——
  这些由 Java 类实现（需 JAR/dex），iOS 端 `configureJSSite` 会判成
  「该源由 Java 类实现（需 JAR/dex），iOS 版无法运行」。全部混进去只会在片源列表里
  堆一排不可用源，所以**只保留 type 0/1（CMS JSON/XML）24 个站**。
  上游当前**没有任何** `.js` 驱动的 type3 源，所以这一步不损失可播能力。
- **落地文件**：`RRVideo/Resources/BuiltinSources.json`（已被 `.gitignore` 排除、永不公开），
  直写成 `{name, sites:[…]}` 形态，24 个源全部 `isPlayableSource == true`（真实 `ConfigParser` 验证）。
- **新脚本** `ios/scripts/sync-builtin-upstream.sh`：默认拉上面这个地址，**gh-proxy 走 LibreSSL
  容易 `SSL_ERROR_SYSCALL`，失败自动回源直连 githubusercontent**；构型校验 + 过滤 type3 + 
  排序（本网络实测稳定连通的 12 个排前面）。以后上游更新只需重跑它。
- **实网探测**（2026-12-05，本机直连）：24 个里 `ac=list` 探活 **12 个 200**，其余 10 超时 /
  2 连接被重置 / 1 个 `410`。响应的源：百度、光速、极速、豪华、魔都动漫、U酷、淘片、飞速、
  虎牙、卧龙、最大、360短剧。输的源与旧内置清单里的同类问题一致（离线不可控），
  不因此从清单里删——`SourceHealth` 体检会自动降权。
- **装机后生效方式**：`bootstrapIfNeeded` **故意不覆盖已有配置的 sites**（§5.19），
  所以已装机的手机要在「片源与配置 → 内置片源 → 恢复内置源」点一次，新清单才会灌进去；
  本次已在真机上重装 App，用户可点该按钮或在「编辑配置」里粘贴订阅地址手工替换。
- **验证**：`BUILD SUCCEEDED`；`App installed`（iPhone 15 Pro Max）；
  App 包内 `BuiltinSources.json` 复核 24 个源；专用探针 `ConfigParser.parse` 24/24 runnable。


---

## 6. 构建环境（全部实测踩过，省你几个小时）

### 6.1 ★ VLCKit：`canImport` 为 false 时会「静默降级」
`xcframework` 只会把**父目录**写进 `FRAMEWORK_SEARCH_PATHS`，而 Swift 的 `#if canImport(MobileVLCKit)`
只认**具体切片目录**。结果：`VLCBridge.swift` 整份被编成 `#else` 空实现，**编译全绿、一个 VLC 符号都没有**，
运行到 MKV 才报「内核不可用」。

必查手段（接任何新 xcframework 都要做）：
```bash
nm -u "$APP/RRVideo.debug.dylib" | grep -c VLC      # 必须 > 0
otool -L "$APP/RRVideo.debug.dylib" | grep -i vlc    # 必须有 MobileVLCKit
strings "$APP/RRVideo.debug.dylib" | grep -c "network-caching"   # 必须 > 0
```
`project.yml` 已按 SDK 显式补切片路径（`FRAMEWORK_SEARCH_PATHS[sdk=iphoneos*]` / `[sdk=iphonesimulator*]`），
**别删这两行**。

### 6.2 ★ QuickJS 的三个坑
1. **`CONFIG_VERSION` 不能用 `GCC_PREPROCESSOR_DEFINITIONS` 传** —— xcodebuild 会吃掉引号，
   宏展开成 `2024 - 01 - 13` 算术表达式，`quickjs.c` 直接语法错误。
   正解：`OTHER_CFLAGS: -include $(SRCROOT)/ThirdParty/quickjs/quickjs_config.h`。
2. **`CONFIG_BIGNUM` 必须所有编译单元一致** —— `libbf.c` 靠它决定是否编出 `USE_BF_DEC`
   （`bfdec_normalize_and_round` / `mp_pow_dec` 在里面），`quickjs.c` 靠它决定是否引用。
   少配一边就是链接期 undefined symbols。已统一在 `quickjs_config.h` 里定义。
3. **QuickJS 源码必须入库**（`ThirdParty/quickjs/`），否则新同事拉下来构建不出来。

### 6.3 `-disable-sandbox`（本机特例）
本机（macOS）禁止嵌套 `sandbox-exec`，SwiftUI 的宏插件服务会报 `swift-plugin-server produced malformed response`。
`OTHER_SWIFT_FLAGS: "-disable-sandbox"` 只影响编译期宏进程，**不影响 App 沙箱与签名**。
换一台机器仍可保留，无副作用。

### 6.4 其它
- `SWIFT_STRICT_CONCURRENCY: minimal`：`PlaybackHost` 等大量 `@unchecked Sendable`，开严格并发会爆上百条。要改是独立重构任务，别顺手开。
- `-destination 'generic/platform=iOS'`：不需要真机/模拟器也能验证编译，日常改完先跑这个。
- 编译产物在 `ios/build/`（已 gitignore）。增量编译保留 `build/` 可大幅提速。
- QuickJS 上游会产出百余条 64→32 位/不可达/comma 警告；`OTHER_CFLAGS` 已定点关闭这四类第三方噪声。
- 干净构建只剩 1 条 Xcode 自身的 `AppIntents metadata ... no AppIntents.framework dependency` 提示；
  App 未使用 AppIntents，可忽略。另有 Swift 6 并发提示已在 `PosterStore` 改为同步锁 helper 修复。

---

## 7. 未完成项（带落点，按优先级）

### 7.1 type3（JS 源）协议层 —— 已完成，待真源/真机验收

**已完成（2026-11-23）**：

- `Core/JSSpider.swift` 实现 `home/category/detail/search/play`、`vod → Movie` 映射、分页与播放头解析。
- `SourceService` 的五个 `case .jsSpider` 已接入；`Site.isPlayableSource` 已包含 JS 源。
- 配置解析会识别 `api = *.js`、顶层 `spider` 相对基准、`ext`（URL/JSON/对象）和顶层 `parses`；
  `csp_*` 明确标为 XBPQ/Java 源不可运行。
- `jsHostRead` 支持 `http(s)://` 驱动；远程模块与它引用的相对模块会按 URL 哈希落盘缓存。
- C 桥已支持 async 驱动写入的 `__lastResult/__lastError`，事件泵会等待短定时器。
- `PlaybackHost` 已接 `play.parse=0/1`：type 1 使用配置 `parses` JSON 接口，失败后回退分享页抽链。

**自动化证据**：

- `scripts/jsspider-probe/run.sh`：真实 Swift `JSSpider` + 本地 HTTP 驱动，覆盖五个入口、`ext` 对象初始化、
  相对 ES module、请求头与播放结果。
- `scripts/spider-config-probe/run.sh`：type3 相对路径、`parses`、XBPQ 标记、旧配置解码兼容。

**仍需验收**：找一条真实 type3 配置，在设备上依次跑首页/分类/详情/搜索/播放；重点看驱动是否依赖
未提供的宿主全局、远程模块重定向、`parse:1` 规则签名和慢源超时。真实源失败属于新的协议兼容问题，
不是“type3 尚未接入”。

#### 契约（照抄鸿蒙版 `entry/src/main/ets/spider/JsSpider.ets`）

一次调用 = 拼一段脚本 → 交给 `JSEngine.eval` → 拿回 JSON。

```js
var mod = await import(<driverUrl>);           // ES module
var drv = mod.__jsEvalReturn ? mod.__jsEvalReturn() : (mod.default ?? mod);
if (globalThis.__drvKey !== <key>) { drv.init(<ext>); globalThis.__drvKey = <key>; globalThis.__drv = drv; }
var out = drv[<method>].apply(drv, <args>);
if (out?.then) out = await out;
globalThis.__lastResult = out;
```
完整脚本拼装见 `entry/src/main/ets/spider/JsSpider.ets` 的 `buildScript()`（约 61–120 行），
**逐字照搬即可**；`parse` 那段「字符串若是 JSON 就 JSON.parse」也要照搬（很多源返回字符串）。

六个入口与参数：

| 方法 | args | 期望返回 |
|---|---|---|
| `home` | `[true]` | `{ class: [{type_id, type_name, type_pid}], filters?, list? }` |
| `category` | `[tid, pg, filterBool, filtersObj]` | `{ list, page, pagecount, limit, total }` |
| `detail` | `[id]` | `{ list: [vod] }` |
| `search` | `[keyword, quickBool, pg]` | `{ list, page, pagecount }` |
| `play` | `[flag, id]` | `{ parse, url, header, jx }` |

`vod` → `Movie` 的字段映射照抄 `JsSpider.toMovie()`；分页照抄 `toPage()`。

> **不要**为了 type3 去改 `host.js`。它是外部资产（§5.7）。

### 7.2 XBPQ（`csp_*` 源）

原工程用 Java 解释器跑 XBPQ 脚本，iOS 没有对应实现。**当前策略：标为不可运行并给出原因**，
不投入实现（收益低、成本高）。接手若要评估，先看清 `IOS_PORT_PLAN.md` §1.3 的取舍结论再动。

### 7.3 其它小项

| 项 | 现状 | 落点 |
|---|---|---|
| 拼音搜索 | **暂不做**（用户 2026-11-26 明确） | CMS/type3 源只认中文，本地无全站片名索引 |
| 多季合并（**首页聚合已于 2026-12-06 移除**，`TitleKey`/`SeriesSeasons` 仍用于详情找季） | **已做**（2026-11-26）：`Core/TitleKey` 归一 + `Core/SeriesMerge` 聚合，首页出「共N季」系列卡；点进详情带各季，可切季。回归脚本 `scripts/series-probe/run.sh` | 同一部剧在不同源命名差异过大（如「庆余年 第二季」vs「庆余年2」）仍可能分家，靠 `TitleKey` 的季标记表兜 |
| 首页横幅推荐 | **已做**（2026-11-26）：移植鸿蒙 `buildHeroPicks` —— 更新/年份/豆瓣缓存热度/评分/连载状态打分，系列去重（只留分最高一季），类型限量 `ceil(N/3)`，最后按类型轮转；12 条。媒体类型圆钮只保留类型色 + 图标 | `Core/HomeHeroPicker.swift`、`UI/HomeFeedModel.swift`、`scripts/homehero-probe` |
| Trakt 评分 | **已接完**（2026-11-25）：设置页「评分来源 → Trakt Client ID」填入即生效，留空则该 chip 不显示 | 若要改成 OAuth 登录式（而非手填 client_id），再动 `RatingsApi.fetchTrakt` |
| 无障碍走查 | **主要页面已补**（2026-11-26）：Hero（含多平台评分行）、`PosterCard`、播放设置面板、播放器顶栏/中央控件均有标签。全站 VoiceOver 逐页走查与 Dynamic Type 仍待真机 | `UI/HomeView.swift`、`UI/Theme.swift`、`Playback/PlayerScreen.swift` |
| 播放恢复 | **已做**（2026-11-26）：失败先原地重试 2 次，再自动切下一线路 2 次；8 秒无进展触发同一恢复流程；跨源换片需重建详情，不在自动恢复内 | `Core/PlaybackRecoveryPolicy.swift`、`Playback/PlaybackHost.swift`、`scripts/playback-recovery-probe` |
| 音频中断 | **已做**（2026-11-26）：来电/中断暂停并在 `shouldResume` 时恢复；耳机拔出即暂停 | `PlaybackHost.installAudioObservers()` |
| 系统播控集成 | **已做**（2026-11-29）：锁屏/控制中心全量 —— 进度 1s 一拍跟随、拖动回正、封面缓存去重、`AlbumTitle`=片源名；远程命令补齐 toggle/skip/seek/倍速并按会话与上下集可用态置灰（`remoteHasSession` 快照）；audio session 补 `.allowAirPlay`+`setActive` 生命周期、`.mediaServicesWereReset/Lost` 整链恢复 | `PlaybackHost`（updateNowPlaying / refreshNowPlayingTime / installRemoteCommands / refreshRemoteCommandAvailability / configureAudioSession / handleMediaServices*） |
| AirPlay | **已做**（2026-11-29）：`isExternalPlaybackActive` KVO 驱动外放徽标与拖动预览退化；**代理互斥** —— 接 AirPlay 自动换上游直连（接收端拿不到 127.0.0.1）、断开恢复代理，防抖闸门 `airplayReloading`；PiP 与外放互斥；VLC 时按钮常驻置灰 + 「用原生内核重试」（`retryWithNativeEngine`）；**2026-12-01**：投屏走**局域网代理**保留广告过滤（`prepareLANMode`，拿不到 LAN IP 自动回直连），换集/换线也保持 LAN 代理；旧开关 `airplayDisablesAdFilter` 是死代码，已连同 UI 一起删除 | `PlaybackHost`（installExternalPlaybackObserver / handleExternalPlaybackChanged / loadCurrentEpisode）、`PlayerScreen`、`HLSAdProxy.isProxyURL` |
| PiP 就绪等待 | **已做**（2026-11-29）：`isReadyForDisplay` 未就绪时轮询 1.5s 再报失败，起播瞬间点 PiP 不再白点一次 | `PiPPresenter.start()`（async）+ `waitLayerReady` |
| 拖动预览 | **已做**（2026-11-26，仅 AVPlayer）：2 秒一档抽帧缓存；VLC 自绘不提供缩略图 | `PlaybackHost.previewImage(at:)`、`PlayerScreen.scrubBar` |
| 高清海报 | **已接线**（2026-11-26）：设置开关经 EnvironmentKey 作用到所有 `PosterImage` | `UI/PosterImage.swift`、`App/RRVideoApp.swift` |
| 外挂字幕 | 未做（系统内核不支持，VLC 路径支持轨选择） | 若要做，走 VLC 侧 + 字幕文件下载 |
| 弹幕 | 未做（原工程也没有） | —— |

### 7.4 真机验收 —— 三个只有真机能回答的问题

1. **广告代理会不会被 AVPlayer 接受？** 鸿蒙版就是死在这条（`127.0.0.1` 媒体源报
   `CONTAINER_ERR-unsupport container format type`）。iOS 理论上没这个限制，但没验证过。
   **验证方法**：真机播一个 m3u8 源，看 hilog/Console 是否有代理请求日志，播放是否正常。
2. **VLC 路由能不能解 MKV / HEVC / DTS？** 编译进去 ≠ 能解。找一个 MKV 源实测。
3. **AirPlay 能不能投？** 入口已**常驻**右上角（VLC 内核置灰 + 提示切内核），AV 路径已接
   `AVRoutePickerView`；代理互斥（投送时自动关广告过滤、断开恢复）已实现但**必须真机 + Apple TV 实测**。
   注意：AirPlay 本身模拟器验不了，锁屏播控（进度跟随/倍速/封面）也只能真机看。

另外要验：本地网络权限弹窗（拒绝后代理全废）、后台/锁屏播控、耳机拔出暂停、来电打断、
蜂窝/WiFi 切换、长时间播放的耗电与内存（VLC 尤其）。

**2026-11-26 新增、仅完成代码与模拟器验证的项**：自动换线路、8 秒断流恢复、耳机拔出/来电中断、
AV 路径拖动预览、VLC 路径睡眠定时、高清海报开关。它们必须真机逐项确认；
尤其自动换线路要准备“第一条线路坏、第二条可用”的源，断流要能在播放中切飞行模式复现。

**2026-11-29 新增、仅完成代码/模拟器/探针验证的项（真机逐项确认）**：
- 锁屏进度条 1s 跟随、拖动后回正、控制中心倍速调整（1.5× 等）、封面与剧集信息；
- 耳机线控：单击暂停/播放、双击快进快退（skip/seek 双通道）；
- AirPlay：投送到 Apple TV 能起播、代理自动关闭提示、断开后本机续播且代理恢复；
- VLC 源：AirPlay 按钮置灰、点击弹「用原生内核重试」；
- PiP：起播瞬间点击不再报「画面还没就绪」（等 1.5s）。

### 7.5 顺手可做的小事

- `PlaybackHost.saveProgress` 的 `guard` 之前与函数声明挤在一行，已于 2026-11-23 修掉；改动该文件时留意别被批量编辑脚本再次压平。
- `UI/MineView.swift` 一个文件里塞了 6 个页面（我的/收藏历史/设置四页/诊断/关于/备份），超过 800 行。
  若要继续加设置项，建议按页面拆文件，但**别在功能改动的同时拆**，会让 review 无法阅读。

### 7.6 模拟器能验什么、不能验什么（2026-11-25 实测）

能验：布局、导航、Tab 切换、列表分页、详情信息、起播链路是否打通。
**不能验**：
- **VLC 画面**。模拟器上只画出右上角一小块，其余全黑，但进度条在走、时长正确 —— 是 VLC 的模拟器渲染限制，不是解码失败。
- AirPlay、锁屏播控、后台音频、长时性能、HDR/杜比。

顺带确认了一个设计边界：某些源的片头「本片由 233577.vip 赞助」是**烧进视频画面的**，不是 HLS 广告段，
`AdFilter` 拿不到分段信息，跳过不了。这符合「宁可漏跳过、绝不误删正片」的原则，不要为此加猜测型规则。

---

## 8. 验收与回归

### 8.1 自动化（能跑的只有这些）

| 脚本 | 覆盖 | 何时跑 |
|---|---|---|
| `scripts/adfilter-probe/run.sh` | R1 明文标记 / R2 广告路径 / 静默型 / 封装伪影闸门 / BYTERANGE / 主清单 / URI 解析（相对·根相对·协议相对·带 query）/ 重建文本保留恰好一条 DISC | 改 `AdFilter.swift` 后 |
| `scripts/jse-probe/run.sh` | host.js / 原语 / 定时器泵 / 异步 `__lastResult` / 动态模块 / 异步错误 / 死循环中断 | 改 `rr_qjs.c` 或 `host.js` 后 |
| `scripts/spider-config-probe/run.sh` | type3 `spider` 基准 / 驱动与 `ext` 路径 / XBPQ 标记 / `parses` / 旧配置兼容 | 改配置解析或模型后 |
| `scripts/jsspider-probe/run.sh` | 真实 `JSSpider` + 本地 HTTP 驱动：五个入口 / `ext` 对象 / 相对模块 / 请求头 / 播放结果 | 改 `JSSpider.swift`、`JSEngine` 或模块加载后 |
| `scripts/ratings-probe/run.sh` | 片名清洗 / 类型护栏 / 烂番茄正则（含"年份字段后跟 `-`"这条）/ IMDb JSONP 剥壳 / 评分 TTL 三档 / Trakt 空凭据不发请求 / TVmaze 打分。加 `--live` 额外打真实 IMDb+烂番茄，跑三个样本：`Madden`（英文名）/ `奥德赛2026`（中文名+年份护栏）/ `马登`（**必须全空** fail-open） | 改 `RatingsApi.swift` / `TvmazeApi.swift` / `TitleMeta.swift` / `MetaService.swift` 后 |
| `scripts/series-probe/run.sh` | 季号归一（中文数字 / 第N部·辑 / S02 / 括号季）/ 基名剥离 / 保守闸门 / 同源去重 / 代表条优先当前源 | 改 `TitleKey.swift` / `SeriesSeasons.swift` 后 |
| `scripts/classtree-probe/run.sh` | 扁平 class 表恢复两级（无限源形态 / 不误伤真平铺 / 尊重已有 pid / 部分缺 pid）/ 推荐别名剔除 / 筛选器装配（只保留源 filters，缺失不合成）/ 键名归一 | 改 `ClassTree.swift` / `CategoryFilters.swift` / `MediaTypeCatalog.swift` 后 |
| `scripts/playback-recovery-probe/run.sh` | 播放恢复策略：原地重试上限 / 换线路上限 / 无线路可换 / 0 与负数配置 | 改 `PlaybackRecoveryPolicy.swift` 或恢复流程后 |
| `scripts/playback-mainthread-probe/run.sh` | 主线程同步 IPC 回归：`item.accessLog/errorLog/error/loadedTimeRanges/presentationSize` 只允许出现在 `nonisolated static func read…` 或 `Task.detached` 内；`AVURLAsset` 构造必须在 detached 任务里；网速采样与 item 统计读取有在途闸门且在换集/停止时重置 | 改 `PlaybackHost.swift` / `PlayerScreen.swift` 后**必跑**（见 10.1） |
| `scripts/homehero-probe/run.sh` | 首页横幅：系列键归一（季/年份/语种噪声）/ 无海报与预告过滤 / 新鲜度与豆瓣缓存排序 / 同系列只留高分季 / 类型限量与轮转 / 候选不足 | 改 `HomeHeroPicker.swift` 或首页推荐后 |

九个都是 **macOS 本地编译源码直跑**，不需要模拟器。加断言比加 UI 测试划算得多。

★ `ratings-probe` 直接拿 `Core/*.swift` 编，所以**这四个文件不能 import SwiftUI/UIKit**
（`TitleCleaner.kindHint` 就是为此把类型判定从 `MediaKind` 挪出来的）。
`--live` 跑之前会先 `MetaCache.remove(...)`，否则上一次的"全空"结果会被 TTL 30 分钟挡住，
看起来像「代码没生效」（已踩过一次）。

### 8.1.1 模拟器 + XCUITest（本机唯一能「自己点」的路子）

本机 Xcode 27.2 **没有 Simulator.app**（`Contents/Applications` 里只有 DeviceHub / Instruments），
所以模拟器只能 headless 跑，鼠标点不了，交互一律走 XCUITest：

```bash
# 一次性：建机 + 装包（runtime 若没装过，先 xcodebuild -downloadPlatform iOS，约 8.3 GB）
xcrun simctl create "RRVideo-15PM" com.apple.CoreSimulator.SimDeviceType.iPhone-15-Pro-Max \
  com.apple.CoreSimulator.SimRuntime.iOS-27-2
xcrun simctl boot <UDID>
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo -sdk iphonesimulator \
  -destination 'id=<UDID>' -derivedDataPath build/sim CODE_SIGNING_ALLOWED=NO build
xcrun simctl install <UDID> build/sim/Build/Products/Debug-iphonesimulator/RRVideo.app
xcrun simctl launch <UDID> com.rodger.rrvideo
xcrun simctl io <UDID> screenshot /tmp/shot.png        # 静态截图，随时可截

# 交互回归：跑完整流程并把每步截图塞进 result bundle
xcodebuild test -project RRVideo.xcodeproj -scheme RRVideo -destination 'id=<UDID>' \
  -derivedDataPath build/sim -resultBundlePath /tmp/rr.xcresult \
  -only-testing:RRVideoUITests/HomeFlowUITests
xcrun xcresulttool export attachments --path /tmp/rr.xcresult --output-path /tmp/shots
```

`UITests/HomeFlowUITests.swift` 覆盖：首页 → 电影类型 → 动作片分类 → 详情 → 起播 → 我的 / 搜索两个 Tab。
**顺序不能改**：搜索页会自动聚焦输入框弹键盘，键盘把 Tab 栏挡住后一切 Tab 点击都会失效，
所以「搜索」必须放最后。键盘自带用例 `testSearchKeyboardFollowsFocus` 也在搜索页内做，
跑完自己会切回「影视」，不污染顺序。

★**真机 XCUITest 当前不可用**（2026-11-26 实测）：App 本体能正常签名安装，但
`RRVideoUITests` 的 `com.rodger.rrvideo.uitests.xctrunner` 需要 Xcode 登录 Apple ID 才能生成
临时描述文件；本机 Xcode 无账号，`-allowProvisioningUpdates` 报 `No Accounts`。
因此真机深水区只能人工点验，或先用 Xcode 登录账号后再跑设备测试。

四条实测结论：

- **Tab 点不动，先怀疑键盘**。不是 TabView 的问题。
- **Tab 标题不是页面名**：首页那个 Tab 写作「影视」，`tapTab("首页")` 会直接失败。
- 键盘弹着时**控制台里 `app.keyboards.count == 1`**，收手后为 0；判键盘收没收就看这个，
  不要靠截图猜。
- **只有 Tab 栏和滚到位的元素会进 AX 树**。刚切完 Tab 就查元素会拿到空树，`waitForExistence` 要给 6–8s。
- **`app.debugDescription` 在 SwiftUI 下常返回空**，要自己遍历 `app.buttons.allElementsBoundByIndex` 打 identifier/label。

详情页那步会**优先点「奥德赛」**（唯一能同时命中 IMDb 8.4 + 烂番茄 94%/96% 的样本），
找不到才退回第一张海报。点在「马登」这种中文新片上，评分行永远只剩「百科 已匹配」，
截图上分辨不出「代码没生效」还是「这条数据本来就匹配不上」。测完还会 `dumpRatings()`
把评分 chip 的 AX 标签打进日志（`IMDb 8.4` / `烂番茄影评人 94%` …），截图看不出的分数靠它核对。

★ **自建 `os.Logger` 日志能抓到**，排查「静默失败」先看它：
```bash
xcrun simctl spawn <UDID> log show --last 10m --info \
  --predicate 'subsystem == "com.rodger.rrvideo"' --style compact
```
`--info` **必须带**（`.info` 级日志默认不显示，第一次查会以为日志没打出来）。
豆瓣/封面/评分三条链路的决策点都打了日志（`RLog.meta/cover/ratings`），字符串一律
`\(value, privacy: .public)` —— 默认会打成 `<private>`，等于没打。

### 8.2 手工清单（真机，按域）

- **配置**：明文 / Base64 / AES 三种 TVBox 订阅；多仓选择；CMS 直连；Emby 登录；扫码（相机 + 相册）；删除与切换。
- **首页**：经典首页（Hero 轮播 + 媒体类型 + 最新影视）或海报墙（精选/类型/年代/片单，豆瓣 + TMDB 双主源）。聚合模式已移除；开关见「设置 → 内容与推荐」。
- **搜索**：并发结果逐条冒泡、按片聚合、按源视图、三种排序、分页、无结果空态；
  键盘只在聚焦搜索框时出现（滚动 / 切胶囊 / 进详情 / 回车 / 切 Tab 都收）。
- **详情**：整图海报头、右上收藏/换源、多线路、选集（带续播时间）、简介展开、相似推荐、多平台评分。
- **播放**：起播速度、暂停/续播（双击画面）、进度条拖动（原生 Slider + 滑块上方时间胶囊）、倍速（右上角）、画幅、选集切换、上下集、自动连播、
  睡眠定时、锁屏播控、断点续播、AVPlayer→VLC 回退、VLC 音轨/字幕；返回即退出播放，不再后台续播。
- **播放器方向 / 画中画（2026-11-26 新增，模拟器已验前三项）**：点播放立即横屏、竖屏播放已移除；
  系统状态栏/Home 指示条跟播放器控件同步显隐；左上返回直接退出播放；右上画中画图标。
  ★真机必验：PiP 悬浮窗在 App 退后台后继续播、按「返回 App」能拉回全屏、VLC 下 PiP 按钮给 toast。
- **广告**：片头 / 中插 / 片尾三种位置；跳过胶囊与撤销；代理失败的自动回退。
- **设置**：统一夜间模式（无日间/跟随系统）、四项播放设置、数据清理、备份导出/导入、诊断页各项读数。
- **异常**：无网、源失效、URL 404、播放中途断流、权限拒绝。

### 8.3 截图基线（已建）

`docs/screenshots/ios/`，**2026-11-26 第二次刷新**（iPhone 18 Pro Max / iOS 27.2 模拟器，`scripts/rrmock` 假源），
现为 **8 张**：

| 文件 | 内容 | 状态 |
|---|---|---|
| `01-home.jpg` | 沉浸 Hero + 媒体类型圆钮 + 最新影视；左上角片源入口为**系统导航栏工具项** | 2026-11-28（假源） |
| `02-category.jpg` | **分类二级页**：系统导航栏（系统返回 + 标题）+ 单行独立 Liquid Glass 下拉筛选 + 海报墙；**底部无 Tab 栏** | 2026-11-28（假源） |
| `03-category-filtered.jpg` | 同上，选中「动作片」后的筛选结果（菜单回显「类型 · 动作片」） | 2026-11-27（假源） |
| `04-detail.jpg` | 详情页：整图海报 + 居中标题/简介 + 选集；顶部为**系统导航栏**（系统返回 + 收藏/换源/换季的原生玻璃胶囊）；**底部无 Tab 栏** | 2026-11-28（假源） |
| `05-player.jpg` | **横屏播放器**：顶栏玻璃按钮（返回/倍速/PiP/AirPlay/设置）+ 中央播放键 + 底部原生进度条 | 2026-11-27（假源，2868×1320） |
| `05b-player-panel.jpg` | **横屏设置侧边栏**：右侧滑出，系统 Form（选集/画幅/定时/开关） | 2026-11-27（假源） |
| `06-mine.jpg` | 我的（此前误存为播放器旧图，本轮修正） | 2026-11-27（假源） |
| `07-search.jpg` | 搜索（**系统 `.searchable`** + 原生取消按钮；键盘自动聚焦） | 2026-11-27（假源） |

★评分行**不在假源截图里出现**：rrmock 的片名（首页新片·01 等）是编的，外部渠道自然匹配不上。
四个渠道同时命中的验收走真实片名矩阵与日志（§5.35），不要拿 `04-detail` 判断评分链路。

⚠️ **2026-11-26 分类改版后两张旧基线已失效并已替换**：媒体类型改为源一级分类、点进去是带筛选器的二级页，
旧的 `02-media-kind-picker`（弹出式选择面板）/ `03-kind-action` 对应的界面**已不存在**，
现改名为 `02-category` / `03-category-filtered`。重刷一律用 `scripts/rrmock`（本地假 CMS 源：
扁平 class 表 + 自定 filters）跑，**别用真实源** —— 公开物不能带上第三方源的内容。

★**`scripts/rrmock` 现在也能喂出播放流**（2026-11-26 加）：`server.py` 的 `/media/*.m3u8`
一律回 `scripts/rrmock/media/index.m3u8`（24 秒彩条 HLS，`ffmpeg` 生成）。
这样播放器截图可以在假源上跑，不依赖真实源。产物目录（`posters/`、`media/`）已 gitignore。

注意 `05-player` 的黑屏是**模拟器渲染限制**（见 §7.6），不是缺陷，别照着重构播放器。

★**8 张基线已于 2026-11-27 全部用 rrmock 重刷**（顶栏统一 44/20、沉浸式滚动边缘、
二级页无 Tab 栏）。顺带修正两张名实不符的旧图：旧 `06-mine` 实际是早期播放器截图、
旧 `07-search` 是过期搜索页，现分别为「我的」与「搜索」。
重刷流程：`python3 scripts/rrmock/server.py`（8799）→ 跑 UI 回归导出附件 →
`sips -s format jpeg -s formatOptions 82`。**UI 回归必须先起 rrmock**，否则首页报
「加载失败」，`testHomeFlow` 等会进空分支（2026-11-27 实测踩过一次）。

---

## 9. 决策记录（已定，别推翻）

| 决策 | 原因 | 推翻的代价 |
|---|---|---|
| AVPlayer + MobileVLCKit 双内核 | AVPlayer 不解 MKV/HEVC/DTS，Emby 库里有大量这类文件 | 换单内核 = 丢掉一批源的可播性 |
| 不做 DLNA，改 AirPlay | iOS 没有系统级 DLNA；自研要重写整套投屏协议 | 高（且收益低） |
| **播放器默认横屏 + 系统画中画**（2026-11-26 改） | 用户要求「点播放默认横屏」「小窗独立图标，调用 iOS 悬浮窗能力」。后台迷你条已取消：**返回 = 停止播放**，PiP 仍由右上角按钮单独控制 | 中；PiP 只支持 AVPlayer（VLC 置灰），PiP 后台续播依赖 `UIBackgroundModes=audio` |
| ATS 全放开（`NSAllowsArbitraryLoads`） | 源站大量是 HTTP | 上架时必改，但本项目不上架 |
| 广告过滤走本机 127.0.0.1 代理 | 清单级剔除最彻底，播放器完全看不到广告分片 | 中；改回纯运行时 seek 会漏掉片头 |
| QuickJS 用 C 源码直接编入，不用 WKWebView | 需要同步阻塞语义 + 精确超时中断；WKWebView 做不到（且跨进程通信成本高） | 高 |
| 单栈 `NavigationStack` + `[Route]` | 原工程也是单栈，返回行为可预测 | 中 |
| 不引入第三方 UI 库 | 视觉要 1:1 复刻，第三方库反而要对抗 | 低 |
| `SWIFT_STRICT_CONCURRENCY: minimal` | 播放器大量跨线程回调，严格模式改动量巨大 | 中（可以作独立重构） |

---

## 10. 已知风险

1. ~~**工程未入库**~~ —— **已解除**（2026-11-25 提交 `26c0c9b`，`ios/` 全部 130 个文件已入库）。
   现在唯一的"不可复现依赖"是 `ios/Vendor/`（VLCKit 二进制 975MB，用 `scripts/fetch-vlckit.sh` 重下）。
2. **真机只做了基础验证** —— 已签名安装并确认首页 CMS 列表、详情与内置源导入；VLC、代理、AirPlay 仍不确定。
   ★**系统画中画只有真机能验**：模拟器 `isPictureInPictureSupported()` 恒为 false（实测 2026-11-26），
   模拟器只能验「按钮存在 + 点击走到 `togglePiP` + 给不支持 toast」。
3. **type3 只有本地夹具证据** —— 远程模块与五入口协议已自动验证，但尚未用真实源验收驱动兼容性。
4. **广告代理单实例** —— `HLSAdProxy.shared` 一个 listener，端口随机（`.any`）只绑 loopback。
   反复换源不会累积，但**同一时刻只服务一个会话**；若将来要做多路同时播放需重构。
5. **豆瓣限流** —— `MetaService` 有串行 380ms 闸门 + 403 三分钟静默。别为了「加载更快」把闸门去掉，
   会直接被封。
6. **Emby 外部阻塞** —— 原 `HANDOFF.md` §3.8 记录的 `/Videos/*/stream` 超时是服务端问题，客户端绕不过。
7. **VLCKit 体积** —— 1GB 源目录 / 109MB 产物。若要减体积只能裁切片（不可行，xcframework 是预编译的）。
8. **`build/` 目录很大** —— 增量编译要留着，但它不占 git。

### 10.1 ★ 主线程同步 IPC —— 已实际炸过一次（2026-12-13，2.2.0 真机）

**现象**：iPhone 上点播放后「卡在加载界面，任何按钮都点不动」，只能强行退出。
设备上留下 5 份崩溃报告，全部 `0x8BADF00D`：

| 报告 | 触发栈 | 含义 |
|---|---|---|
| 13:43 | `sampleAVSpeed → AVPlayerItem.accessLog → itemasync_CopyProperty → _dispatch_sync_f_slow` | 主线程卡在同步 IPC，10 秒 scene-update 超时被强杀 |
| 13:47×2 / 13:48 / 13:49 | `loadCurrentEpisode → AVURLAsset.init → FigAssetRemoteCreateWithURL → xpc_connection_send_message_with_reply_sync` | 主线程卡在资产创建的同步 XPC，5 秒退不掉 |

**根因**：`AVPlayerItem` 的 `accessLog()` / `errorLog()` / `loadedTimeRanges` /
`presentationSize` / `duration`，以及 `AVURLAsset(url:options:)` 的 init，**都会同步 IPC 到
media 守护进程**。片源半死不活（连接挂着不回数据）时这些调用能阻塞十几秒。
`PlaybackHost` 是 `@MainActor`，`start(request:)` 里的 `Task` 也继承 MainActor，
所以这些调用当时全在主线程上。注意 `item.status` 的 KVO **不受影响**（系统推的），
不要为它加后台读取。

**修法（3.0.1）**：
- `sampleAVSpeed()` 改为在后台读 `accessLog` 再回主线程写 `@Published`；
  加 `speedSamplePending` 闸门，IPC 卡住时不会每 0.5 秒叠一个阻塞任务。
- `AVURLAsset` 构造放进 `Task.detached`，主线程只接管 `AVPlayerItem` 的安装。
- 时间观察者里的缓冲进度/时长/分辨率改走 `nonisolated static func read…` helper
  （内部 `Task.detached`），加 `itemStatsPending` 闸门；时长与分辨率只在还空着时读。
- 换集（`beginEpisodeLoad` / `loadCurrentEpisode`）与 `stop()` 重置两个闸门。

**回归**：`scripts/playback-mainthread-probe/run.sh` 对源码做结构断言，
把上述调用重新写回主线程路径会立刻 FAIL（已手工植入回归验证过）。
★ 改 `PlaybackHost.swift` / `PlayerScreen.swift` 后**必跑**这个探针。

**仍然存在的同类风险**（本次未改，因为需要有真机复现条件才敢动）：
`HLSAdProxy.ensureStarted` 内部有 `DispatchSemaphore.wait(timeout: 4)`。它目前所有
调用点都在 `Task.detached` 里（`loadCurrentEpisode` 的代理层已明确放后台，
注释写着「不能占着主线程等」），所以是安全的 —— 但**以后谁把它挪回主线程就会重演同一次事故**。
`prepareLANMode()` 只枚举接口、不等信号量，可以在主线程调。

---

## 11. 交接确认清单

接手后请逐项打勾，全部打勾说明你已经能独立改这个工程：

- [ ] `ios/` 已提交进 git，`git status` 干净
- [x] `scripts/fetch-vlckit.sh` 跑过，`Vendor/MobileVLCKit-binary/` 存在
- [x] `xcodegen generate` + `xcodebuild` 得到 `** BUILD SUCCEEDED **`
- [x] `nm -u .../RRVideo.debug.dylib | grep -c VLC` 结果 > 0（确认 VLC 没被静默降级）
- [x] 九个回归脚本全绿（2026-11-26 含 playback-recovery、homehero）
- [x] Xcode 里配好 Team，真机能 Run
- [ ] 真机允许「本地网络」权限，能添加一个 CMS 源并播出画面
- [x] 读过 §5 的 9 条不变量
- [x] 读过 type3 已完接线的局部与本地夹具证据（§7.1）
- [x] 知道 `host.js` 不能改（§5.7）

---

## 附：常用命令速查

★**三种构建用三个独立的 derivedDataPath，不要混用**（混用会互相踩缓存、出现莫名的
「找不到模块」）：`build/dev` 真机 / `build/sim` 模拟器测试。两者都别删，是增量编译的命脉。

```bash
# 生成工程（改了 project.yml 或增删文件后必须跑）
cd ios && xcodegen generate

# 真机构建（带签名，能装机）
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev -allowProvisioningUpdates build

# 纯语法验证（无签名，CI 用）
xcodebuild ... -derivedDataPath ./build/dev CODE_SIGNING_ALLOWED=NO build

# 只看错误
xcodebuild ... build 2>&1 | grep -E "error:|BUILD"

# 装到真机（设备已解锁、已连接）
xcrun devicectl device install app --device <UDID> \
  build/dev/Build/Products/Debug-iphoneos/RRVideo.app
# ★安装成功看输出里的 `App installed:` 字样；设备锁屏时 install 仍会成功，但
#   `process launch` 会报 `Locked`（这是设备状态，不是签名问题）

# 看日志（真机）
xcrun devicectl device process launch --console --device <UDID> com.rodger.rrvideo

# 跑 UI 回归（模拟器，11 条用例约 6–7 分钟；需要先起 scripts/rrmock）
xcodebuild test -project RRVideo.xcodeproj -scheme RRVideo \
  -destination 'id=<SIM-UDID>' -derivedDataPath build/sim \
  -resultBundlePath /tmp/rr.xcresult -only-testing:RRVideoUITests/HomeFlowUITests
xcrun xcresulttool export attachments --path /tmp/rr.xcresult --output-path /tmp/shots

# 离线回归脚本（无需模拟器/真机）
for p in adfilter jse spider-config jsspider series classtree ratings playback-recovery homehero source-format playback-resolve; do
  bash scripts/$p-probe/run.sh || echo "FAILED: $p"
done

# 看另一台已连接的真机画面（不需要在电脑前操作）
xcrun devicectl device capture screenshot --device <UDID> --destination /tmp/shot.png
```
