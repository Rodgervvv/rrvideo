# RR影视 · iOS 工程交接文档

> **本文是 iOS 侧唯一交接入口。** 读完这一篇就能接手，不需要先读别的。
>
> - 功能清单与「已知边界」→ `README.md`
> - 逐项功能盘点、平台取舍、142 条验收点、分阶段门禁 → `../docs/IOS_PORT_PLAN.md`
> - 鸿蒙原工程的权威文档 → `../HANDOFF.md`（**仅作行为基线参考**，不要照它的 ArkUI 结论改 iOS 代码）
>
> 最后更新：**2026-11-26（第十五批：正式待办收尾）**。当前验证到「iPhoneOS 目标编译通过 +
> **八个 macOS 侧回归脚本**通过 + `testHomeFlow` 等 **5 条 XCUITest 全绿**
> （iPhone 18 Pro Max / iOS 27.2 模拟器）+ iPhone 15 Pro Max 已重新签名安装并启动」。
> 本轮新增：失败自动原地重试与切线路、8 秒断流 watchdog、耳机拔出/来电中断、
> AV 路径拖动预览、VLC 睡眠定时修复、高清海报开关接线、主页/海报/迷你条/播放面板无障碍标签。
> 播放内核真机解码、广告代理、AirPlay、PiP 悬浮窗、后台/长时性能仍待真机（§7.4）。

---

## 0. 三分钟现状

| 项 | 值 |
|---|---|
| 工程位置 | `ios/`（与原鸿蒙工程 `entry/` 同级，**互不影响**，iOS 改动不碰 `entry/`） |
| Bundle ID | `com.rodger.rrvideo`（与鸿蒙版相同字符串，但两者是不同平台的独立应用） |
| 目标设备 | iPhone 15 Pro Max（430 × 932 pt），iPhone-only（`TARGETED_DEVICE_FAMILY=1`） |
| 最低系统 | iOS 17.0 |
| 技术栈 | SwiftUI + UIKit 混合；无第三方 UI 库 |
| 代码规模 | 53 个 App `.swift` / 约 15.8k 行；另有 QuickJS C 桥 445 行、`host.js` 428 行、1 个 UI 测试（5 条用例） |
| 工程生成 | XcodeGen（`project.yml`）→ `RRVideo.xcodeproj`（**`.xcodeproj` 可随时重新生成，不要手改**） |
| 构建状态 | 设备版与模拟器版均 `** BUILD SUCCEEDED **`（`CODE_SIGNING_ALLOWED=NO`） |
| 产物 | `RRVideo.app` ≈ 109MB（含 MobileVLCKit 动态框架 1GB 源中的 arm64 切片），`RRVideo.debug.dylib` ≈ 11.7MB |
| 功能完成度 | CMS / Emby / type3（JS 源）/ 搜索 / 详情 / 播放双内核 / 广告过滤 / 设置 / 备份 / 扫码 **已做**；XBPQ **不做** |
| 模拟器状态 | iPhone 18 Pro Max / iOS 27.2 跑通：首页 → 分类 → 详情 → 起播（横屏）→ 设置面板 → 三个 Tab 全链路，5 条 XCUITest 全绿（§8.1.1） |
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
bash scripts/sync-builtin-sources.sh   # 从 ../entry/rawfile 合并私有内置源
xcodegen generate               # 生成 .xcodeproj（是生成物，不要手改）
```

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
bash scripts/sync-builtin-sources.sh   # 从 ../entry/rawfile 合并私有内置源
xcodegen generate
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build CODE_SIGNING_ALLOWED=NO build
```

`xcodegen` 未安装：`brew install xcodegen`。首次编译约 3–5 分钟（QuickJS + VLCKit 链接）。
`project.yml` 已保存个人 Team、iPhone-only 与 Mac 端证书配置，重新生成工程不会丢签名。
`BuiltinSources.json` 是本地私有文件，已被 gitignore；不要把它或其中的源地址公开。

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
```

全部必须全绿再动代码。它们直接在 macOS 上编译同一份源码运行，
**是这套工程唯一能自动化验证的部分** —— 改动广告、配置解析、`JSSpider.swift`、`rr_qjs.c`、
`TitleKey`、`ClassTree` 或 `CategoryFilters` 后务必重跑。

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

1. **不带内置源**：`BuiltinSources.json` 不入库。需要开箱即用就把私有文件放进 App 资源，首次启动自动导入（`AppStore.bootstrapIfNeeded()`）。
2. **不公开去广告实现细节**，不公开源域名/接口清单。
3. **不作公开分发**：ATS 全放开 + 私有源解析，不具备上架条件，也不该上架。

> 代码内部标识 `tvbox` / `TvBoxConfig` 等**有意保留**（与鸿蒙版一致），不要「优化」成别的名字 —— 配置解析要靠这些字段名对齐 TVBox 生态。

### 2.3 与鸿蒙版的关系

| | 鸿蒙版 `entry/` | iOS `ios/` |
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
| `CategoryFilters` | Core/CategoryFilters.swift | **纯函数**：分类页二级筛选器的装配（源 filters 优先，缺失才补排序/年份/地区） | 不联网、不碰 UI |
| `EmbyService` | Core/EmbyService.swift | 登录、分类、列表、详情、搜索；稳定 DeviceId、400ms 串行闸门 | —— |
| `PlaybackResolver` | Core/SourceService.swift | 把「播放串里的一段 URL」变成真正可播的 `PlaybackSource`（直链判定 / 落地页抽链） | 不选内核 |
| `PlaybackHost` | Playback/PlaybackHost.swift | 全局唯一播放会话：选内核、加载、进度、续播、连播、播控中心 | 不做 UI |
| `PlayerScreen` | Playback/PlayerScreen.swift | 全屏播放器 UI + 手势层 + 顶栏四键（返回/画中画/横竖屏/AirPlay）+ 右下角设置面板 `PlayerPanelSheet` | 不直接操作 AVPlayer |
| `OrientationManager` | App/AppOrientation.swift | 方向锁（浏览竖屏 / 播放放开并主动横屏）+ 窗口 safeArea/keyWindow | 不管播放状态 |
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

> 行数为 2026-11-23 实测，仅供判断体量，不要当精确断言。

| 文件 | 行 | 职责 | 动它的风险 |
|---|---:|---|---|
| `UI/MineView.swift` | 842 | 我的 / 收藏历史 / 设置四页 / 诊断 / 关于 / 备份 | 低（纯 UI，但塞了 6 个页面，改前先搜 struct 名） |
| `UI/HomeView.swift` | 640 | 沉浸 Hero（信息层居中）+ 继续观看 + 媒体类型圆钮（点进分类二级页）+ 海报网格；片源胶囊在 Hero 左上角 | 中（Hero 定时器、滚动手势） |
| `Playback/PlayerScreen.swift` | 953 | 全屏播放器 UI、手势层、顶栏（返回/画中画/横竖屏/AirPlay）、进度条 + 右下角设置 + **`PlayerPanelSheet`（所有杂项唯一入口）**、安全区手动让位 | **高**（手势必须与控件分层；顶栏 4 秒自动隐藏会从 AX 树消失） |
| `UI/DetailView.swift` | 709 | 详情页、线路/选集、续播标记、换源、相似推荐 | 中 |
| `Playback/PlaybackHost.swift` | 660 | 播放会话总控 + type3 `play` 接入 + 方向/PiP 接线 | **最高**（全局唯一，改错全站不能播） |
| `UI/Theme.swift` | 560 | **夜间色板（唯一外观）**、字号、通用组件（PosterCard/SettingRow/ChipView/玻璃层） | 中（改色板影响全站） |
| `UI/SearchView.swift` | 534 | 并发搜索、按片聚合、按源视图、排序、分页 | 中 |
| `Core/AdFilter.swift` | 521 | 广告规则引擎（**有回归脚本**） | 低（有脚本兜底），但改常量要同步跑脚本 |
| `App/AppStore.swift` | 461 | 全局状态 + 快照 + 备份包 | **高**（快照不兼容 = 老用户数据全丢） |
| `UI/ConfigListView.swift` | 450 | 配置列表 + 三种添加表单 + 扫码 | 低 |
| `Core/EmbyService.swift` | 435 | Emby 全套 | 中（DeviceId 与限频是硬要求） |
| `Core/HLSAdProxy.swift` | 433 | 本机代理（NWListener） | 中（改错 = 播放直接挂） |
| `Core/TextUtils.swift` | 331 | 从播放串抽集数、清洗标题、去噪词 | 中（正则很脆） |
| `Core/Models.swift` | 309 | 所有模型 + 枚举 + `AppSettings`（自定义解码保兼容） | **高**（模型字段改动要考虑旧快照） |
| `Core/CMSParser.swift` | 302 | CMS JSON/XML 解析 | 中 |
| `Core/NetworkClient.swift` | 374 | HTTP、UA、超时、配置解析（明密文/多仓/type3/parses） | 中 |
| `Core/JSSpider.swift` | 250 | type3 五入口 + 结果规整 + 播放头 | 中（有 macOS 全链路探针） |
| `UI/HomeFeedModel.swift` | 269 | 首页数据模型（单源 + 聚合共用） | 中 |
| `App/DialogCenter.swift` | 253 | alert / prompt / toast | 低 |
| `Core/MetaService.swift` | 245 | 豆瓣 + 百科 | 中（限流相关） |
| `Core/JSEngine/JSEngine.swift` | ~230 | QuickJS Swift 封装 + 资源定位 | 低 |
| `Core/Persistence.swift` | ~120 | 快照原子读写 | 中 |
| `Core/PosterStore.swift` | ~210 | 海报缓存双池 | 中（文件名哈希勿改） |
| `Core/JSEngine/rr_qjs.c` | 445 | C 桥（**有回归脚本**） | 低（有脚本） |
| `Resources/js/host.js` | 428 | TVBox 生态 API（**原样来自鸿蒙版，勿改**） | 高（改了 type3 全废） |
| 其它 UI（Category/Search/Splash/Root/QRScanner） | ~600 | 各自独立页面 | 低 |
| `App/Router.swift` | ~60 | `enum Route` 单栈路由 | 中（加页面要同时改这里和 RootView） |

---

## 5. 关键不变量（改了会连环炸）

### 5.1 播放器：全局只有一个 `PlaybackHost.shared`
`AVPlayer` 与 `VLCMediaPlayer` 在同一时刻只能有一个在跑。切内核时必须 `player.pause()` + `replaceCurrentItem(nil)`
或 `vlc.stop()`，否则会出现「两个声音叠着放」。
`stop()` 里必须复位：`isFullPlayerPresented / isPlaying / position / duration / title / episodeTitle / isIdleTimerDisabled / nowPlayingInfo`。

**症状**：退出播放器后状态栏常亮、锁屏还在播、迷你条卡住不动 → 一定是某条路径漏了复位。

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
- `OrientationManager` + `RRVideoAppDelegate` 把浏览页锁竖屏；全屏播放器**放开 mask 并主动请求横屏**
  （默认横屏，见 **5.23**）。删除 delegate hook 会让详情/首页在横屏进入未适配布局。
- 媒体类型圆钮的类型色渐变固定写在 `UI/MediaTypeCatalog.swift`；封面会叠加当前 Feed 里该类型的
  第一张海报，所以**换源后封面会变**，这是设计如此，不要改成写死图片。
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
- 上方是**常驻的二级筛选器**：每个维度一行（标签 + 横向胶囊，「全部」恒在首位）。
- 维度装配见 `CategoryFilters.build`：`t`（源分类表的子分类，≥2 个才出）→ `by`（源给了用源的，否则合成）
  → 源提供的其它维度（年代/地区/语言/字母…，键名映射 `class→t`、`order→by`）
  → 源没给才补 `year`/`area`（Emby 补 `dir`/`watched`，**不给年份**：这台 Emby 实测忽略年份过滤）。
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
| **v5（定稿，2026-11-26 晚）** | Hero 高 `min(530, max(360, width*1.22))`；过渡带 **56pt**；**指示器移出 Hero**，画在过渡带收尾处；`PosterImage` 竖图**顶部对齐裁切** | ✅ 见下 |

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
  距离「媒体类型」约 12pt。留在图内的话，图底 22pt 留白 + 图外 56pt 渐变带 = 78pt 空档。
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

### 5.18 左滑返回只在二级页挂；震动是设置项

- `EdgeSwipeBack` 是一个贴在左边缘 26pt 的 `Color.clear + DragGesture`（原生导航栏被 `.toolbar(.hidden)` 藏了，
  系统手势一并失效，所以要自己补）。
- **一级 tab 的根页不能挂**：没有上一页，`dismiss()` 是空操作，但震动照发 —— 边缘一划就白震一下。
  `SearchView` 因此按 `isRoot` 分支挂载；`HomeView` / `MineView` 从来就不挂。
- **震动可关**：`AppSettings.swipeBackHaptic`（默认 `true`），设置页「播放设置 → 进度与手势 → 左滑返回震动」。
  修饰器签名 `edgeSwipeBack(haptic:_:)`，调用点从 `store.settings` 取，别在修饰器里读 UserDefaults
  （设置是快照 JSON 的一部分，不走 `@AppStorage`）。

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

### 5.23 ★播放器：默认横屏 + 竖屏显示状态栏 + 独立画中画（2026-11-26 用户要求）

用户原话：「点击播放默认横屏，且自带横竖屏切换按钮，竖屏下需要显示系统状态栏；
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
  重试不滥用到竖屏方向：手动「切竖屏」被拒时重试也救不了，反而会在后台把人按回横屏。
- ★`errorHandler` **绝不能写 `{ _ in }`**。转屏失败是**完全静默**的：不抛错、不弹窗、界面原地不动，
  只走 errorHandler。把它写成空闭包，等于把唯一的诊断线索扔掉 —— 本轮就是靠它一行日志定案的。
- 用 `.landscapeRight` 不用 `.landscapeLeft`：刘海在左侧，右侧那排按钮（PiP / 旋转 / AirPlay）不受影响。
- 离开播放器（`collapse()` / `stop()`）必须 `exitPlayer()` 回 `.portrait`。
  退出时也会出现一次 `已请求：portrait；受支持：landscapeRight` 的报错，随后自然回正 —— 属正常。
- 验收（模拟器实测通过）：`[ui] 进播放器后 方向=横屏 956x440` / `退出播放器后 方向=竖屏 440x956`。

**② 横竖屏切换按钮**

- 顶栏右侧 `rectangle.landscape.rotate` / `rectangle.portrait.rotate`，`accessibilityIdentifier = "player-rotate"`。
- 点击走 `togglePlayer(currentlyLandscape:)`：mask 保持 `.allButUpsideDown`，只改请求方向。
- 按钮图标与当前方向**取反**：横屏时显示「切竖屏」的图标。
- 实测横→竖→横三段全绿（`956x440 → 440x956 → 956x440`）。

**③ 竖屏显示系统状态栏 / 横屏隐藏**

- 根部 `.ignoresSafeArea()` 拿**整屏**尺寸，安全区**手动让位**（2026-11-26 第二批改法，见 ⑤）。
  早先「根部不忽略安全区、控件自动落在安全区内」的写法在横屏下失效：
  `GeometryReader` 拿到的是扣掉刘海之后的尺寸，画幅换算与手势映射都会偏。
- 方向判断用几何而不是 `OrientationManager.isLandscape`：`screen.width > screen.height`。
  **旋转动画期间几何和 `interfaceOrientation` 会短暂不一致**，用几何判断不会来回跳。
- `.statusBarHidden(landscape)`：竖屏显状态栏（用户要求），横屏藏掉给画面让位。
- `.persistentSystemOverlays(.visible)`：**Home 指示条两向都保留**。
  早先横屏用 `.hidden` 藏它，看起来「干净」但底部控件会直接贴着屏幕物理边缘；
  改成一律 `.visible` + `padBottom = insets.bottom + 10/16` 让位，观感与系统原生播放器一致。
- 画幅换算（16:9 / 4:3 居中）要用 `screen` 而不是 `geo.size`（根部忽略安全区后两者相等，
  但仍按 `screen` 写，避免将来有人把根部 `.ignoresSafeArea()` 拿掉时静默算窄 27pt）。
- ★**不要拿 `app.statusBars` 断言状态栏**：iOS 17+ 状态栏归 SpringBoard 进程，
  XCUITest 侧 `app.statusBars.count` **恒为 0**（实测竖屏有状态栏时也是 0）。
  判据只能是**导出截图看顶部有没有那条时间/电量栏**（本轮 `06b-player-portrait` 截图为证）。

**④ 独立画中画（`Playback/PiPPresenter.swift`）**

- ★**左上返回与小窗是两个动作**：`player-back` → `collapseToApp()`（只收起全屏、回竖屏迷你条），
  不启动 PiP；`player-pip` → `PiPPresenter.start()`。
  从 PiP 里按「返回 App」时 `collapseToApp` 会先 `PiPPresenter.stop()`，
  否则出现「App 里一个、悬浮窗里还一个」。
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

**b. 杂项全进右下角 `PlayerPanelSheet`**

- 播放器 chrome 只剩：左上返回、标题、右侧 PiP / 横竖屏 / AirPlay、中间 快退-播放-快进、
  底部进度条 + 定时关闭胶囊 + **右下角`slider.horizontal.3`「设置」胶囊**（`player-settings`）。
- 面板（`presentationDetents([.large])`）依次是：选集（线路 chips + 集号网格，选中即 `dismiss()`）/
  播放速度（0.5–2×，同步写 `store.settings.preferredRate`）/ 画幅（VLC 下 disabled + 说明）/
  音轨 / 字幕（仅 VLC，含「关闭」）/ 定时关闭（15/30/45/60 分 + 剩余时间与取消）/
  播放选项（自动连播 / 自动续播 / 保持屏幕常亮 三个 `SettingRow` toggle）。
- 旧的 `EpisodePickerSheet` 与 `PlayerSettingsSheet` 两个文件**已删**，只剩 `PlayerPanelSheet`。
- 顶栏/中间/底栏图标统一走 `iconCircle(_:size:dimmed:symbol:)`（38×38 圆底 + `black.opacity(0.35)`），
  避免各按钮尺寸不一（旧版就是这个毛病）。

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
`player-rotate` / `player-pip` / `player-back` / `player-settings` 四个标识都存在；
进播放器后窗口 `956x440`（横屏）；按 `player-rotate` 能切到 `440x956` 再切回 `956x440`；
按 `player-settings` 打开面板、断言面板里 ≥3 个含「×」的倍速胶囊 + `panel-episodes` 存在 +
截图 `06f-player-panel` + 点「完成」关掉；退出后回 `440x956` 且 `player-back` 消失（证明确实收起了）。

- ★★**控制条 4 秒自动隐藏，隐藏时 `player-*` 全部从无障碍树消失**。
  测试里点按钮前必须 `ensurePlayerControls()`（查不到就点一下画面叫回来）。
  不这么做会得到「播放器缺少横竖屏切换按钮」的**假失败** —— 本轮连挂两轮就是这个原因。
- ★**不要为了「露出控件」去点画面**：那一下是**切换**，控件本来是显示的，点一下反而把它藏了。
  `05-player` 截图之前什么都不用点。
- 真机额外验：PiP 悬浮窗在 App 退后台后继续播、VLC 下 PiP 按钮 toast、AirPlay。

### 5.24 工程收整与保洁约定（2026-11-26）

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
| 多季合并 | **已做**（2026-11-26）：`Core/TitleKey` 归一 + `Core/SeriesMerge` 聚合，首页出「共N季」系列卡；点进详情带各季，可切季。回归脚本 `scripts/series-probe/run.sh` | 同一部剧在不同源命名差异过大（如「庆余年 第二季」vs「庆余年2」）仍可能分家，靠 `TitleKey` 的季标记表兜 |
| Trakt 评分 | **已接完**（2026-11-25）：设置页「评分来源 → Trakt Client ID」填入即生效，留空则该 chip 不显示 | 若要改成 OAuth 登录式（而非手填 client_id），再动 `RatingsApi.fetchTrakt` |
| 无障碍走查 | **主要页面已补**（2026-11-26）：Hero、`PosterCard`、迷你播放条、播放面板、播放器顶栏/中央控件均有标签。全站 VoiceOver 逐页走查与 Dynamic Type 仍待真机 | `UI/HomeView.swift`、`UI/Theme.swift`、`Playback/PlayerScreen.swift` |
| 播放恢复 | **已做**（2026-11-26）：失败先原地重试 2 次，再自动切下一线路 2 次；8 秒无进展触发同一恢复流程；跨源换片需重建详情，不在自动恢复内 | `Core/PlaybackRecoveryPolicy.swift`、`Playback/PlaybackHost.swift`、`scripts/playback-recovery-probe` |
| 音频中断 | **已做**（2026-11-26）：来电/中断暂停并在 `shouldResume` 时恢复；耳机拔出即暂停 | `PlaybackHost.installAudioObservers()` |
| 拖动预览 | **已做**（2026-11-26，仅 AVPlayer）：2 秒一档抽帧缓存；VLC 自绘不提供缩略图 | `PlaybackHost.previewImage(at:)`、`PlayerScreen.scrubBar` |
| 高清海报 | **已接线**（2026-11-26）：设置开关经 EnvironmentKey 作用到所有 `PosterImage` | `UI/PosterImage.swift`、`App/RRVideoApp.swift` |
| 外挂字幕 | 未做（系统内核不支持，VLC 路径支持轨选择） | 若要做，走 VLC 侧 + 字幕文件下载 |
| 弹幕 | 未做（原工程也没有） | —— |

### 7.4 真机验收 —— 三个只有真机能回答的问题

1. **广告代理会不会被 AVPlayer 接受？** 鸿蒙版就是死在这条（`127.0.0.1` 媒体源报
   `CONTAINER_ERR-unsupport container format type`）。iOS 理论上没这个限制，但没验证过。
   **验证方法**：真机播一个 m3u8 源，看 hilog/Console 是否有代理请求日志，播放是否正常。
2. **VLC 路由能不能解 MKV / HEVC / DTS？** 编译进去 ≠ 能解。找一个 MKV 源实测。
3. **AirPlay 能不能投？** `AVRoutePickerView` 已接在 AVPlayer 路径；VLC 路径不可投（界面已隐藏入口）。
   需要 Apple TV 或支持 AirPlay 的电视。

另外要验：本地网络权限弹窗（拒绝后代理全废）、后台/锁屏播控、耳机拔出暂停、来电打断、
蜂窝/WiFi 切换、长时间播放的耗电与内存（VLC 尤其）。

**2026-11-26 新增、仅完成代码与模拟器验证的项**：自动换线路、8 秒断流恢复、耳机拔出/来电中断、
AV 路径拖动预览、VLC 路径睡眠定时、高清海报开关。它们必须真机逐项确认；
尤其自动换线路要准备“第一条线路坏、第二条可用”的源，断流要能在播放中切飞行模式复现。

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
| `scripts/series-probe/run.sh` | 季号归一（中文数字 / 第N部·辑 / S02 / 括号季）/ 基名剥离 / 保守闸门 / 同源去重 / 代表条优先当前源 | 改 `TitleKey.swift` / `SeriesMerge.swift` 后 |
| `scripts/classtree-probe/run.sh` | 扁平 class 表恢复两级（无限源形态 / 不误伤真平铺 / 尊重已有 pid / 部分缺 pid）/ 推荐别名剔除 / 筛选器装配（类型→排序→源维度→兜底年份地区，Emby 不给年份）/ 键名归一 | 改 `ClassTree.swift` / `CategoryFilters.swift` / `MediaTypeCatalog.swift` 后 |
| `scripts/playback-recovery-probe/run.sh` | 播放恢复策略：原地重试上限 / 换线路上限 / 无线路可换 / 0 与负数配置 | 改 `PlaybackRecoveryPolicy.swift` 或恢复流程后 |

八个都是 **macOS 本地编译源码直跑**，不需要模拟器。加断言比加 UI 测试划算得多。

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
- **首页**：Hero 轮播（5s 自动 + 手动 + 指示器跟手）、分类切换、筛选、下拉刷新、无限加载、聚合模式、片源切换。
- **搜索**：并发结果逐条冒泡、按片聚合、按源视图、三种排序、分页、无结果空态；
  键盘只在聚焦搜索框时出现（滚动 / 切胶囊 / 进详情 / 回车 / 切 Tab 都收）。
- **详情**：多线路、选集（带续播时间）、简介展开、收藏动效、跨源换源、相似推荐、豆瓣评分。
- **播放**：起播速度、暂停/续播、±10s、进度条拖动、倍速、画幅、选集切换、上下集、自动连播、
  睡眠定时、锁屏播控、迷你条、断点续播、AVPlayer→VLC 回退、VLC 音轨/字幕。
- **播放器方向 / 画中画（2026-11-26 新增，模拟器已验前三项）**：点播放默认横屏；横竖屏切换按钮；
  竖屏显示状态栏、横屏隐藏；左上返回只回 App（不进小窗）；右上画中画图标。
  ★真机必验：PiP 悬浮窗在 App 退后台后继续播、按「返回 App」能拉回全屏、VLC 下 PiP 按钮给 toast。
- **广告**：片头 / 中插 / 片尾三种位置；跳过胶囊与撤销；代理失败的自动回退。
- **设置**：统一夜间模式（无日间/跟随系统）、四项播放设置、数据清理、备份导出/导入、诊断页各项读数。
- **异常**：无网、源失效、URL 404、播放中途断流、权限拒绝。

### 8.3 截图基线（已建）

`docs/screenshots/ios/`，**2026-11-26 第二次刷新**（iPhone 18 Pro Max / iOS 27.2 模拟器，`scripts/rrmock` 假源），
现为 **8 张**：

| 文件 | 内容 | 状态 |
|---|---|---|
| `01-home.jpg` | 沉浸 Hero（1.22×/530）+ 媒体类型圆钮 + 最新影视 | 2026-11-25 旧构图（真实源），**构图已变，待重刷** |
| `02-category.jpg` | **分类二级页**：常驻内联筛选器（类型/排序/年代/地区）+ 海报墙 | 2026-11-26 新（假源） |
| `03-category-filtered.jpg` | 同上，选中「动作片」后的筛选结果 | 2026-11-26 新（假源） |
| `04-detail.jpg` | 详情页（**豆瓣 8.6 + IMDb 8.4 + 烂番茄 94%/96% 四个 chip 同排**） | 2026-11-25，评分链路视觉验收基准 |
| `05-player.jpg` | **横屏播放器**（返回 / 标题 / PiP / 转屏 / AirPlay + 中央三键 + 进度条 + 右下设置） | 2026-11-26 新（假源，1300×555 横条） |
| `05b-player-panel.jpg` | **播放设置面板**：选集 / 倍速 / 画幅 / 定时关闭 / 播放开关 | 2026-11-26 新，「杂项全进设置」的视觉基准 |
| `06-mine.jpg` | 我的 | 2026-11-25，仍有效 |
| `07-search.jpg` | 搜索 | 2026-11-25，仍有效 |

`04-detail` 这张是评分链路的**视觉验收基准**：四个渠道必须同时出现。
只剩「百科 已匹配」说明该片确实匹配不上（先看 §8.1.1 的日志），不是布局问题。

⚠️ **2026-11-26 分类改版后两张旧基线已失效并已替换**：媒体类型改为源一级分类、点进去是带筛选器的二级页，
旧的 `02-media-kind-picker`（弹出式选择面板）/ `03-kind-action` 对应的界面**已不存在**，
现改名为 `02-category` / `03-category-filtered`。重刷一律用 `scripts/rrmock`（本地假 CMS 源：
扁平 class 表 + 自定 filters）跑，**别用真实源** —— 公开物不能带上第三方源的内容。

★**`scripts/rrmock` 现在也能喂出播放流**（2026-11-26 加）：`server.py` 的 `/media/*.m3u8`
一律回 `scripts/rrmock/media/index.m3u8`（24 秒彩条 HLS，`ffmpeg` 生成）。
这样播放器截图可以在假源上跑，不依赖真实源。产物目录（`posters/`、`media/`）已 gitignore。

注意 `05-player` 的黑屏是**模拟器渲染限制**（见 §7.6），不是缺陷，别照着重构播放器。

★**`01-home` 仍是过期构图**：Hero 已压到 1.22×/530、过渡带 56pt（§5.13 v5），旧图看着像「一张大图占首屏」。
没重拍是因为当时活动源返回成人内容，不能进 `docs/`；现在 `scripts/rrmock` 已经能喂首页数据了，
**下次重刷用假源**（假源海报是纯色占位图，观感不如真实源，但合规、可公开）。

---

## 9. 决策记录（已定，别推翻）

| 决策 | 原因 | 推翻的代价 |
|---|---|---|
| AVPlayer + MobileVLCKit 双内核 | AVPlayer 不解 MKV/HEVC/DTS，Emby 库里有大量这类文件 | 换单内核 = 丢掉一批源的可播性 |
| 不做 DLNA，改 AirPlay | iOS 没有系统级 DLNA；自研要重写整套投屏协议 | 高（且收益低） |
| **播放器默认横屏 + 系统画中画**（2026-11-26 改） | 用户要求「点播放默认横屏」「小窗独立图标，调用 iOS 悬浮窗能力」。原「保持前台不做后台播放」已被推翻 | 中；PiP 只支持 AVPlayer（VLC 置灰），后台续播依赖 `UIBackgroundModes=audio` |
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

---

## 11. 交接确认清单

接手后请逐项打勾，全部打勾说明你已经能独立改这个工程：

- [ ] `ios/` 已提交进 git，`git status` 干净
- [x] `scripts/fetch-vlckit.sh` 跑过，`Vendor/MobileVLCKit-binary/` 存在
- [x] `xcodegen generate` + `xcodebuild` 得到 `** BUILD SUCCEEDED **`
- [x] `nm -u .../RRVideo.debug.dylib | grep -c VLC` 结果 > 0（确认 VLC 没被静默降级）
- [x] 八个回归脚本全绿（2026-11-26 含 playback-recovery）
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

# 跑 UI 回归（模拟器，5 条用例约 4 分钟）
xcodebuild test -project RRVideo.xcodeproj -scheme RRVideo \
  -destination 'id=<SIM-UDID>' -derivedDataPath build/sim \
  -resultBundlePath /tmp/rr.xcresult -only-testing:RRVideoUITests/HomeFlowUITests
xcrun xcresulttool export attachments --path /tmp/rr.xcresult --output-path /tmp/shots

# 八个离线回归脚本（无需模拟器/真机）
for p in adfilter jse spider-config jsspider series classtree ratings playback-recovery; do
  bash scripts/$p-probe/run.sh || echo "FAILED: $p"
done
```
