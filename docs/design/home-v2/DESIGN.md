# 首页 v2「海报墙」设计提案

- 日期：2026-12-06（已定方向；同日落地）
- 状态：**已实现（v1）**，2026-12-06 落地于 iOS
- 范围：iOS `ios/RRVideo`；关闭开关时保持现有单源首页
- 配套视觉稿：`docs/design/home-v2/wireframes.html`

---

## 已定方向

| 决策 | 结论 |
| --- | --- |
| 首屏形态 | 编辑精选大卡 + 双列大海报墙（首屏 5–7 张） |
| 点海报 | 半屏“找片源”；解析缓存命中时直接进详情 |
| 数据源 | **豆瓣 + TMDB 双主源**，互相补缺、同条目字段级择优；IMDb 补榜单/评分；AniList 只进动画/当季 |
| 年代 | TMDB 提供完整年代（电影 + 剧集）；豆瓣做补充与降级 |
| 翻译 | 系统本地翻译；标题 / 简介 / 标签必须中文；人名优先中文源、缺省保留原文 |
| 想看 | v1 做独立“想看”清单，与收藏分开 |
| 开关默认 | 默认关，设置里开 |
| 预解析 | 仅 Wi-Fi 下预热首屏 2–3 张 |
| 片单 | v1 只做“收藏片单”书签，不做自定义片单 |

---

## 0. 一句话

**把“首页 = 当前片源的推荐流”改成“首页 = 我们自己策展的海报墙”。** 目录由豆瓣 + TMDB 双主源合并（IMDb 补榜单、AniList 补动画），英文/日文内容在端侧翻译成中文；海报点开时才去用户配置的片源里做一次标题匹配，找到可播条目再进详情。

---

## 1. 目标与非目标

### 目标

1. 首屏就是影视内容推荐：编辑精选 + 双列海报墙，模式可切换。
2. 内容源与播放源解耦：媒体站负责“推荐什么”，TVBox / Emby 源负责“在哪里播”。
3. 推荐具备多种模式：**精选、类型、年代、片单**（片单 = 榜单 / 主题 / 地区 / 当季）。
4. 豆瓣与 TMDB 双主源：TMDB 提供结构化发现（类型/年代/地区/剧集），豆瓣提供中文编辑内容；同一个作品字段级择优。
5. 英文/日文数据（标题、简介、标签）在端侧翻译成中文；人名优先取豆瓣中文名，缺省保留原文。
6. “偏好与推荐”改为选择媒体站的分类（题材 / 年代 / 地区 / 内容形态）。
7. 关闭新版开关时，现有首页原样保留（但聚合模式整体移除）。
8. 网络失败、豆瓣限流、TMDB 不可达、无片源、匹配失败都有明确降级路径。

### 非目标（本期不做）

- 不做账号、云同步、服务端推荐、社区评分。
- 不做用户自建片单（预留数据模型，后续加；v1 只做收藏片单）。
- 不修改播放内核、投屏、详情页的线路/选集逻辑。
- 不抓取 IMDb 网页（当前网络对 imdb.com 返回 202/403）；IMDb 只走已验证的 GraphQL 榜单与评分。
- 不做云端翻译；只用 Apple 系统本地翻译（iOS 18+，iOS 17 回退原文）。
- 不引入第三方 SDK / 新依赖。

---

## 2. 聚合模式：整块移除

“聚合模式”指首页的多源聚合（`aggregateEnabled`），**不是**搜索页的“按片聚合”，也不是分类页的“子类聚合”。后两者保留。

### 2.1 概念边界

| 保留 | 移除 |
| --- | --- |
| 搜索页 `SearchGroup` 按片聚合 | 首页 `HomeFeedModel.aggregate` 多源第一页合并 |
| 分类页薄父类并发子类 | `SeriesMerge` / `SeriesGroup` / `SeriesCard` |
| 详情页跨源找季 `SeriesSeasons` | `aggregateEnabled` / `aggregateSiteLimit` / `aggregateAcrossRepos` |
| 换源、自动兜底、源体检 | `SourcePlanner.aggregateSites` / `AppStore.aggregateSites` |
| `mergeRepoLimit`（多仓导入合并，独立功能） | 设置页“聚合首页”“聚合源数量” |

### 2.2 代码清单

| 文件 | 处理 |
| --- | --- |
| `Core/Models.swift` | 删 `aggregateEnabled`、`aggregateSiteLimit`、`aggregateAcrossRepos`，以及 `CodingKeys` / `init(from:)` 对应行。`mergeRepoLimit` 保留。 |
| `Core/Persistence.swift` | `LooseSettings` 的对应 key 与解码行删除。 |
| `Core/SourcePlanner.swift` | 删 `aggregateSites(_:)` 整个 MARK 段。 |
| `App/AppStore.swift` | 删 `aggregateSites` 计算属性。 |
| `Core/SeriesMerge.swift` | **整文件删除**（`SeriesGroup` / `SeriesSeason` / `SeriesMerge`）。 |
| `UI/HomeFeedModel.swift` | 删 `aggregate`、`aggregateSiteCount`、`seriesGroups`、`rebuildSeries()`、多源 `allSites` 参数、按标题去重分支；恢复单源 `start(site:preferredGenres:)` / `refresh(site:)`。 |
| `UI/HomeView.swift` | 删 `sourceToolbarTitle` 聚合分支、`typeEntries` 聚合 guard、`contentSection` 系列卡分支、`seasonRefs(of:)`、`altPics(of:)`、`.task(id:)` 里的 `aggregateEnabled`。 |
| `UI/Theme.swift` | 删 `SeriesCard`；`PosterCard.showSource` 仅聚合使用，一并删除。 |
| `App/Router.swift` | 删 `.seriesDetail(SeriesRoute)` 与 `SeriesRoute`。 |
| `UI/RootView.swift` | 删 `.seriesDetail` 目标分支。 |
| `UI/DetailView.swift` | 删 `seasons:` 初始化参数（自动找季仍由 `discoverSeasons` 负责）。 |
| `UI/SourcePickerSheet.swift` | 删“选源时自动关闭聚合”。 |
| `UI/MineView.swift` | 删“聚合首页”开关、“聚合源数量”行、`editAggregateSiteLimit()`。 |
| `UITests/HomeFlowUITests.swift` | 删聚合等待注释（超时可缩回）。 |
| `scripts/series-probe` | 从 `run.sh` 去掉 `SeriesMerge.swift`；删聚合断言，保留 `TitleKey` / `SeriesSeasons` 断言。 |
| `README.md` / `HANDOFF.md` | 更新当前功能描述、设置结构、文件表、手工清单；历史 changelog 可保留。 |

> 删除后 `TitleKey`、`SeriesSeasons`、`SeasonRef` 必须保留：详情页的跨源季识别与搜索分组仍在用。
> 工程由 `ios/project.yml` 生成，删文件后需要 `xcodegen generate`（或等价方式更新 pbxproj）。

---

## 3. 新版首页的开关

- 新字段：`AppSettings.posterWallEnabled: Bool = false`（默认关）。
- 开关位置：**设置 → 内容与推荐 → 海报墙首页**。
  - 副标题：`关闭时使用经典单源首页；打开后使用豆瓣 + TMDB 双主源的海报墙，英文/日文内容自动翻译成中文。`
- 根视图：`HomeView` 改为容器，按开关选择 `PosterWallHomeView` 与 `ClassicHomeView`。`ClassicHomeView` 即现有 `HomeView` 主体。
- 切换即时生效；首页导航栈保留，用户回到首页即可看到新样式。
- 首次打开海报墙时，若口味为空，顶部显示一张“设置口味”引导卡（可关闭）。
- 关闭 = 现有单源首页。原先开着聚合的用户回落到当前源首页（聚合已不存在）。

---

## 4. 信息架构与页面结构

### 4.1 首页（精选模式）

```
┌─────────────────────────────────────────┐
│ 9:41                          ▮▮ 5G    │
│ 发现                             ⌕  ⚙   │  ← 导航栏：标题 / 搜索 / 口味
│                                          │
│ 今晚，看点好的                            │  ← 一句编辑语（可随日期/口味变化）
│ [精选]  类型  年代  片单                  │  ← 模式条（横向胶囊）
│                                          │
│ ┌──────────────────────────────────────┐ │
│ │  本周主打                             │ │  ← 编辑精选大卡（全宽）
│ │  ┌──────┐  沙丘：第三部分             │ │
│ │  │ 海报  │  TMDB 8.7 · 2026 · 科幻    │ │
│ │  │ 2:3  │  在 12 个片源中查找 →        │ │
│ │  └──────┘                             │ │
│ └──────────────────────────────────────┘ │
│                                          │
│ 为你推荐 · 因为你在看《…》         换一批 │
│ ┌──────────┐ ┌──────────┐               │
│ │  海报     │ │  海报     │               │  ← 双列大海报墙
│ │ 9.2 ★    │ │ 8.8 ★    │               │
│ └──────────┘ └──────────┘               │
│ 片名         片名                        │
│ 2026·科幻    2025·悬疑                   │
│ ┌──────────┐ ┌──────────┐               │
│ │  海报     │ │  海报     │               │
│ └──────────┘ └──────────┘               │
│                                          │
│ 继续观看                           全部 › │
│ [16:9 卡] [16:9 卡]                      │
│                                          │
│ 本周口碑 · 豆瓣 / TMDB             全部 › │
│ [海报][海报][海报][海报][海报] →         │
│                                          │
│ 新片速递                           全部 › │
│ [海报][海报][海报][海报][海报] →         │
│                                          │
│ 今日主题 · 冷门佳片                全部 › │
│ [海报][海报][海报][海报][海报] →         │
│                                          │
│ 探索片单                                  │
│ [类型] [年代] [片单广场] [榜单]            │
└─────────────────────────────────────────┘
```

**首屏设计原则**

- 首屏不放全屏 Hero；用“全宽编辑精选卡 + 双列海报”保证一屏能看见 5–7 张海报。
- 每张海报卡：2:3 海报、右下评分角标（带来源）、左上 `可播`（有解析缓存时）、标题 2 行、副标题 `年份 · 题材`。
- 译文标题在角标处显示一个极小的 `译` 字；不打断阅读，但保留来源诚实。
- 所有“片单行”可横向滑，标题右侧 `全部 ›` 进入片单页。
- 模式切换后，页面只保留编辑精选卡 + 当前模式内容。

### 4.2 类型模式

```
│ [精选]  [类型]  年代  片单                │
│ [全部] [电影] [剧集] [动画] [综艺] [纪录片] │ ← 内容形态
│ [全部] [科幻] [悬疑] [犯罪] [爱情] [喜剧]  │ ← 题材（按形态变化）
│ [动作] [动画] [奇幻] [恐怖] [历史] ...     │
│                                          │
│ 科幻 · 高分                      排序 评分 │
│ ┌────────┐ ┌────────┐ ┌────────┐         │
│ │ 海报    │ │ 海报    │ │ 海报    │         │  ← 三列网格，无限加载
│ └────────┘ └────────┘ └────────┘         │
│ ┌────────┐ ┌────────┐ ┌────────┐         │
│ │ 海报    │ │ 海报    │ │ 海报    │         │
│ └────────┘ └────────┘ └────────┘         │
│              加载更多…                    │
```

- **TMDB 为主**：`discover` 的 `with_genres` + `with_origin_country` + 年份/排序，精确且可翻页。
- 豆瓣作为补充：同一页可选叠一行“豆瓣高分/冷门佳片”的策展结果；TMDB 不可达时整页回退豆瓣 `new_search_subjects`。
- 综艺/纪录片：优先豆瓣（TMDB 的 Reality/Talk 与中文综艺分类不完全对应）。
- 排序：`口碑`（评分）/ `热门`（热度）/ `最新`（年份/新片）。

### 4.3 年代模式

```
│ [精选]  类型  [年代]  片单                │
│ [2026] [2025] [2020s] [2010s] [2000s]     │
│ [1990s] [1980s] [更早]                    │
│                                          │
│ 1990 年代 · 编辑导读                      │
│ “港片黄金年代、好莱坞类型片与华语作者电影”  │
│                                          │
│ 1990s 高分电影                     全部 › │
│ [海报][海报][海报][海报][海报] →          │
│ 1990s 高分剧集                     全部 › │
│ [海报][海报][海报][海报][海报] →          │
│ 1990s 华语经典                     全部 › │
│ [海报][海报][海报][海报][海报] →          │
```

- **TMDB 为主**：电影用 `primary_release_date.gte/lte`，剧集用 `first_air_date.gte/lte`，完整覆盖 1990s/1980s/更早，电影与剧集都有。
- 豆瓣补充：`90年代` 等电影标签生成“豆瓣经典”子片单；TMDB 不可达时回退豆瓣（电影全年代；剧集近三年 + 经典）。
- 每个年代页由 2–4 个“子片单”组成，而不是一个巨型网格。
- 年代页明确标注数据源：`TMDB · 豆瓣补充`。

### 4.4 片单模式（主题 / 榜单）

```
│ [精选]  类型  年代  [片单]                │
│ 片单广场                                  │
│ ┌──────────────┐ ┌──────────────┐        │
│ │ [3 张拼贴]     │ │ [3 张拼贴]     │        │
│ │ 豆瓣 Top 250   │ │ TMDB 高分电影  │        │
│ │ 250 部 · 豆瓣  │ │ 200 部 · TMDB  │        │
│ └──────────────┘ └──────────────┘        │
│ ┌──────────────┐ ┌──────────────┐        │
│ │ IMDb Top 250   │ │ 一周口碑榜     │        │
│ │ 250 部 · IMDb  │ │ 10 部 · 豆瓣   │        │
│ └──────────────┘ └──────────────┘        │
│ 当季新番（AniList）                全部 › │
│ [拼贴卡][拼贴卡][拼贴卡]                   │
│ 地区片单                                  │
│ [华语][港台][日韩][欧美]                   │
```

- 片单卡 = 2×2 海报拼贴 + 标题 + 数量 + 来源角标；点击进入**片单详情页**。
- 片单分四组：**榜单 / 主题 / 地区 / 当季**。
- v1 支持“收藏片单”书签（本地保存，显示在“我的”），不做自定义片单。

### 4.5 片单详情页

```
┌─────────────────────────────────────────┐
│ ‹  豆瓣电影 Top 250                      │
│                                          │
│ [拼贴图 16:9]                            │
│ 根据“看过”人数、评分与评价综合排名，每周更新。│
│ 250 部 · 豆瓣 · 已更新                    │
│ [只看可播放]                  [排序 ▾]    │
│                                          │
│ #1 ┌────┐ 肖申克的救赎  9.7              │
│ #2 ┌────┐ 霸王别姬      9.6              │
│ #3 ┌────┐ 泰坦尼克号    9.5              │
│    ...                                   │
│ ┌────┐ ┌────┐ ┌────┐                    │
│ └────┘ └────┘ └────┘                    │
└─────────────────────────────────────────┘
```

- 榜单类显示名次；主题/地区类不显示。
- `只看可播放`：开启后只展示已解析到片源的条目（只在当前可见范围解析）。
- 排序：默认按片单原始顺序；可切“评分 / 年份”。
- 片单可收藏；片单页脚标注数据来源（豆瓣 / TMDB / IMDb / AniList）。

### 4.6 点海报：找片源

```
（海报墙变暗）
┌─────────────────────────────────────┐
│            ▁▁▁                      │
│ ┌──────┐  沙丘：第三部分             │
│ │ 海报  │  TMDB 8.7 · 2026 · 科幻    │
│ └──────┘  导演 / 主演…               │
│  简介（3 行，可展开；非中文已翻译）      │
│                                     │
│  正在 12 个片源中查找…     4/12      │
│  ✓ 源 A · 已完结 · 1080P            │
│  ✓ 源 B · 更新至第 8 集              │
│  ○ 源 C · 未找到                    │
│                                     │
│  [ 播放（源 A） ]   [ 换一个来源 ]    │
│  找不到？[收藏到想看] [手动搜索]       │
└─────────────────────────────────────┘
```

- 首次点开：半屏页展示简介 + 匹配进度 + 来源；匹配缓存命中时**跳过半屏直接进详情**。
- `当前源优先`，然后按健康分并发搜索，找到 1–2 个高置信匹配就展示。
- 匹配使用合并后的全部别名（中文名、原名、英文名、罗马音）+ `TitleKey.seriesKey` + 年份 ±1 + 类型。
- 结果缓存 24h（正/负都缓存，负缓存 6h）。
- 无片源配置时，按钮变为“去添加片源”；无匹配时提供“收藏到想看 / 手动搜索”。
- Wi-Fi 下后台预热首屏前 2–3 张的解析结果；其余按需。

### 4.7 偏好与推荐 v2

```
┌─────────────────────────────────────────┐
│ ‹  偏好与推荐                      清空  │
│ 选择你爱看的，海报墙会按这些优先推荐。     │
│                                          │
│ 内容形态                                  │
│ [电影✓] [剧集✓] [动画] [综艺] [纪录片]    │
│                                          │
│ 题材                                      │
│ [科幻✓] [悬疑✓] [犯罪] [爱情] [喜剧]      │
│ [动作] [奇幻] [恐怖] [历史] [战争] ...    │
│                                          │
│ 年代                                      │
│ [2020s✓] [2010s] [2000s] [90s] [更早]     │
│                                          │
│ 地区                                      │
│ [华语✓] [日韩] [欧美] [其他]              │
│                                          │
│ 不想看                                    │
│ [恐怖] [惊悚] [情色] [短剧]               │
│                                          │
│ 数据来源：豆瓣 · TMDB · IMDb · AniList     │
│ 翻译：系统本地 · 标题/简介/标签             │
└─────────────────────────────────────────┘
```

- 保存为 `TasteProfile`（新字段），与老首页的 `preferredGenres` 分开；旧值按关键词迁移。
- 偏好只用于**排序与选片**，不硬性过滤（避免页面空掉）；“不想看”是硬过滤。
- 关闭海报墙开关时，此页恢复为现有的“按当前片源分类选择”。

### 4.8 设置

```
设置 › 内容与推荐
  海报墙首页                      [开关，默认关]
  海报墙数据源                    豆瓣 · TMDB · IMDb · AniList ›
  TMDB 读访问令牌 / API Key     已配置 / 未配置 ›
  翻译                            系统本地 · 标题/简介/标签 ›
  Trakt Client ID                （现有）
  ——
  （已移除）聚合首页
  （已移除）聚合源数量
```

- 数据源页：豆瓣（默认开）、TMDB（配置 key 后默认开）、IMDb 榜单（默认开）、AniList（默认开，仅动画区）。
- TMDB Key 存 Keychain，不写入快照/备份；保存时用 `/3/configuration` 验证并显示状态。
- 翻译页显示语言包状态（未安装时可跳系统下载）、已翻译缓存大小/清理。

---

## 5. 推荐模式与内容配方

### 5.1 精选

| 栏目 | 内容 | 来源 |
| --- | --- | --- |
| 编辑精选（大卡） | 当日主推 1 部：TMDB trending + 豆瓣一周口碑 + 偏好加权，合并后择优 | TMDB / 豆瓣 |
| 为你推荐 | 8–12 部：偏好 + 收藏/历史相似 + 高分多样性；TMDB discover + 豆瓣补充合并 | 双主源 |
| 继续观看 | 本地历史（沿用现有卡片） | 本地 |
| 本周口碑 | 豆瓣 `movie_weekly_best` + TMDB 本周 trending 合并 | 豆瓣 / TMDB |
| 新片速递 | TMDB 正在上映/即将上映 + 豆瓣新片 | TMDB / 豆瓣 |
| 今日主题 | 冷门佳片 / 治愈 / 黑色电影 / 女性 / 青春…按日轮换 | 豆瓣 tags |
| 主题片单 | 3–4 个片单卡 | 豆瓣 / TMDB |

### 5.2 类型

- 形态：电影 / 剧集 / 动画 / 综艺 / 纪录片。
- 题材：剧情、喜剧、动作、爱情、科幻、悬疑、犯罪、恐怖、奇幻、冒险、历史、战争、家庭、音乐、传记、武侠、古装、真人秀、纪录。
- **TMDB `discover` 为主**：`with_genres` + `with_origin_country` + 年份范围 + `sort_by`。
- 豆瓣补充：中文题材/地区标签；TMDB 不可达时整页回退。
- 综艺/纪录片优先豆瓣；动漫优先 TMDB + AniList，豆瓣补中文标题。
- 默认选中偏好里权重最高的题材；无偏好时默认“全部”。

### 5.3 年代

- 时间轴：2026 / 2025 / 2020s / 2010s / 2000s / 1990s / 1980s / 更早。
- **TMDB `discover` 为主**：电影 `primary_release_date`、剧集 `first_air_date`，电影和剧集都完整。
- 每个年代提供 2–4 个子片单：
  - `1990s 高分电影`（TMDB discover + 豆瓣 90年代标签补充）
  - `1990s 高分剧集`（TMDB discover）
  - `1990s 华语经典`（TMDB `with_origin_country` + 豆瓣）
  - `1999 年度`（TMDB 精确年份 + 豆瓣精确年份）
- TMDB 不可达时回退豆瓣：电影全年代；剧集近三年 + 经典，并在 UI 标注。

### 5.4 片单

**榜单**

| 片单 | 来源 / 参数 |
| --- | --- |
| 豆瓣电影 Top 250 | `subject_collection/movie_top250` |
| 豆瓣一周口碑 | `subject_collection/movie_weekly_best` |
| 正在热映 / 即将上映 | `movie_showing` / `movie_soon` |
| 热门电影 | `movie_hot` |
| TMDB 高分电影 | `/3/movie/top_rated` |
| TMDB 热门电影 | `/3/movie/popular` |
| TMDB 正在上映 | `/3/movie/now_playing` |
| TMDB 高分剧集 | `/3/tv/top_rated` |
| TMDB 热播剧集 | `/3/tv/popular` |
| IMDb Top 250 | GraphQL `chartTitles(chartType: TOP_RATED_MOVIES)` |
| IMDb 热门电影 | `MOST_POPULAR_MOVIES` |
| IMDb 高分剧集 | `TOP_RATED_TV_SHOWS` |
| 当季新番 | AniList `season` + `seasonYear` |

**主题**

冷门佳片、豆瓣高分、治愈、女性、青春、家庭、公路、音乐、传记、历史、黑色电影、武侠、古装、悬疑烧脑（豆瓣标签 + TMDB 类型组合）。

**地区**

华语、港台、日韩、欧美。TMDB `with_origin_country` 为主；豆瓣标签补充；剧集用 `美剧 / 韩剧 / 日剧 / 国产剧 / 英剧`。

**当季**

AniList 本季新番（TV / 剧场版）；豆瓣“日本动画”作为中文备份。

---

## 6. 数据源与合并策略

### 6.1 结论

| 数据源 | 角色 | 能力 | 备注 |
| --- | --- | --- | --- |
| 豆瓣 | 主源（中文编辑层） | 片单 / 榜单 / 题材 / 年代 / 地区 / 详情 / 封面 | 非官方接口，有限流风险；必须缓存 |
| TMDB | 主源（结构化发现层） | 类型 / 年代 / 地区 / 趋势 / 榜单 / 详情 / 中文元数据 | 2026-12-06 本机实测通过；Bearer 令牌优先，v3 Key 兼容；存 Keychain |
| IMDb | 榜单 / 评分补充 | Top 250、热门电影、高分/热门剧集 | 网页与高级搜索受限；只走 GraphQL 榜单 |
| AniList | 动画专用 | 当季 / 年份 / 题材 / 高分动画 | 无 key；日文/罗马音标题需中文桥接 |
| TVmaze | 兜底 | 剧集英文名 / 海报 | 现有 CoverApi 已在用，不做目录源 |

### 6.2 豆瓣可用端点（实测）

| 用途 | 端点 | 关键参数 | 字段 |
| --- | --- | --- | --- |
| 策划片单 | `m.douban.com/rexxar/api/v2/subject_collection/{id}/items` | `start` / `count`（50 上限实测可） | `title` `card_subtitle` `rating` `cover`/`cover_url` `rank` `uri` |
| 标签列表 | `movie.douban.com/j/search_subjects` | `type=movie|tv` `tag=` `sort=recommend|rank` `page_limit=20` `page_start=` | `id` `title` `rate` `cover` `episodes_info` |
| 组合检索 | `movie.douban.com/j/new_search_subjects` | `tags=电影,科幻,2025` `sort=U|S|T` `start=` | `id` `title` `rate` `cover` `directors` `casts` |
| 条目详情 | `m.douban.com/rexxar/api/v2/{movie|tv}/{id}` | — | `year` `genres` `countries` `intro` `episodes_count` `cover_url` `original_title` |
| 评分区间 | `movie.douban.com/j/chart/top_list` | `type=<genreId>` `interval_id=100:90` 等 | 按评分段的类型榜 |

已验证的片单 ID：`movie_showing`、`movie_hot`、`movie_top250`、`movie_soon`、`movie_weekly_best`、`tv_hot`、`tv_domestic`、`tv_american`、`tv_japanese`、`tv_korean`、`tv_animation`、`tv_variety_show`、`show_hot`。

已验证的标签：热门、豆瓣高分、冷门佳片、华语、欧美、韩国、日本、香港、台湾、英国、法国、印度、泰国、动作、爱情、科幻、悬疑、治愈、经典、2010年代、2000年代、90年代、80年代、70年代、60年代、更早；剧集：美剧、韩剧、日剧、国产剧、英剧、综艺、纪录片、日本动画；主题：黑色电影、女性、青春、家庭、公路、音乐、传记、历史。

**已知坑**

- 部分标签（如 `喜剧`、`恐怖`）在 `sort=recommend` 下返回空，改用 `sort=rank` 即可。
- `2020年代` 标签在列表接口为空；近期年代改用精确年份标签。
- TV 聚合片单（`tv_hot` 等）的 items 没有封面字段；改用有封面的标签列表，或懒加载详情补图。
- 图片防盗链：`img*.doubanio.com` 无 Referer 返回 418；`PosterStore` 带图床域名 Referer 实测 200；`m_ratio` 升 `l_ratio` 可用。
- 匿名配额按 IP 计：列表接口 6 次连续请求实测 200，但仍须单飞 + 缓存。

### 6.3 TMDB（双主源，2026-12-06 实测通过）

- 凭据：优先 v4 **读访问令牌**（`Authorization: Bearer`），兼容 v3 API Key；两者都存 Keychain，不进快照/备份。请求统一带 `language=zh-CN`。
- 发现：
  - `/3/discover/movie`：`with_genres`、`with_origin_country`、`primary_release_date.gte/lte`、`sort_by`、`vote_count.gte`。
  - `/3/discover/tv`：`with_genres`、`with_origin_country`、`first_air_date.gte/lte`、`sort_by`。
- 榜单/趋势：`/3/trending/{movie|tv}/week`、`/3/movie/{top_rated|popular|now_playing|upcoming}`、`/3/tv/{top_rated|popular|on_the_air|airing_today}`。
- 详情：`/3/{movie|tv}/{id}?append_to_response=credits,external_ids,translations,images`。
- 通过 IMDb ID 找中文条目：`/3/find/{tt...}?external_source=imdb_id&language=zh-CN`（按需，不批量打满）。
- 图片：`https://image.tmdb.org/t/p/w500{poster_path}`，hero 用 `original`。
- 分类映射：`CatalogTaxonomy` 维护中文题材 ↔ TMDB genre id；国家/地区 ↔ `origin_country`；年代 ↔ 日期范围。
- 归属声明：设置页/关于页/片单页标注 “This product uses the TMDB API but is not endorsed or certified by TMDB.”

**本机实测结果（Bearer 令牌）：**

- `/configuration` 200；`/genre/movie/list?language=zh-CN` 返回中文题材（动作/冒险/动画/喜剧/犯罪/纪录/剧情/家庭…）。
- `discover/tv` 1990s 返回 167 条（航海王 / 黑道家族 / 灌篮高手…）；`discover/movie` 科幻 + 1990s + 美国返回 147 条（黑客帝国 / 终结者2…）。
- `/movie/550?language=zh-CN&append_to_response=credits,external_ids,translations` 返回中文标题、简介、中文演员名与 `imdb_id`。
- `/find/tt0111161?external_source=imdb_id&language=zh-CN` 直接返回《肖申克的救赎》中文标题与简介。
- `image.tmdb.org` 海报 `w500` 200（约 89KB）；v3 `api_key` 方式也返回 200。
- 注意：未上映条目的 `vote_average` 可能为 0；discover 榜单统一加 `vote_count.gte`（如 200）过滤。

### 6.4 IMDb（榜单 / 评分）

已验证（匿名、带 `x-imdb-client-name: imdb-web-next`）：

```graphql
query {
  chartTitles(first: 50, chart: {chartType: TOP_RATED_MOVIES}) {
    pageInfo { hasNextPage endCursor }
    edges { node { id titleText { text } releaseYear { year } ratingsSummary { aggregateRating voteCount } primaryImage { url } } }
  }
}
```

- 可用 `chartType`：`TOP_RATED_MOVIES`、`MOST_POPULAR_MOVIES`、`TOP_RATED_TV_SHOWS`、`MOST_POPULAR_TV_SHOWS`。
- 分页：`pageInfo.endCursor` + `after`。
- `advancedTitleSearch` 匿名权益不可用；不做 IMDb 的题材/年代检索。
- 英文标题/简介走翻译；详情按需用 TMDB `find` 补中文标题与海报。

### 6.5 AniList（动画）

- `https://graphql.anilist.co/`，无 key；50 条/页。
- 维度：`genre`、`season`（WINTER/SPRING/SUMMER/FALL）、`seasonYear`、`sort: SCORE_DESC | POPULARITY_DESC | TRENDING_DESC`。
- 字段：`title{native romaji english}`、`synonyms`、`coverImage{extraLarge}`、`averageScore`、`popularity`、`startDate{year}`、`genres`、`format`。
- 只进动画/当季区；日文/罗马音标题先查中文源（豆瓣 suggest / TMDB find），缺失时本地翻译。

### 6.6 双主源合并：`CatalogWork`

**原则：先合并作品，再选字段；宁可分开，不可错并。**

1. **身份匹配**
   - 外部 ID 最优先：TMDB `external_ids.imdb_id` ↔ IMDb `tt`。
   - 标题 + 年份 + 类型：用 `TitleKey` 归一化后比较中文名、原名、别名；年份允许 ±1。
   - 动漫：AniList 的 `synonyms` + `seasonYear` 与 TMDB/豆瓣比对。
   - 置信度：外部 ID = 高；归一标题完全相等 + 年份相同 = 高；标题相等 + 年份 ±1 = 中；其余不合并。
   - 低置信时保留两张卡，不猜。

2. **字段择优**

| 字段 | 规则 |
| --- | --- |
| 中文标题 | 优先 TMDB `zh-CN` / 豆瓣中文名中更干净的一条（CJK、2–40 字、无噪声词）；都没有则本地翻译原名 |
| 海报 | 按解析度与竖版比例择优；两张都保留为 alternate，主图加载失败自动换另一张 |
| 评分 | 选评价人数更多的一方（更可靠）；卡片显示主评分 + 来源角标，详情页并列展示豆瓣/TMDB/IMDb |
| 简介 | 中文优先：豆瓣中文简介 / TMDB `zh-CN` overview 中更长、更干净的一条；无中文则翻译 |
| 类型标签 | 两边映射到统一中文分类后取并集；不翻译标签 |
| 年份/日期 | TMDB 精确日期用于年代/排序；卡片显示年份 |
| 导演/演员 | 优先豆瓣中文名；缺失用 TMDB 原名；人名不做机器翻译 |
| 集数/时长 | 取非空且更完整的一方 |

3. **数据源路由**

| 场景 | 主 | 辅 |
| --- | --- | --- |
| 类型 / 年代 / 地区 | TMDB | 豆瓣补充；TMDB 失败时整页回退豆瓣 |
| 精选 / 本周口碑 / 新片 | TMDB + 豆瓣 | 合并去重 |
| 豆瓣 Top250 / 主题标签 | 豆瓣 | TMDB 补中文/海报 |
| IMDb 榜单 | IMDb | TMDB `find` 补中文；本地翻译 |
| 动画 / 当季 | AniList | 豆瓣/ TMDB 补中文标题 |
| 综艺 / 纪录片 | 豆瓣 | TMDB 补充国际纪录片 |

### 6.7 机器翻译（系统本地）

- 目标：**标题、简介、标签必须中文**；人名优先中文源，缺省保留原文（不做人名机翻，避免错译）。
- 引擎：Apple `Translation` 框架（iOS 18+）。
  - iOS 26+：可用 `TranslationSession(installedSource:target:)` 在后台批量翻译，配合 `LanguageAvailability` 与 `prepareTranslation`。
  - iOS 18–25：用 SwiftUI `translationTask` 宿主获取会话；或仅在详情页翻译。
  - iOS 17：无框架，回退原文，并显示 `译` 按钮/提示。
- 顺序：TMDB `language=zh-CN` → 豆瓣中文 → 系统翻译 → 原文（带 `译` 标记）。
- 语言包：首次使用检查 `LanguageAvailability`（en/ja → zh-Hans）；未安装时在设置页提示下载，不阻塞首页。
- 缓存：`TranslationCache`（源文本 hash + 目标语言），标题 90 天、简介 30 天；列表标题可批量翻译，简介只在打开详情时翻译。
- 展示：译文标题旁显示极小 `译` 字；详情页注明“机器翻译”。
- 隐私：端侧翻译，文本不出设备；不接云端。

---

## 7. 技术设计

### 7.1 模型

```swift
enum CatalogSource: String, Codable, Sendable { case douban, tmdb, imdb, anilist }

enum CatalogKind: String, Codable, Sendable { case movie, tv, anime, variety, documentary }

/// 单个 provider 的原始条目。
struct CatalogRecord: Identifiable, Hashable, Codable, Sendable {
    var id: String                 // "tmdb:movie:693134" / "douban:1292052" / "imdb:tt0111161" / "anilist:195539"
    var source: CatalogSource
    var sourceID: String
    var title: String
    var originalTitle: String
    var aliases: [String]
    var year: Int?
    var poster: String
    var rating: Double?            // 统一 10 分制
    var ratingCount: Int?
    var kind: CatalogKind
    var genres: [String]
    var regions: [String]
    var intro: String
    var episodes: Int?
    var imdbID: String?
}

/// 合并后的作品，页面只消费它。
struct CatalogWork: Identifiable, Hashable, Codable, Sendable {
    var id: String                 // 优先 TMDB id，其次豆瓣 id
    var title: String              // 保证中文
    var originalTitle: String
    var aliases: [String]
    var year: Int?
    var poster: String
    var posterAlternates: [String]
    var rating: Double?
    var ratingSource: String       // 豆瓣 / TMDB / IMDb / AniList
    var ratingCount: Int?
    var kind: CatalogKind
    var genres: [String]
    var regions: [String]
    var intro: String
    var introIsTranslated: Bool
    var titleIsTranslated: Bool
    var episodes: Int?
    var sources: [CatalogRecord]   // 原始记录，详情页展示多源评分
}
```

`TasteProfile` 不变：`media / genres / eras / regions / blockedGenres`。

### 7.2 Provider 与合并

```swift
protocol CatalogProvider: Sendable {
    var source: CatalogSource { get }
    func fetch(_ query: CatalogQuery, page: Int) async throws -> [CatalogRecord]
    func detail(_ record: CatalogRecord) async throws -> CatalogRecord
}
```

- `DoubanProvider`：片单 / 标签 / 组合检索 / 详情；空响应金丝雀。
- `TMDBProvider`：discover / trending / top_rated / popular / 详情 / find；Keychain key。
- `IMDbProvider`：四个 `chartTitles` 榜单 + 分页。
- `AniListProvider`：动画季节/题材/年份。
- `CatalogService`：注册表、并发限流、缓存、失败逐源隔离。
- `CatalogMerger`：按 §6.6 匹配记录 → `CatalogWork`；字段择优。
- `TranslationService`：按 §6.7 翻译标题/简介；缓存；`译` 标记。

### 7.3 缓存与限流

| 数据 | TTL | 说明 |
| --- | --- | --- |
| 片单/榜单列表 | 30–60 分钟 | 先读磁盘缓存立即渲染，再后台刷新 |
| 条目详情 | 7 天 | 只对打开详情的条目请求 |
| 解析结果 | 24h（负 6h） | `catalogresolve_v1|<workID>` |
| 翻译 | 标题 90 天 / 简介 30 天 | 按源文本 hash |
| 封面 | PosterStore 现有策略 | 豆瓣图床需要 Referer；`m_ratio` 升 `l_ratio` |

- 每个 provider 一个 `Gate`：单飞、最小间隔 300–500ms（豆瓣更保守）、429/418 退避。
- 首屏只加载：编辑精选素材 + 为你推荐 + 1 个片单行；其余滚动到可见再加载。
- 首屏预算：缓存命中 < 300ms；冷启动 < 3s（逐区骨架）。
- 磁盘缓存：`Caches/Discovery/<hash>.json`，总大小上限 50MB，LRU 裁剪。
- TMDB Key 存 Keychain；不写入快照/备份。

### 7.4 片源匹配

1. 先查解析缓存（workID）。
2. 用合并后的全部别名（中文名、原名、英文名、罗马音）+ `TitleKey.displayBase` 构造查询。
3. 搜索源：`store.searchableSites`（当前源置顶 + 健康优先），最多 12 个，找到 2 个高置信匹配即停止。
4. 评分：标题归一完全相等 +0.5；基名相等 +0.4；包含 +0.2；年份相等 +0.2，±1 +0.1；类型匹配 +0.1。阈值 ≥0.75 直接可播，0.5–0.75 展示候选，<0.5 视为未找到。
5. 多季：`TitleKey.seasonOf`；无季号时优先第 1 季，并标注“共 N 季”。
6. 无匹配：半屏页提供手动搜索、收藏想看、换一部。
7. 并发 2 条，由 `SourceScheduler` 限流；滚动离开取消。
8. Wi-Fi 预热首屏前 2–3 张；其余按需。

### 7.5 路由与文件规划

新增路由：

```swift
case posterWallPlaylist(PlaylistRoute)   // 片单详情
case posterWallGrid(GridRoute)           // 类型/年代/全部网格
case posterWallPreferences               // 偏好 v2（或复用 .preferences）
```

新增文件：

```
Core/Discovery/
  CatalogModels.swift          // Record / Work / Playlist / Query
  CatalogTaxonomy.swift        // 中文题材 ↔ 豆瓣 tags / TMDB genre ids / AniList genres
  CatalogProvider.swift
  DoubanProvider.swift
  TMDBProvider.swift
  IMDbProvider.swift
  AniListProvider.swift
  CatalogService.swift
  CatalogMerger.swift          // 双主源合并 + 字段择优
  TranslationService.swift     // Apple Translation + 缓存
  CatalogCache.swift
  CatalogResolver.swift
UI/PosterWall/
  PosterWallHomeView.swift
  PosterWallModel.swift
  PosterWallComponents.swift
  PosterWallGrid.swift
  PlaylistDetailView.swift
  ResolveSheet.swift
  TasteProfileView.swift
  WatchlistView.swift          // 想看
```

修改：

- `AppSettings` 增加 `posterWallEnabled`、`tasteProfile`、`collectionBookmarks`（或独立快照字段）；`LooseSettings` 同步。
- `KeychainStore` 增加 TMDB key 读写；设置页增加 TMDB Key / 翻译状态。
- `HomeView` 改为容器（`ClassicHomeView` / `PosterWallHomeView`）。
- `Router` / `RootView` 增加 3 个路由；`MineView` 增加“想看 / 收藏片单”入口。
- `PosterImage` 新增目录条目直链海报的轻量组件（复用 `PosterStore`）。
- 备份：`TasteProfile`/`posterWallEnabled` 进快照；TMDB key 不进备份。

### 7.6 测试

- 离线 probe：
  - `scripts/catalog-probe`：固定 JSON 夹具断言豆瓣/TMDB/IMDb/AniList 解析、分类映射、合并、字段择优、排序。
  - `scripts/catalog-match-probe`：标题/年份/季号匹配评分与阈值。
  - `scripts/translation-probe`：CJK 检测、缓存 key、译文选择顺序（不真正调用系统翻译）。
- UI 测试：
  - `-posterWall 1` 开启新版首页，断言模式条、片单行、片单详情、找片源半屏页。
  - 关闭开关仍走经典首页。
- 手工：豆瓣限流、TMDB 401/超时、翻译语言包缺失、无片源、无匹配、封面 418、IMDb 不可达、AniList 限流。

---

## 8. 分阶段实施

| 阶段 | 内容 | 预估 |
| --- | --- | --- |
| P0 | 拆除聚合（§2 清单）；编译与现有测试 | 0.5–1 天 |
| P1 | 目录数据层：Catalog 模型、豆瓣/TMDB provider、合并器、缓存、probe | 3–4 天 |
| P2 | 海报墙骨架：开关、容器、精选首屏、编辑精选、为你推荐 | 2–3 天 |
| P3 | 模式页：类型/年代/地区（TMDB 主）、片单、片单详情、网格分页 | 3–4 天 |
| P4 | 找片源闭环：解析服务、半屏页、缓存、只看可播放、预热 | 2 天 |
| P5 | 偏好 v2 + 想看 + 收藏片单 + 翻译服务/语言包提示 | 2–3 天 |
| P6 | IMDb/AniList 接入、离线/错误态、UI 测试、截图、HANDOFF | 2–3 天 |

**最小可用切片**：P0 + P2 壳 + 豆瓣/TMDB 3 个固定片单 + P4 解析闭环。先验证“海报墙 → 找片源 → 播放”，再扩模式与翻译。

---

## 9. 风险与边界

1. **豆瓣非官方接口**：变更/限流。Provider 隔离、缓存优先、空响应金丝雀、逐区降级。
2. **TMDB 可达性**：2026-12-06 本机实测可直连，但移动网络仍可能超时。所有 TMDB 页面必须有豆瓣回退；Key 失效时设置页明确提示。
3. **翻译质量**：标题机翻可能生硬；优先 TMDB zh-CN/豆瓣中文，翻译只做兜底。人名不机翻。语言包缺失时不阻塞首页，显示 `译` 提示。
4. **合并误判**：同名/翻拍/不同季。外部 ID + 标题 + 年份 + 类型四重校验；低置信不合并，保留两张卡。
5. **可播率**：媒体站热门不等于用户片源有。点击时匹配、缓存、“只看可播放”、想看清单、手动搜索兜底。
6. **首屏性能**：双主源请求叠加。首屏 3–4 个请求，其余懒加载；每区独立缓存/骨架。
7. **数据合规**：仅个人使用公开元数据；标注豆瓣/TMDB/IMDb/AniList 来源；IMDb 非商业使用；TMDB 归属声明。
8. **工程删除风险**：删除 `SeriesMerge`/`SeriesCard` 后要跑 `series-probe`（保留 TitleKey 断言）与经典首页 UI 测试。

---

## 10. 已确认，无需再问

- 首屏：编辑海报墙（双列）。
- 点击：半屏找源，缓存命中直进详情。
- 数据源：豆瓣 + TMDB 双主源；IMDb 榜单；AniList 动画。
- 年代：TMDB 补全，豆瓣兜底。
- 想看：v1 独立清单。
- 开关：默认关。
- 预解析：Wi-Fi 预热首屏 2–3 张。
- 片单：v1 只做收藏片单。
- 翻译：系统本地翻译；标题/简介/标签中文，人名优先中文源。

剩余是实施细节（TMDB key 验证、语言包引导、合并阈值、缓存容量），不需要再定产品方向。
