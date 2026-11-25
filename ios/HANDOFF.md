# RR影视 · iOS 工程交接文档

> **本文是 iOS 侧唯一交接入口。** 读完这一篇就能接手，不需要先读别的。
>
> - 功能清单与「已知边界」→ `README.md`
> - 逐项功能盘点、平台取舍、142 条验收点、分阶段门禁 → `../docs/IOS_PORT_PLAN.md`
> - 鸿蒙原工程的权威文档 → `../HANDOFF.md`（**仅作行为基线参考**，不要照它的 ArkUI 结论改 iOS 代码）
>
> 最后更新：2026-11-25。当前验证到「iPhoneOS 目标编译通过 + 四个 macOS 侧回归脚本通过 +
> iPhone 15 Pro Max 已签名安装并启动」。首页 CMS 列表、详情页、内置源导入已过真机目验；
> 播放内核、广告代理、AirPlay、后台/长时性能仍待真机。

---

## 0. 三分钟现状

| 项 | 值 |
|---|---|
| 工程位置 | `ios/`（与原鸿蒙工程 `entry/` 同级，**互不影响**，iOS 改动不碰 `entry/`） |
| Bundle ID | `com.rodger.rrvideo`（与鸿蒙版相同字符串，但两者是不同平台的独立应用） |
| 目标设备 | iPhone 15 Pro Max（430 × 932 pt），iPhone-only（`TARGETED_DEVICE_FAMILY=1`） |
| 最低系统 | iOS 17.0 |
| 技术栈 | SwiftUI + UIKit 混合；无第三方 UI 库 |
| 代码规模 | 40 个 App `.swift` / 约 12.1k 行；另有 QuickJS C 桥 445 行、`host.js` 428 行、1 个 UI 测试 |
| 工程生成 | XcodeGen（`project.yml`）→ `RRVideo.xcodeproj`（**`.xcodeproj` 可随时重新生成，不要手改**） |
| 构建状态 | 设备版与模拟器版均 `** BUILD SUCCEEDED **`（`CODE_SIGNING_ALLOWED=NO`） |
| 产物 | `RRVideo.app` ≈ 109MB（含 MobileVLCKit 动态框架 1GB 源中的 arm64 切片），`RRVideo.debug.dylib` ≈ 11.7MB |
| 功能完成度 | CMS / Emby / type3（JS 源）/ 搜索 / 详情 / 播放双内核 / 广告过滤 / 设置 / 备份 / 扫码 **已做**；XBPQ **不做** |
| 模拟器状态 | iPhone 15 Pro Max / iOS 27.2 跑通：首页 → 类型 → 分类 → 详情 → 起播 → 三个 Tab 全链路（§8.1.1） |
| 真机状态 | 已装机启动。首页/内置源/详情已目验；VLC 真机解码、广告代理、AirPlay、长时性能仍待验 |

### 一句话说清「还差什么」

> 代码侧主链路已齐且有基础真机证据，当前主要差**真实 type3 源验收 + 播放/投屏深水区验收**（§7.1、§7.4）。

---

## 1. 接手第一步（按顺序做，别跳）

### 1.1 ★ 先把工程提交进 git

**当前 `ios/` 整个目录是未跟踪状态**（`git status` 显示 `?? ios/`），仓库里一个 iOS 文件都没有。
上手第一件事就是提交，否则一次误删就全没了。

```bash
cd /Users/Rodger/Desktop/Project/RRVideo
git add -A
git restore --staged build-profile.json5   # 鸿蒙签名凭据，永不入库（既有约定）
git commit -m "iOS: 移植工程首次入库"
```

`.gitignore` 已排除：`ios/build/`、`ios/Vendor/`（VLCKit 二进制 1GB）、`xcuserdata`、`*.ipa`。
`ios/ThirdParty/quickjs/` 是 **有意入库** 的（MIT，源码才 1.2MB，不入库则构建不可复现）。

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

### 1.4 跑四个回归脚本（不需要模拟器、不需要真机）

```bash
cd ios
bash scripts/adfilter-probe/run.sh    # 广告规则：8 组断言
bash scripts/jse-probe/run.sh         # QuickJS：异步结果 / 动态模块 / 超时
bash scripts/spider-config-probe/run.sh       # type3 配置解析与向后兼容
bash scripts/jsspider-probe/run.sh            # type3 全入口 + HTTP 驱动与相对模块
```

四个都必须全绿再动代码。它们直接在 macOS 上编译同一份源码运行，
**是这套工程唯一能自动化验证的部分** —— 改动广告、配置解析、`JSSpider.swift` 或 `rr_qjs.c` 后务必重跑。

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
| `EmbyService` | Core/EmbyService.swift | 登录、分类、列表、详情、搜索；稳定 DeviceId、400ms 串行闸门 | —— |
| `PlaybackResolver` | Core/SourceService.swift | 把「播放串里的一段 URL」变成真正可播的 `PlaybackSource`（直链判定 / 落地页抽链） | 不选内核 |
| `PlaybackHost` | Playback/PlaybackHost.swift | 全局唯一播放会话：选内核、加载、进度、续播、连播、播控中心 | 不做 UI |
| `PlayerScreen` | Playback/PlayerScreen.swift | 全屏播放器 UI + 手势 | 不直接操作 AVPlayer |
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
| `UI/HomeView.swift` | 640 | 沉浸 Hero（信息层居中）+ 继续观看 + 媒体类型圆钮 + 海报网格；片源胶囊在 Hero 左上角 | 中（Hero 定时器、滚动锚点与类型切换耦合） |
| `Playback/PlayerScreen.swift` | 746 | 全屏播放器 UI、手势、选集/倍速/音轨/字幕面板、迷你条 | **高**（手势与控件显隐互相干扰） |
| `UI/DetailView.swift` | 709 | 详情页、线路/选集、续播标记、换源、相似推荐 | 中 |
| `Playback/PlaybackHost.swift` | 646 | 播放会话总控 + type3 `play` 接入 | **最高**（全局唯一，改错全站不能播） |
| `UI/Theme.swift` | 572 | 日夜色板、字号、通用组件（PosterCard/SettingRow/ChipView/玻璃层） | 中（改色板影响全站） |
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
- `OrientationManager` + `RRVideoAppDelegate` 把浏览页锁竖屏，仅全屏播放器开放横屏。
  删除 delegate hook 会让详情/首页在横屏进入未适配布局。
- 媒体类型圆钮的类型色渐变固定写在 `UI/MediaTypeCatalog.swift`；封面会叠加当前 Feed 里该类型的
  第一张海报，所以**换源后封面会变**，这是设计如此，不要改成写死图片。
- 详情页与搜索页隐藏了系统导航栏，必须保留 `.edgeSwipeBack { dismiss() }`；
  删除后系统左缘返回手势不会生效。
- `TARGETED_DEVICE_FAMILY=1`，不要再让 Xcode 自动改回 `1,2`（iPad 会触发方向与比例告警）。
- `PosterImage` 必须用 `GeometryReader` 把图片锁定到调用方 frame 后再 `clipped()`；
  第三方源经常把横图/方图塞进海报位，缺这一层会越出卡片边界（实测《当家爸爸的聚会2》）。

### 5.10 JSON 清洗必须按 Unicode 标量遍历

`JSONCleaner.clean` 要先剥注释、再去尾逗号，全靠「当前在不在字符串里」这一个状态。
❌ 不要用 `for char in text`（`Character` 是扩展字形簇）：`"` 后面紧跟变体选择符（U+FE0F）时
两者会合并成一个 `Character`，`char == "\""` 判不出来，引号状态一翻，URL 里的 `//` 就被当行注释整段吃掉。
实测某个源叫 `️天堂┃采集`（key 以一个 U+FE0F 开头），整份配置直接解析失败，**内置源一个都导不进来**，
界面表现是「还没有片源」——看着像没打包资源，其实是解析器在吃自己。
✅ 一律 `Array(text.unicodeScalars)` + `Unicode.Scalar` 比较；空白判断用 `scalar.properties.isWhitespace`。

### 5.11 媒体类型归并的关键词

`MediaKind.kind(for:)` 按 priority 从小到大认领源分类，**谁先匹配到归谁**，所以关键词的顺序是语义。
- 「电影」必须带 **`片`**：CMS 源把电影拆成「动作片 / 喜剧片 / 科幻片 / 悬疑片 / 伦理片……十几类」，
  只写「电影」会全部漏掉（实测无尽源 41 个分类里 12 个属于电影，改前只认领到 3 个）。
- 「动漫(priority 3)」抢在「电影(6)」前面，所以 `动画片` 不会被「片」吸走。
- 「预告 / 花絮 / 资讯 / 公告 / 头条」在 `kind(for:)` 里**直接返回 nil**，否则「预告片」会被「片」吸进电影。
- 同名大类（例如 `电影` / `连续剧` / `动漫`）在很多源里是**空壳父分类**（实测 total=0），
  内容都在子分类。点进去为空是源的问题，不是 App 的；空态文案已写明「该分类暂无内容，换一个分类试试」。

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
| 拼音搜索 | 未做 | `SearchView` 的匹配函数（原工程在 `common/` 有拼音表） |
| 多季合并 | 部分（按片名归一去重，但同剧不同季未合并展示） | `HomeFeedModel.dedupeByTitle` + `TitleMeta` |
| IMDb / 烂番茄 / Trakt 多评分 | 未做（只有豆瓣 + 百科） | `MetaService`，注意各自限流 |
| 无障碍走查 | 未做 | 全站 `accessibilityLabel`；重点 Hero、播放器控件、海报网格 |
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

四个都是 **macOS 本地编译源码直跑**，不需要模拟器。加断言比加 UI 测试划算得多。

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
所以「搜索」必须放最后。

三个实测结论：

- **Tab 点不动，先怀疑键盘**。不是 TabView 的问题。
- **只有 Tab 栏和滚到位的元素会进 AX 树**。刚切完 Tab 就查元素会拿到空树，`waitForExistence` 要给 6–8s。
- **`app.debugDescription` 在 SwiftUI 下常返回空**，要自己遍历 `app.buttons.allElementsBoundByIndex` 打 identifier/label。

### 8.2 手工清单（真机，按域）

- **配置**：明文 / Base64 / AES 三种 TVBox 订阅；多仓选择；CMS 直连；Emby 登录；扫码（相机 + 相册）；删除与切换。
- **首页**：Hero 轮播（5s 自动 + 手动 + 指示器跟手）、分类切换、筛选、下拉刷新、无限加载、聚合模式、片源切换。
- **搜索**：并发结果逐条冒泡、按片聚合、按源视图、三种排序、分页、无结果空态。
- **详情**：多线路、选集（带续播时间）、简介展开、收藏动效、跨源换源、相似推荐、豆瓣评分。
- **播放**：起播速度、暂停/续播、±10s、进度条拖动、倍速、画幅、选集切换、上下集、自动连播、
  睡眠定时、锁屏播控、迷你条、断点续播、AVPlayer→VLC 回退、VLC 音轨/字幕。
- **广告**：片头 / 中插 / 片尾三种位置；跳过胶囊与撤销；代理失败的自动回退。
- **设置**：主题三态、四项播放设置、数据清理、备份导出/导入、诊断页各项读数。
- **异常**：无网、源失效、URL 404、播放中途断流、权限拒绝。

### 8.3 截图基线（已建）

`docs/screenshots/ios/`，2026-11-25 在 iPhone 15 Pro Max / iOS 27.2 模拟器上跑 XCUITest 时截的，
七张：`01-home` / `02-media-kind-picker` / `03-kind-action` / `04-detail` / `05-player` / `06-mine` / `07-search`。
改首页或列表布局后重跑 §8.1.1，把新图覆盖进去即可对比。

注意 `05-player` 的黑屏是**模拟器渲染限制**（见 §7.6），不是缺陷，别照着重构播放器。

---

## 9. 决策记录（已定，别推翻）

| 决策 | 原因 | 推翻的代价 |
|---|---|---|
| AVPlayer + MobileVLCKit 双内核 | AVPlayer 不解 MKV/HEVC/DTS，Emby 库里有大量这类文件 | 换单内核 = 丢掉一批源的可播性 |
| 不做 DLNA，改 AirPlay | iOS 没有系统级 DLNA；自研要重写整套投屏协议 | 高（且收益低） |
| 播放器保持前台，不做后台播放 | 与原工程一致（HarmonyOS 版也没做） | 中；加后台要处理音频会话与画中画 |
| ATS 全放开（`NSAllowsArbitraryLoads`） | 源站大量是 HTTP | 上架时必改，但本项目不上架 |
| 广告过滤走本机 127.0.0.1 代理 | 清单级剔除最彻底，播放器完全看不到广告分片 | 中；改回纯运行时 seek 会漏掉片头 |
| QuickJS 用 C 源码直接编入，不用 WKWebView | 需要同步阻塞语义 + 精确超时中断；WKWebView 做不到（且跨进程通信成本高） | 高 |
| 单栈 `NavigationStack` + `[Route]` | 原工程也是单栈，返回行为可预测 | 中 |
| 不引入第三方 UI 库 | 视觉要 1:1 复刻，第三方库反而要对抗 | 低 |
| `SWIFT_STRICT_CONCURRENCY: minimal` | 播放器大量跨线程回调，严格模式改动量巨大 | 中（可以作独立重构） |

---

## 10. 已知风险

1. **工程未入库**（§1.1）—— 最高优先级，一次误操作就没了。
2. **真机只做了基础验证** —— 已装机并确认首页 CMS 列表、详情与内置源导入；VLC、代理、AirPlay 仍不确定。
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
- [x] 四个回归脚本全绿
- [x] Xcode 里配好 Team，真机能 Run
- [ ] 真机允许「本地网络」权限，能添加一个 CMS 源并播出画面
- [x] 读过 §5 的 9 条不变量
- [x] 读过 type3 已完接线的局部与本地夹具证据（§7.1）
- [x] 知道 `host.js` 不能改（§5.7）

---

## 附：常用命令速查

```bash
# 生成工程（改了 project.yml 或增删文件后必须跑）
cd ios && xcodegen generate

# 编译（最常用）
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build CODE_SIGNING_ALLOWED=NO build

# 只看错误
xcodebuild ... build 2>&1 | grep -E "error:|BUILD"

# 装到真机（设备已连接）
xcrun devicectl device install app --device <UDID> \
  build/Build/Products/Debug-iphoneos/RRVideo.app

# 看日志（真机）
xcrun devicectl device process launch --console --device <UDID> com.rodger.rrvideo

# 回归
bash scripts/adfilter-probe/run.sh
bash scripts/jse-probe/run.sh
```
