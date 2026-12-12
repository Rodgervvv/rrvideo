# RR 影视 · macOS 原生端移植方案

- 日期：2026-12-12
- 状态：**规划阶段，不改任何代码**（本文只是方案；文中所有“现状”数字均基于当日代码实测）
- 目标：在**不 fork、不拆仓**的前提下，把 iOS 版（2.1.0）的 Core 与 UI 代码复用为
  macOS 原生 SwiftUI App（Mac App Store 之外的自签名分发）
- 配套可视化：[macOS_PORT_PLAN.html](macOS_PORT_PLAN.html)

---

## 0. 一页结论

| 结论 | 依据（实测） |
| --- | --- |
| **可行性高，改动集中在“壳层”** | 把 `Core/`、`App/AppStore`、`Router`、`DialogCenter` 与 `Playback/` 共 64 个 Swift 文件直接按 macOS 编译，**唯一报错是 `PiPPresenter.swift: no such module 'UIKit'`**；Core 自身全部可在 macOS 编译 |
| **工程量集中在播放器与投屏** | 三条 iOS-only 依赖贯穿播放与壳层：`AVAudioSession`（22 处）、`UIApplication`（14 处）、`UIDevice`（8 处，含 `UIDevice.BatteryState`），分布在 18 个文件里，其中播放层独占 37 处 |
| **原生 SwiftUI 可以承载浏览/搜索/详情** | 所有导航/交互 API 在 macOS 的可用性已逐项核对：`fullScreenCover`、`navigationBarTitleDisplayMode`、`topBarLeading/topBarTrailing`、`toolbarBackground(..., for: .navigationBar)` 在 macOS **不可用**；`presentationDetents`、`presentationBackground`、`presentationCompactAdaptation`、`tabItem`、`searchable`、`refreshable`、`glassEffect` 在 macOS 26+ **可用** |
| **双内核必须换货** | iOS 包里的 `MobileVLCKit` 不能跑在 macOS；macOS 走 VideoLAN 的 `VLCKit`（同源、API 基本一致），需要 `fetch-vlckit.sh` 增加 Mac 分支 |
| **投屏与广告过滤不是“送分题”** | 判断局域网 IP 的两处代码都**写死了 `en0`**；Mac 上主网口多为 `en0`，但**部分机型（如 MacBook Air 在部分兼容性模式下）会是 `en1`/`en10`**，需要从 `/System/Library/…` 之外的 ifaddrs 枚举改为“任何 up + 非 loopback 的 IPv4”；DLNA 的 SSDP 单播扫段在 macOS 下大概率可用（macOS 对 App 的组播权限比 iOS 宽松，但沙盒 App 需要 `com.apple.security.network.client/server`） |
| **PiP 可行，按新形态重写** | `AVPictureInPictureController(playerLayer:)` 与 `AVPictureInPictureControllerContentSource` 在 macOS 12+ 可用；但 iOS 版依赖 `AVAudioSession(.playback)` 做后台持续播放，macOS 没有 `AVAudioSession`，需要改用 `NSApplication` 的 `beginActivity` 机制 |

**一句话**：这不是一次“重写”，更像一次“换壳 + 三处硬替换（VLCKit 变体、AVAudioSession、UIKit 取景/系统能力）+ 一套 Mac 形态的 UI 骨架”。粗估 **总投入 25–35 人日**，分五个可独立验收的阶段（阶段 0 是工程骨架，阶段 1–4 是功能），任一阶段结束时 App 都可以单独跑起来。

---

## 1. 现状盘点

### 1.1 规模

| 层 | Swift 行数 | 说明 |
| --- | ---: | --- |
| App（入口/状态/路由/弹层） | 1,554 | `AppStore` 1043 行为全站状态与快照 |
| Core（协议/数据/缓存/目录） | 11,745 | 含 Discovery 与 JSEngine；**与 UI 无关，可整层复用** |
| Playback（播放/投屏/PiP） | 4,280 | `PlaybackHost` 1795 行是全部平台耦合的核心 |
| UI | 10,350 | 视图均为 SwiftUI；UIKit 只在 8 个 UI 文件中出现（另 1 个在 Core/PosterStore） |
| **合计** | **27,929** | 99 个 `.swift` + 1 个 C 桥 `rr_qjs.c` |

### 1.2 平台依赖清单（按可移植难度排序）

| 依赖 | 位置 | 数量 | mac 可移植性 | 处置 |
| --- | --- | ---: | --- | --- |
| `MobileVLCKit.xcframework` | `project.yml` 依赖 | 1 包 | ❌ iOS-slice 物理不可用 | 换 `VLCKit`（macOS） |
| `AVAudioSession` | PlaybackHost / PiPPresenter / DLNACaster | 22 处 | ❌ macOS 明确 unavailable | 抽 `AudioSessionCapability` 协议：iOS 用真会话，macOS 退化为“无会话 + NSApp 保活” |
| `UIApplication`（`isIdleTimerDisabled`、生命周期通知、`open`） | PlaybackHost / MineView / AppOrientation | 14 处 | ❌ 无同义 API | 抽 `AppRuntime`：macOS 用 `NSApplication`/`IOPMAssertion`/`NotificationCenter` |
| `UIDevice`（电量、系统版本） | PlayerScreen / MineView | 8 处 | ⚠️ 部分可用 | macOS 用 `IOPSGetPercentRemaining`/`ProcessInfo` |
| `UINavigationBarAppearance` / `UIUserInterfaceStyle` | RRVideoApp / Info.plist | 1 | ❌ | macOS 走 `NSApp` 外观，删掉这段 |
| `UIView` / `UIImage` / `UIScreen` / `UIColor` | PosterStore / PosterImage / Theme / DetailView | 31+ | ⚠️ 可替换 | `NSImage`/`NSScreen`/`Color(.labelColor)`；ImageIO 路径相同 |
| `UIViewControllerRepresentable` / `UIViewRepresentable` | TabBarAnimator / ShareSheet / QRScannerView / ScrollEdgeBlur / VideoSurface / AirPlayButton / VLCVideoSurface | 7 个 | ❌ | 分别改为：删除 / `ShareLink`+`fileExporter` / 新 Mac 取景 / SwiftUI `Material` / `NSViewRepresentable` |
| `UIPasteboard` | MineView 诊断页 | 1 | ✅ | `NSPasteboard.general` |
| `UIActivityViewController` | MineView 备份导出 | 1 | ✅ | `fileExporter` 或 `ShareLink(item:)` |
| `AVRoutePickerView` | CastSheet | 1 | ✅（macOS 10.15+） | 平台条件编译后直接可用，`AVKitPlatformViewClass` 在 Mac 上就是 `NSView` |
| `AVPictureInPictureController(playerLayer:)` | PiPPresenter | 1 | ✅（macOS 12+） | 换宿主视图 `NSView` + 常驻 `AVPlayerLayer` |

> 全量卸载方式：`grep -rln 'import UIKit\|UIApplication\|UIDevice\|AVAudioSession\|UIImage' RRVideo` —— 18 个文件命中：
> `Playback/` 7 个（PlaybackHost、PlayerScreen、VLCBridge、PiPPresenter、CastSheet 等）、`Core/PosterStore` 1 个、
> 其余 10 个都在 UI/App 壳层（QRScannerView、ScrollEdgeBlur、TabBarAnimator、MineView、PosterImage、Theme 等）。

### 1.3 已经“预演”过的部分（好消息）

- **Core 在 macOS 上可以完整编译**：把 `Core/*.swift`、`Core/Discovery/*.swift`、`Core/JSEngine/*.swift`、`Playback/*.swift` 与 3 个 App 文件以 `-target arm64-apple-macos14.0` 直接 typecheck，**唯一报错是 `PiPPresenter.swift` 的 `no such module 'UIKit'`**；单独编 Core 时只剩 `PosterStore` 的 `UIImage`（换成 `NSImage` 即可）。
- **9 个离线回归脚本本身就是 macOS 可执行**：`scripts/*-probe/run.sh` 用 `xcrun -sdk macosx swiftc` 编译同一份源码跑断言 —— 这套回归可以**原样迁移**，也是移植过程最早的安全网。
- **QuickJS 与 `host.js` 与平台无关**：`rr_qjs.c` 是纯 C，`JSHostHTTP` 是 `URLSession`；type3 源在 Mac 上行为不变。
- **数据层只依赖 `Foundation`**：快照、缓存、目录、源健康全部走 `FileManager` + JSON，**无需换格式**（Mac 用户可以导入 iPhone 的备份）。

---

## 2. 设计目标与约束

### 2.1 目标（按优先级）

1. **功能对齐 iOS 2.1.0 全部浏览/搜索/详情/收藏/历史/设置**
2. **播放双内核**：AVPlayer 为主，VLCKit（macOS）补 MKV/HEVC/DTS
3. **桌面化体验**：多窗口（主窗口 + 播放器分窗/全屏）、菜单栏快捷键、鼠标悬停、键盘支持
4. **数据互通**：iPhone 备份可在 Mac 导入；Mac 备份可回 iPhone
5. **回归不改**：9 个离线脚本继续跑；UI 回归改为 XCTest 或可脚本化的 launch 参数

### 2.2 非目标（本期）

- ❌ 不做 iPadOS / Mac Catalyst（iPhone-on-Mac 只是“能不能点开”，不是交付形态）
- ❌ 不替换 `PlaybackHost` 的双内核设计（VLC 换 VLCKit 但语义不变）
- ❌ 不做全新设计语言（沿用 `AppTheme` 夜间色板，Mac 上做“窗口化”适配，不做另一套皮肤）
- ❌ 不做 Mac App Store 上架（沙盒若要做，另行评估 entitlement 清单）
- ❌ 不翻新已归档的鸿蒙分支

### 2.3 文件/构建约束（沿用仓库惯例）

- 不 fork：**同一套源码**，所有平台差异走 `#if os(macOS)` 或独立 target 的少量专属文件
- 不改 `host.js`、不改 `Resources/js` 的 folder 引用方式
- `xcodegen generate` 双重 target（iOS / macOS），从 `project.yml` 一套源头生成
- 版本号规则：移植进程作为**正式迭代**记录，建议 macOS 首版与 iOS 同步到 **3.0.0**（major 级平台扩展）；进程期间每个阶段落地时只递增 build 号，阶段完成后再统一升 `CFBundleShortVersionString`

---

## 3. 目标架构

### 3.1 复用分层

```
┌─────────────────────────────────────────────────────────────────┐
│ UI-Shell (macOS)      ← 全新：Sidebar/Inspector/播放器窗口/菜单   │
│  └─ 复用 UI 视图：Home/Detail/Search/Mine/Settings/PosterWall    │
├─────────────────────────────────────────────────────────────────┤
│ Platform Kit (新)     ← 本文重点：薄抽象层，替换 UIKit-only 能力  │
│  ├─ AudioSession      (iOS: AVAudioSession / macOS: 空实现+Activity)
│  ├─ AppRuntime        (isIdleTimerDisabled, 生命周期, 打开 URL)
│  ├─ Haptics           (iOS: UIImpact / macOS: 无/音效)
│  ├─ Pasteboard        (UIPasteboard / NSPasteboard)
│  ├─ ImageBridge       (UIImage / NSImage + ImageIO 共用)
│  └─ WindowAccess     (keyWindow → NSWindow, 屏幕缩放)
├─────────────────────────────────────────────────────────────────┤
│ Playback               ← 复用，替换内核适配器                    │
│  ├─ PlaybackHost      (1795 行；去掉 UIApplication/AVAudioSession 直呼)
│  ├─ PlayerScreen      (SwiftUI 自绘；macOS 分支：控制条 + 鼠标悬停)
│  ├─ VLCBridge         (MobileVLCKit → VLCKit；UIView → NSView)
│  ├─ PiPPresenter      (AVPlayerLayer + NSView 宿主)
│  └─ DLNACaster        (SSDP 扫描；LAN IP 检测平台化)
├─────────────────────────────────────────────────────────────────┤
│ Core + AppStore        ← 100% 复用（仅 PosterStore 换 NSImage）   │
│ JSEngine / QuickJS     ← 100% 复用                              │
└─────────────────────────────────────────────────────────────────┘
```

### 3.2 新增 `Platform/` 目录（建议）

```
ios/ (继续作为唯一工程目录)
  RRVideo/
    Platform/
      AudioSessionCapability.swift   // 协议 + iOS 实现
      MacAudio.swift                 // macOS 实现（无会话，用 NSApp activity 保活）
      AppRuntime.swift               // 协议：idle 禁用、生命周期、打开外部
      AppRuntime-iOS.swift / -Mac.swift
      PlatformImage.swift            // UIImage/NSImage 双态 + 统一缩放
      Haptics.swift                  // 触觉反馈封装（Mac 为空）
      WindowContext.swift            // keyWindow, 屏幕 backingScale
      HTTPInspection?                 // 无，保持 NetworkClient 原样
    UI/
      MacShell/                      // 新增 Mac 专属壳层（见 §5）
```

> 落地建议：先在 iOS target 内把上述协议与 iOS 实现接上（行为零变化），
> 再新增 macOS target 引用同一批源文件 + Mac 实现。这样 iOS 端每个提交都能跑回归。

### 3.3 工程结构（`project.yml`）

```yaml
targets:
  RRVideo:               # iOS（现状）
    platform: iOS
    sources: [RRVideo, ...]
    dependencies: [MobileVLCKit]
  RRVideoMac:
    type: application
    platform: macOS
    deploymentTarget: "14.0"     # 建议底线
    sources:
      - path: RRVideo
        excludes: ["Resources/Info.plist", "Resources/js"]
      - path: RRVideo/Resources/js
        type: folder
      - path: ThirdParty/quickjs
      - path: RRVideo/Platform/MacOnly       # Mac 专属文件
    dependencies:
      - framework: Vendor/VLCKit-macos/VLCKit.xcframework
    settings: { … }                            # 独立 Info.plist（见 §6）
```

要点：
- macOS target **不含** `Assets.xcassets` 中的 iPhone 图标，需新 AppIcon（1024 平铺）
- `Info.plist` 必须拆两份：iOS 的 `UIUserInterfaceStyle`/方向/`UIRequiresFullScreen` 在 Mac meaningless
- 共用源里的 `Resources/js` 必须继续 `type: folder`（`host.js` 的 `assets://js/lib/cat.js` 路径依赖）

---

## 4. macOS 界面与交互设计（完整示意见配套页 §04）

> 配套页有 11 张按真实尺寸绘制的示意稿：宽度断点、发现页三栏、详情、找片源、
> 搜索双栏、播放器三态、设置窗口、片源与配置、历史、菜单栏、主流程。本节是文字结论。

### 4.0 三条设计原则

1. **信息密度靠宽度换** —— 窗口越宽，详情/来源/评分越多地并排，而不是把 iPhone 拉宽。
2. **指针先于触摸** —— 悬停预览、右键菜单、焦点环、快捷键；每个高频动作都有键盘等价。
3. **播放器不抢窗口** —— 浏览与播放可以同时存在（独立播放器窗口、PiP、投屏）。

### 4.1 主窗口断点：三栏 / 两栏 / 单栏

| 窗口宽度 | 形态 | 详情呈现 |
| --- | --- | --- |
| ≥ 1280pt | 侧栏 + 内容 + 检查器（三栏） | 检查器常驻右侧，点海报即回填，不跳页 |
| 960–1279pt | 侧栏 + 内容（两栏） | 右侧半屏面板（`presentationDetents` 在 macOS 可用） |
| 860–959pt | 单栏（侧栏收成窄条） | 推送式详情页，行为等同 iPhone |

**最小窗口 860 × 560**。断点只决定检查器是否并排，**不改变任何功能**。
宽度判断用窗口绑定（`GeometryReader` / `.onGeometryChange`），不要用 `horizontalSizeClass`（macOS 上恒为 `.regular`）。

### 4.2 侧栏：只放媒体库（重要）

**用户定稿：左侧边栏只保留媒体库内容；片源与应用两类全部收进设置。**

| 侧栏 | 条目 | 说明 |
| --- | --- | --- |
| **媒体库** | 发现、搜索（⌘F）、想看、收藏、历史 | ⌘1–⌘5 直达 |
| **底部工具** | 设置…（⌘,） | 不是分区，是应用级入口，单独一条 |

- 侧栏底部常驻“当前配置 · N 个源 · 可用数”，对应 iOS 首页左上角的片源胶囊。
- 片源与配置、体检与诊断、播放偏好、数据管理、关于 **全部移入设置窗口**（见 §4.6）。
- `AppRouter` 的 `Tab` 不再映射为三个侧栏分区，而是“媒体库项 + 设置窗口”两类目的地。

### 4.3 发现页（海报墙）

- 工具栏：海报墙/经典分段切换、搜索框（⌘F）、刷新、口味（✦）。
- 编辑精选大图（Hero）+ 为你推荐 + 20 栏长页；**列数按宽度自适应 4–6 列**（iOS 固定 2–3 列）。
- 海报悬停：抬升 2px、橙色描边、中央播放角标、底部提示（`onHover`）；**不改变选中状态**。
- 右侧检查器：海报 + 评分 + 「播放」+ 已找到来源列表（每行可单独播放）+ 简介三行。
- 单击 = 回填检查器；双击 = 直接起播；右键 = 想看/收藏/换源/复制标题。

### 4.4 详情页与「找片源」

- 保留 iOS 的海报头 + 标题块 + 主播放按钮 + 线路 Tab + 选集网格（10 列）+ 相似推荐。
- 续播点直接写进主按钮（「继续播放 · 第 07 集 · 已看 00:42:17」）。
- 「找片源」从半屏 sheet 改为**浮动面板**：命中即出、凑够 2 个来源即停；
  底部主按钮随第一个可用来源即刻可播，不等全部完成。
- 换源/换季/想看收进工具栏图标组（右上），与 iOS 的悬浮玻璃按钮位置一致。

### 4.5 搜索（双栏）

- 左栏 384 宽：按片名聚合的结果（多季各占一行），顶部媒体类型筛选胶囊 + “已返回 N / 总源数”。
- 右栏：选中条目的海报、评分、播放、可用来源列表（延迟 / 吞吐 / 清晰度 / 线路数）。
- 搜索**边走边出**，不等待全量返回；⌘F 聚焦、回车自上而下、Esc 退出。

### 4.6 设置窗口：收整片源与应用

**已定稿：独立设置窗口（`Settings` 场景）。** 不做“主窗口内整页”，不占用主窗口导航栈。
单页分组 + 子页在设置窗口内推送；主窗口侧栏不再出现这些入口：

| 分组 / 子页 | 内容 |
| --- | --- |
| **内容与推荐** | 新版首页开关、口味设置、数据源与凭据（TMDB / Trakt / 豆瓣 / IMDb / AniList） |
| **播放偏好** | 默认倍速、进入详情自动播放、画面模式、连播/续播 |
| **片源与配置** | 配置列表、多仓切换、源清单与健康状态（可用/较慢/失效）、右键编辑/重命名/删除/恢复 |
| **并发检索数** | 2–16，每一轮同时检索的源数量 |
| **体检与诊断** | 网络与源体检日志、复制诊断信息、QuickJS 自检 |
| **数据管理** | 备份 / 导入快照、清理缓存与历史、iPhone 备份互通 |
| **关于** | 版本、开源许可、数据目录路径 |

- 主窗口侧栏不再出现上述任何入口；设置是独立窗口，不占用主窗口的导航栈。
- 片源行保持 iOS 的“三档健康胶囊 + 右键菜单”，右键动作与 iOS 长按菜单同源。

**落地写法（全部已在本机 SDK 核实）**

| 项 | 做法 | 可用性 |
| --- | --- | --- |
| 场景 | `Settings { SettingsView() }`，与 `RRVideoMacApp` 的 `WindowGroup` 并列 | `macOS 11+` |
| 打开 | 侧栏底部「设置…」用 `SettingsLink`；任何地方可用 `@Environment(\.openSettings)` | `SettingsLink` / `openSettings` 均 `macOS 14+`，与目标版本一致 |
| 菜单 | 系统自动接管 App 菜单的「设置…」（⌘,），无需手写条目 | 系统行为 |
| 尺寸 | `.defaultSize(width: 900, height: 520)`；用 `WindowResizability.contentMinSize` 禁止缩到不可用 | `macOS 13+` |
| 版式 | `Form` + `.formStyle(.grouped)` 单页分组；子页在设置窗口内 `NavigationStack` 推送（带 ‹ 返回） | `grouped` 表单 `macOS 13+` |
| 数据 | 直接编辑同一个 `AppStore.settings`（`AppSettings` 结构不变），写回走 `AppFileStore` 快照 | 现有代码 |
| 主题 | `.preferredColorScheme(.dark)` + `AppTheme.background`，与主窗口一致 | 现有代码 |

> 关键取舍：**不要**把设置做成 `WindowGroup` 的自定义窗口——`WindowGroup` 会被“新建窗口”复制出多份，
> 而设置必须是全局唯一的一份状态入口。`Settings` 场景天然单例，⌘, 由系统负责聚焦与置前。
> 若后续要把「片源与配置」提升为独立可停靠面板，也只在设置窗口内部用 `NavigationSplitView`，不开新场景。

### 4.7 播放器窗口：三态

| 状态 | 表现 |
| --- | --- |
| A 控件可见 | 顶栏玻璃按钮（‹ 标题 / 倍速 / PiP / 投屏 / 设置）、中央键、底部进度条、网速与分辨率 |
| B 控件隐藏 | 纯画面；鼠标空闲 2.5s 收起，移动/按键/悬停底部即恢复；快捷键始终可用 |
| C 设置面板 | 右侧滑入：倍速、音轨/字幕、自动连播、跳过广告、常亮、睡眠定时 |

- 独立 `Window`，不锁方向、不强制全屏；⌃⌘F 进系统全屏；窗口尺寸记忆。
- 标题块为单行：剧名 · 集名 · 画质 · 来源。
- VLC 内核时 PiP 与 AirPlay 置灰，并给出可执行的说明（“用原生内核重试”）。

### 4.8 交互规范：指针与键盘

| iOS 交互 | macOS 等价 | 备注 |
| --- | --- | --- |
| 左滑返回 | ⌘[ / ⌘] + 工具栏 ‹ + 触控板双指 | 侧栏切换不走返回栈 |
| 长按菜单 | 右键 / control-点击 / 触控板双指 | 同一份菜单定义 |
| 点击即进详情 | 单击选择、双击进入 | Finder 习惯 |
| 下拉刷新 | `refreshable` 保留 + 工具栏 ↻ | 触控板下拉可用 |
| 扫码加源 | 粘贴 URL / 拖入二维码图片 / 摄像头（可选） | 粘贴是主入口 |
| 触觉反馈 | 无；保留 0.1s 按钮缩放 | 不加声音反馈 |
| 控件自动隐藏 4s | 2.5s（鼠标空闲）+ 任意按键唤醒 | 比 iOS 略快 |
| 双击画面暂停 | 双击 + Space | 仅播放器窗口 |

### 4.9 状态与可发现性

- **加载**：骨架屏（首屏 5–7 张海报，惰性加载）。
- **空态**：无片源时页面内给「＋ 添加配置源」，不弹窗。
- **错误**：源不可达时给「重试 / 打开诊断」，保留页面结构。
- **菜单栏**：播放菜单（Space / ← / → / ⇧⌘P / ⇧⌘A / ⌃⌘F）只在播放器窗口可用；
  主窗口用 ⌘F / ⌘1–5 / ⌘, / ⌘[ ⌘]。
- **主流程**：发现/搜索 →（检查器回填）→ 找片源 → 独立播放器窗口 → PiP/投屏，
  主窗口全程可继续浏览。

### 4.10 视觉延续

- **沿用夜间色板**（`AppTheme` 是唯一外观），不做两套皮肤。
  `Color(uiColor:)` → `Color(nsColor:)`；`UIScreen.main.scale` → `NSScreen.main?.backingScaleFactor`。
- `glassEffect` 在 macOS 26+ 可用；macOS 14–25 退回现有 `ultraThinMaterial` 分支。
- 窗口背景：`.windowStyle(.hiddenTitleBar)` + 根视图 `AppTheme.background`，与 iOS 观感一致。
- 字体：`UIFont.systemFont` → `Font.system`；PingFang SC 在 Mac 上存在。

---

## 5. 关键子系统移植设计

### 5.1 播放内核（VLC）

| 项 | iOS 现状 | macOS 方案 |
| --- | --- | --- |
| 二进制 | `MobileVLCKit 3.7.5`（iOS xcframework） | **`VLCKit`（macOS）**，VideoLAN CocoaPods 分发；`fetch-vlckit.sh` 增加 mac 分支与校验 |
| 接入 | `canImport(MobileVLCKit)` | 改为 `canImport(VLCKit)`（Mc 上模块名是 `VLCKit`） |
| 绘制面 | `player.drawable = UIView` | `player.drawable = NSView`；`VLCVideoSurface` 改 `NSViewRepresentable` |
| 代码共享 | `VLCBridge` 已全部用委托/回调 | **同一份 `VLCBridge`**，只把 `UIView` ↔ `NSView` 的桥接按平台条件编译 |
| 双内核切换 | `AVPlayer`/`VLC` 状态机共用（`PlaybackHost` 的 `engineKind`） | 不变；失败回退逻辑不变 |

> 风险：`VLCKit` 的 macOS 版本号与 `MobileVLCKit 3.7.5` 不完全同步（当前 `VLCKit` 最新 3.7.3）。
> 统计接口（`statistics.inputBitrate`、音轨/字幕轨的 `audioTrackNames`）在两代间一致，
> 但**必须实测** `statistics` 是否仍存在于 macOS 发行版。若无，网速显示走 AVPlayer 的 `accessLog` 兜底。

### 5.2 播放宿主拆分（最重的工作量）

`PlaybackHost` 1795 行里有约 **70 处**需要平台分支，按功能分四组：

| 组 | 依赖 | 设计 |
| --- | --- | --- |
| **音频会话** | `AVAudioSession`（22 处）+ `SilentAudioKeepAlive` | 抽 `AudioSessionCapability`：`activate/category/interruption/routeChange`；iOS 实现在 Pod 内容不变；Mac 实现“什么也不做”，**中断改由 `NSWorkspace` 与 `NSSound` 无关**，只用 `NSApp` 的 `beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)` 保持不睡眠 |
| **应用生命周期** | `UIApplication.didEnterBackgroundNotification` 等 | `AppRuntime` 暴露 `didActivate/didResignActive/willTerminate`；Mac 映射 `NSApplication.didResignActiveNotification` / `willTerminate` |
| **常亮** | `UIApplication.shared.isIdleTimerDisabled` | Mac 用 `ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason:)`，`endActivity` 配对 |
| **电量/尺寸** | `UIDevice.current.batteryLevel` | Mac 用 `IOPSGetPercentRemaining`（需 IOKit）；取不到就不显示电池行 |
| **窗口** | `OrientationManager.keyWindow`（PiP 宿主挂载） | `WindowContext.keyWindow` → `NSApplication.shared.keyWindow`；PiP 宿主平台化 |
| **播放器 UI** | `PlayerScreen` 的 `UIViewRepresentable` 画面 | 改 `NSViewRepresentable`（`AVPlayerLayer` 在 `NSView.layerClass`）；手势层保留 |

> 推荐把 `PlaybackHost` 的改动**按“平台能力抽取”而不是“大量 #if”** 来做：
> 每抽出一项能力，iOS 行为应当**逐字节不变**（用现有 9 个离线脚本与一次真机冒烟验证），
> 这样每一步都可回滚，不会变成一个巨型 PR。

### 5.3 菜单栏与快捷键（Mac 独有）

在 `RRVideoMacApp` 里加 `.commands`：

| 菜单 | 快捷键 | 行为 |
| --- | --- | --- |
| 文件 → 打开 **设置 / 片源与配置…** | ⌘, 后切到片源 | 独立设置窗口（`Settings` 场景；片源是设置内子页） |
| 文件 → 导入备份… | ⇧⌘I | `fileImporter` |
| 文件 → 导出备份… | ⇧⌘E | `fileExporter` |
| 播放/暂停 | Space（`keyboardShortcut(.space, modifiers: [])` 只在播放器窗口生效） | `playback.togglePlay()` |
| 快进 / 后退 10s | ← / →（播放器窗口） | `skip(±10)` |
| 全屏 | ⌃⌘F | 系统全屏（播放器窗口） |
| 搜索 | ⌘F | 聚焦搜索框 |
| 发现 / 搜索 / 想看 / 收藏 / 历史 | ⌘1–⌘5 | 侧栏媒体库 |
| 设置… | ⌘, | 独立设置窗口（`Settings` 场景，系统菜单项） |

安全边界：Space 在非播放器窗口**不劫持**（Mac 上打字里的空格很常见），只在播放器窗口的 `.focusable()` 里处理。

### 5.4 扫配置二维码（Mac 上新形态）

iOS 的扫码依赖 `UIPictureInPictureController` 风格的三件套：相机 + Vision + 相册。macOS 的对应：
- **相机**：`AVCaptureSession` + `AVCaptureVideoPreviewLayer` 在 macOS 上**存在且可用**（实测头文件 `API_AVAILABLE(macos(10.7))`），但必须加 `NSMicrophoneUsageDescription`？→ 不需要（只读视频），但要 `NSCameraUsageDescription`。
- **Vision**：`VNDetectBarcodesRequest` 在 macOS 10.13+ 可用，完全复用现有识别代码。
- **从相册识别**：Mac 无 PhotosPicker 语义，改为**拖拽图片 / 粘贴截图 / “从剪贴板识别”**三入口。
- **最省事的 Mac 主入口**：**直接粘贴 URL**。桌面端“二维码搬运”很罕见，可以把扫码折叠成“高级”入口。

### 5.5 DLNA 与广告代理（局域网）

| 问题 | 现状 | Mac 方案 |
| --- | --- | --- |
| 局域网 IP 判定 | 写死 `en0`（`HLSAdProxy.detectLANAddress`、`DLNACaster.lanIPv4`） | 抽 `LANAddress.currentIPv4()`：枚举所有 `up` 且非 `loopback` 的 IPv4，**优先 en0，其次任意**。这一改动对 iOS 也更正确（iPhone 走热点/多网口时） |
| 沙盒网络权限 | — | 若非沙盒，无问题；若沙盒：`com.apple.security.network.client` + `network.server`（监听 127.0.0.1 / 0.0.0.0 都要） |
| SSDP 单播扫段 | 已有 `/24` 单播兜底 | 复用；macOS 上组播发送可行，**可去掉 iOS 的 entitlements 注释** |
| 监听回环 | `NWListener` | 不变；`HLSAdProxy` 无 UIKit 依赖（实测 0 命中） |

### 5.6 持久化与互通

- `AppFileStore` 不变（`Application Support/RRVideo/snapshot.json`）。
- **Mac 与 iOS 的 backup 包格式兼容**（`BackupPackage` 含 `schemaVersion` / `includesCredentials`），
  因此“Mac 导入 iPhone 备份”可直接工作。建议 Mac 首启提示“从 iPhone 导入备份”。
- 沙盒时路径会变成容器内；非沙盒走 `~/Library/Application Support/RRVideo`。**不要**放在 `Documents` 之外让 Finder 找不到。

### 5.7 系统能力对照

| iOS | macOS 替代 | 注意 |
| --- | --- | --- |
| `UIPasteboard.general.string` | `NSPasteboard.general.clearContents(); setString` | 剪切板权限不需要 |
| `UIActivityViewController`（备份导出） | `fileExporter`（推荐）/ `ShareLink` | `ShareLink` 在 macOS 上弹系统分享面板，体验一致 |
| `UIPhotoPicker`（扫码相册） | `NSOpenPanel` / 拖拽 `.onDrop` | |
| `UIViewControllerRepresentable` 的 TabBar 隐藏动画 | **删除** | macOS 侧栏无动画需求 |
| `ScrollEdgeBlur`（UIKit `UIVisualEffectView`） | SwiftUI `.scrollEdgeEffectStyle`（macOS 26+）或自绘 `LinearGradient` + `Material` | macOS 26+ 原生支持 |

### 5.8 端侧翻译

- `Translation` 在 macOS **存在**（`TranslationSession` macOS 15+，`@available(iOS 18.0, macOS 15.0, …)`）。
- `CatalogTranslationHost` 的 `#if canImport(Translation)` + `@available(iOS 18)` 需要改成 `@available(macOS 15, *)` 的双条件写法。
- 建议：macOS 部署底线若取 14.0，`Translation` 在 14.0–14.x 上不可用 → 退化原文（既有降级路径已存在，无需新写）。

---

## 6. 构建与工程配置

以下内容均为**方案示例**，本次未改动 `project.yml` 或任何脚本。要点：
- macOS target 与 iOS target 各自独立 deployment target / Info.plist / 依赖
- 共用源继续由同一个 `RRVideo/` 目录提供（不需要复制代码）
- `Resources/js` 必须继续 `type: folder`；`ThirdParty/quickjs` 两平台共用
- VLCKit 两套二进制并存：`Vendor/MobileVLCKit-binary/`（iOS）与 `Vendor/VLCKit-macos/`（Mac）

### 6.1 `project.yml` 目标结构（示意）
```yaml
options:
  deploymentTarget:
    iOS: "17.0"
    macOS: "14.0"          # 底线；若要 translation，取 15.0
  # ...

targets:
  RRVideo: { ... 现状 ... }
  RRVideoMac:
    type: application
    platform: macOS
    sources:
      - path: RRVideo
        excludes: [ "Resources/Info.plist", "Resources/js" ]
      - { path: RRVideo/Resources/js, type: folder }
      - { path: ThirdParty/quickjs, includes: ["*.c","*.h"] }
      - { path: RRVideo/Platform/MacOnly }
    dependencies:
      - { framework: Vendor/VLCKit-macos/VLCKit.xcframework, embed: true, codeSign: true }
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.rodger.rrvideo.mac
        INFOPLIST_FILE: RRVideo/Platform/MacOnly/Info-mac.plist
        MACOSX_DEPLOYMENT_TARGET: "14.0"
        SWIFT_OBJC_BRIDGING_HEADER: RRVideo/RRVideo-Bridging-Header.h
        HEADER_SEARCH_PATHS: ...
        OTHER_CFLAGS: ...
        ENABLE_HARDENED_RUNTIME: YES
        # 非沙盒分发用 Developer ID + 公证（见 §8）
```

### 6.2 新增 `scripts/fetch-vlckit.sh` 分支

```bash
case "$(uname -m)" in
  arm64)  # 本机是 Apple Silicon，但构建目标仍是 macOS universal
    ;; esac
# 新增：
if [ "$PLATFORM" = "macos" ]; then
  FILE="VLCKit-3.7.3-319ed2c0-79128878.tar.xz"   # 88 MB
fi
```

> 当前 `fetch-vlckit.sh` 固定下载 `MobileVLCKit-3.7.5`（233MB）。Mac 需另存 `Vendor/VLCKit-macos/`，
> 并保留两套二进制并存（iOS 用 Mobile，Mac 用 VLCKit），避免互相 path 干扰。

### 6.3 Info-mac.plist 关键项

| Key | 值 | 原因 |
| --- | --- | --- |
| `NSAppTransportSecurity.NSAllowsArbitraryLoads` | true | 与 iOS 相同；HTTP 源站 |
| `NSLocalNetworkUsageDescription` | 与 iOS 一致 | Emby / 采集站局域网 |
| `NSCameraUsageDescription` | 扫码 | 若做 Mac 扫码 |
| `NSHumanReadableCopyright` | 保持一致 | — |
| `LSMinimumSystemVersion` | 14.0 | — |
| `CFBundleShortVersionString` / `CFBundleVersion` | 与 iOS **同版本** | 便于对照 |

> 注意：macOS 的 `Info.plist` 里 **没有** `UIUserInterfaceStyle`、`UISupportedInterfaceOrientations`、
> `UIRequiresFullScreen`、`UIBackgroundModes`。构建时不要让 xcodegen 把 iOS 那份复制过去。

### 6.4 构建产物与分发

| 项 | 方案 |
| --- | --- |
| Debug 构建 | `xcodebuild -scheme RRVideoMac -derivedDataPath ./build/mac` |
| 分发 | Developer ID 签名 + Notarization（`notarytool`）；不做 App Store |
| 体积 | VLCKit macOS ≈ 100–150MB 包体（比 iOS 略小） |
| 依赖 | 不需要 XcodeGen 之外的新工具 |

---

## 7. 分阶段路线图（每阶段可独立验收）

> 总估 **25–35 人日**。所有阶段都假定“先做 Platform 抽象、后做 Mac 壳”，以保证 iOS 不回归。

### 阶段 0：工程与平台骨架（3–4 天）

**交付**
- [ ] `project.yml` 双重 target；`RRVideoMac` 空壳能编译
- [ ] `Platform/` 目录与 5 个能力协议 + iOS 实现（iOS 行为不变）
- [ ] `fetch-vlckit.sh` 支持 mac 分支；`Vendor/VLCKit-macos/` 下载到位
- [ ] 9 个离线回归脚本在 iOS 改后仍全绿
- [ ] 一份 `MAC_HANDOFF.md` 起始骨架（照着 `ios/HANDOFF.md` 的结构）

**验收**：iOS `xcodebuild build` 成功 + Mac 空窗口能启动 + 9 个 probe 全绿。

### 阶段 1：浏览层（数据 + 首页/搜索/详情/我的/设置）（5–7 天）

**交付**
- [ ] `PosterStore` `UIImage` → `PlatformImage`（`NSImage` 同等降采样）
- [ ] `Theme` 的 `Color(uiColor:)` / `UIScreen` 换平台化
- [ ] `RRVideoApp` 拆成 `RRVideoApp`（iOS）与 `RRVideoMacApp`（Mac）
- [ ] Mac 主窗口：Sidebar（只放媒体库五项 + 底部设置入口）+ 主内容；最小宽度约束
- [ ] **设置窗口：`Settings` 场景**（⌘, 由系统菜单打开，900×520，`Form(.grouped)` 单页分组，片源与配置为设置内子页）
- [ ] `navigationBarTitleDisplayMode` / `.toolbarBackground(..., .navigationBar)` / `.topBarTrailing` 统一替换为平台可用的 toolbar 写法（`navigationBarTitleDisplayMode` 命中 17 个文件，建议收敛为 `MacToolbarAdapter` 扩展或 `#if os(iOS)` 包一层）
- [ ] 搜索：`searchable`（Mac 聚焦 ⌘F）；原 `showSearch` sheet 保留为“快速搜索”变体
- [ ] `ScrollEdgeBlur` macOS 分支：macOS 26+ 用系统滚动边缘；否则用渐变 + `Material`
- [ ] `TabBarAnimator` 从 Mac target 排除（文件移入 `Platform/MacOnly` 的排除清单或 `#if os(iOS)`）

**验收**：Mac 上能导入一份配置、看到海报墙、搜索到条目、打开详情。

### 阶段 2：播放与 PiP（8–12 天，重头）

**交付**
- [ ] `VLCBridge` 平台化（`VLCKit` 接入；`NSView`/`UIView` 双表面）
- [ ] `PlaybackHost` 抽取 `AudioSessionCapability` / `AppRuntime`；iOS 行为不变（真机冒烟）
- [ ] Mac 播放器窗口：独立 `Window` + 现有 `PlayerScreen` 控件 + Space/←/→ 快捷键
- [ ] `AVPlayerLayer` 的 `NSViewRepresentable`（`PlayerLayerView`）
- [ ] PiP 重写：`NSView` 宿主 + `AVPictureInPictureController(playerLayer:)`；Mac 上“PiP”= 独立浮动窗口，行为与 iOS 对齐（VLC 仍不支持）
- [ ] 电量/常亮/睡眠/中断改为 Mac 实现位；`isIdleTimerDisabled` → `beginActivity`
- [ ] 网速统计（AV `accessLog` + VLC `statistics`）mac 实测与兜底
- [ ] 失败恢复链路（重试/换线/watchdog）逐条在 Mac 验证

**验收**：Mac 上能播 m3u8/mp4（AV）与 MKV（VLC）；切集、续播、倍速、PiP、睡眠定时、空格暂停全部可用。

### 阶段 3：投屏、广告与系统集成（4–6 天）

**交付**
- [ ] `LANAddress` 平台化（en0 优先 + 任意网口兜底）；`HLSAdProxy` LAN 模式验证
- [ ] `DLNACaster` 在 Mac 上发现电视并投屏（AVTransport 全流程）
- [ ] `AVRoutePickerView` 在 Mac 上作为 SwiftUI 桥（`NSViewRepresentable`），AirPlay 可用
- [ ] 数据管理：`ShareLink`/`fileExporter` 替换 `UIActivityViewController`；`NSPasteboard` 替换 `UIPasteboard`
- [ ] 扫码：Mac 版扫码页（相机/剪贴板/拖拽图）或直接以“粘贴 URL”为主入口
- [ ] 备份 Mac ↔ iPhone 双向往返测试

**验收**：Mac 投到同一电视、Mac 导出备份在 iPhone 导入成功。

### 阶段 4：打磨与发布（3–5 天）

**交付**
- [ ] 菜单栏、快捷键全量；多窗口状态记忆（窗口大小/位置）
- [ ] 键盘/鼠标可用性与焦点环；VoiceOver 用 `accessibilityLabel` 检查
- [ ] 冷启动/首屏性能：Mac 上 20+ 栏目惰性加载确认；`LazyVGrid` 列数按窗口宽度自适应（建议 4–6 列）
- [ ] 9 个离线回归脚本各跑一遍；新增 Mac 冒烟的 `-searchDiagnostics` 等 launch 参数（可沿用）
- [ ] `MAC_HANDOFF.md` 完善：构建坑、不变量、真机验证清单
- [ ] Notarization 与分发 dmG/zip；版本升到 **3.0.0**（major：平台扩展）

**验收**：非开发者 Mac 上双击安装、导入配置、播放、投屏、退出全流程。

---

## 8. 风险清单与对策

| # | 风险 | 概率/影响 | 对策 |
| --- | --- | --- | --- |
| 1 | `VLCKit` macOS 构建与 `VLCBridge` 的统计/音轨 API 不一致 | 中/高 | 阶段 0 先用一个最小“VLC 空跑”探针验证（`vout` 渲染面 + `statistics` 存在性），不等到阶段 2 才发现 |
| 2 | Mac 版 `PiP` 与“窗口化”播放的语义冲突（用户可能不再需要 PiP） | 中/中 | 首期把 PiP 做成“独立播放窗口”的同义词；如果不写 PiP，减少 2–3 天 |
| 3 | `AVAudioSession` 语义迁移遗漏（中断/interruption/路由）造成耳机拔插、来电后不恢复 | 高/中 | 阶段 2 做一次“中断矩阵”手工清单，从 `handleAudioInterruption`、`handleAudioRouteChange` 逐条移植；Mac 上只有“设备切换/睡眠/锁屏”三类 |
| 4 | 局域网 IP 在 Mac 上取错（en0 缺失）导致投屏/广告代理静默失效 | 中/高 | 统一 `LANAddress`，并在诊断页新增“当前局域网地址”行 |
| 5 | `navigationBar` 相关 API 改动散落 18 个文件，易漏 | 高/低 | 用脚本统计（`grep -rn navigationBarTitleDisplayMode`）逐个清单；把 `.navigationBar` 相关全部收敛为一个宏/扩展 |
| 6 | `TabBarAnimator` 删除导致 iOS 上有回归 | 低/中 | 该文件只在 iOS 保留；Mac target 不编译它。iOS 回归照旧 |
| 7 | 快照/备份在 Mac 上路径变化，用户“找不到数据” | 中/中 | 诊断页显示数据目录路径；首启引导说明 |
| 8 | 无签名分发被 Gatekeeper 拦截 | 中/高 | Developer ID + 公证；README 提供自构建步骤与首次打开指引 |
| 9 | `Translation` 在 macOS 14 不可用 | 中/低 | 把部署底线设在 15.0，或接受“原文 + 译”退化（已存在路径） |
| 10 | 大重构把 iOS 拖挂（回归失败） | 中/高 | 原则：**iOS 侧每一步行为不变**；每个阶段结束跑 9 个离线脚本 + iOS 冒烟 + 至少一次真机播放 |

---

## 9. 验收标准

### 9.1 自动回归（Mac 上直接跑）

```bash
for p in adfilter jse jspider series classtree ratings playback-recovery homehero; do
  bash scripts/$p-probe/run.sh || echo "FAILED: $p"
done
```
> 这些脚本本来就使用 `xcrun -sdk macosx`，迁移后可在 Mac 上跑；唯一需要新增的是 `PlatformImage` 相关编译依赖。

### 9.2 手工清单（Mac）

- [ ] 冷启动 → 导入 TVBox 配置 → 海报墙 → 详情 → AVPlayer 起播
- [ ] MKV / HEVC 走 VLCKit 起播、音轨/字幕切换、倍速
- [ ] 续播（关 App 再开）、历史进度、收藏与想看
- [ ] PiP：播放器开始后点 PiP，切到别的 App，画面继续
- [ ] DLNA 投到电视，断开回本机
- [ ] AirPlay 路由按钮可用
- [ ] 广告代理：HLS 起播时有网速、拦截统计可见
- [ ] 导入 iPhone 备份、导出到 iPhone
- [ ] 菜单快捷键：⌘F / ⌘1–5 / ⌘, / Space（播放器内）/ ⌃⌘F
- [ ] 设置：⌘, 打开独立设置窗口；设置窗口内切到片源子页，主窗口不受影响
- [ ] 多显示器：把播放器窗口拖到第二块屏，继续播
- [ ] 最小窗口 900×600 下主页面不重叠、不裁切

---

## 10. 建议的第一批提交（不改代码的规划流）

> 按仓库惯例，每个提交都应可独立构建。以下为变更顺序建议，**本次均未执行**：

1. `docs(mac): macOS 移植方案与可视化`（本文 + HTML）—— 本次交付
2. `chore(build): project.yml 增加 RRVideoMac 空 target 与 VLCKit mac 下载脚本`（阶段 0）
3. `refactor(platform): 抽出 AudioSession/AppRuntime/PlatformImage 能力协议（iOS 行为不变）`
4. `feat(mac): 主窗口 Sidebar + 复用浏览层`
5. `feat(mac): 播放器窗口 + VLCKit 接入 + PiP 宿主`
6. `feat(mac): DLNA/AirPlay + 数据互通 + 菜单快捷键`
7. `release: 3.0.0`

---

## 11. 附：与 iOS 现状的对照表（给评审用）

| iOS 能力 | Mac 首期 | 备注 |
| --- | :---: | --- |
| 海报墙 / 经典首页 | ✅ | 布局按窗口宽度自适应列数 |
| 全源搜索 | ✅ | ⌘F 聚焦；结果流相同 |
| 详情 / 找片源 / 换源 | ✅ | 半屏 sheet → Mac 面板/弹窗，`presentationDetents` 可用 |
| AVPlayer 播放 | ✅ | 需去掉 `fullScreenCover` 与方向锁 |
| VLC 播放 | ✅（换 VLCKit） | MKV/HEVC/DTS |
| PiP | ✅（若做） | 独立窗口/系统 PiP |
| AirPlay | ✅ | `AVRoutePickerView` macOS 可用 |
| DLNA | ✅ | 需网口检测修正 |
| 广告过滤（127.0.0.1 代理） | ✅ | 监听不变；LAN 模式需网口 |
| 端侧翻译 | ✅（macOS 15+） | 14 上退化原文 |
| 扫码 | ⚠️ 改为粘贴/拖拽为主 | Mac 少见 |
| 触觉反馈 | ❌ → 无 | 视觉反馈保留 |
| 竖/横屏锁 | ❌ | Mac 无方向 |
| TabBar 收起动画 | ❌ | 侧栏不需要 |
| iPhone-only 形态 | ❌ | Mac 窗口化 |
