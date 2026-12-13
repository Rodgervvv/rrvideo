# macOS 移植 — 实施记录（2026-12-13）

> 方案见 [`MAC_PORT_PLAN.md`](MAC_PORT_PLAN.md) 与可视化页 [`MAC_PORT_PLAN.html`](MAC_PORT_PLAN.html)。
> 本文记录**实际落地了什么、和方案有哪些偏差、验证到什么程度**。

## 结论

`RRVideoMac` 目标已经构建、启动、并逐屏验证过：

| 项 | 结果 |
| --- | --- |
| macOS 目标构建 | ✅ `BUILD SUCCEEDED`（Xcode 27.2 / macOS 14.0 部署目标） |
| iOS 目标构建 | ✅ `BUILD SUCCEEDED`（回归未破坏） |
| 离线探针 9 个 | ✅ 全部通过 |
| 主窗口 | ✅ 深色侧栏 + 媒体库五项 + ⌘1–⌘5 + 底部「设置…⌘,」+ 片源状态；Hero/媒体类型/最新影视正常渲染 |
| 设置窗口 | ✅ 独立 `Settings` 场景，⌘, 由系统菜单打开；单页分组；片源/应用全部收在这里；子页可推入 |
| 播放器窗口 | ✅ 独立 `Window`，与主窗口并存；HLS 起播、进度前进、倍速/PiP/投屏/设置按钮齐全 |
| VLC 内核 | ✅ macOS 版 VLCKit 3.7.3 已链接，`canImport(VLCKit)` 生效 |

## 与方案的偏差（均为实机发现，已回写方案认知）

1. **侧栏不能用 `NavigationSplitView`。**
   它的侧栏列是系统 `NSVisualEffectView`（`.sidebar` 材质），会跟随系统浅色外观；
   `.scrollContentBackground(.hidden)` 与 `.background` 都压不住，深色模式下变成
   「白底 + 白字」。改为自绘两栏 + 可拖拽隔条（`MacRootView`）。
2. **外观必须在 `applicationDidFinishLaunching` 锁死。**
   `NSApp` 在 `App.init` 里还是 nil（异步设也赶不上），必须用
   `@NSApplicationDelegateAdaptor` + `NSApp.appearance = .darkAqua`，并在窗口级再设一次。
3. **`immersiveScrollEdge` 在 macOS 必须 no-op。**
   iOS 的滚动边缘模糊换成 `NSVisualEffectView` 后，会在页面顶部压出一条不透明黑带。
4. **`keyboardType` / `textInputAutocapitalization` / `navigationBarTitleDisplayMode` /
   `.topBarTrailing` / `.topBarLeading` / `.toolbarBackground(..., .navigationBar)` /
   `.insetGrouped` / `.statusBarHidden` / `.tabViewStyle(.page)` / `.fullScreenCover`
   在 macOS SDK 里是「符号不存在」而不是 deprecated。**用同名 shim 抹平**
   （`Platform/MacSwiftUIShim.swift` + `Platform/ViewCompat.swift`），而不是把 30+ 个文件
   逐个 `#if os(iOS)` —— 否则每个 iOS 提交都要维护双份。
5. **VLCKit 官方 macOS 包最高是 3.7.3**（iOS 的 MobileVLCKit 已到 3.7.5）。
   两者 3.x API 面一致（`statistics` / `audioTrackNames` / `drawable` 均可用），无漂移。
6. **macOS 的 VLCKit 压缩包多套一层 `VLCKit - binary package/`**，
   `fetch-vlckit.sh` 里做了自动扁平化。
7. **PiP**：`AVPictureInPictureController` 在 macOS 10.15+ 可用；但
   `canStartPictureInPictureAutomaticallyFromInline` 是 iOS 专属，已加平台条件。
8. **`AVRoutePickerView`**：macOS 版是 `NSView`，没有 `tintColor`/`activeTintColor`/
   `prioritizesVideoDevices`（实测 SDK）。Mac 分支只设无障碍标识。
9. **`AVAudioSession`**：明确 `API_UNAVAILABLE(macos)`。抽象成
   `AudioSessionProviding`（iOS = 真会话；Mac = 空操作）+ `AudioEventObserving`
   （iOS = 中断/路由/媒体服务四个通知；Mac = 输出设备变化）。
10. **LAN 地址**：原实现写死 `en0`。Mac 上可能是 en1/en5/en10，抽到 `LANAddress`：
    优先 en0，否则取第一个非回环、非 169.254 的 IPv4；iOS 仍跳过 `pdp_ip*`。
11. **终端截图权限**：本机 `screencapture` 拿不到窗口内容（整屏全黑）。
    为此加了 DEBUG 级 `MacSnapshot`：`cacheDisplay` 把窗口内容画到位图，
    不依赖屏幕录制权限，可在无头环境做渲染自检。
    （已知限制：`AVPlayerLayer` 的合成层抓不到，播放器窗口截图里画面是黑的，但控件与进度正常。）

## 新增文件

```
ios/RRVideo/Platform/            平台抽象层（全部是新增，iOS 侧行为不变）
  PlatformImage.swift            PlatformImage + platformImage(from:/data:) + Image(platformImage:)
  AppRuntime.swift               常亮 / 设备信息 / 剪贴板 / 分享 / 终止通知
  AudioSession.swift             会话与音频事件
  WindowContext.swift            方向 / 安全区 / 平台视图别名 / PlatformViewRepresentable
  LANAddress.swift               局域网 IPv4
  PlatformFont.swift             文本测量字体
  DeviceBattery.swift            电量（Mac 恒为未知）
  MacSwiftUIShim.swift           仅 macOS：同名 SwiftUI shim
  ViewCompat.swift               statusBarHidden / toolbar(.hidden) / fullScreenCover / Hero 翻页
ios/RRVideo/App/MacApp.swift     macOS 入口（主窗口 + 播放器窗口 + Settings 场景 + 菜单）
ios/RRVideo/UI/MacShell.swift    macOS 壳层（自绘侧栏、设置窗口）
ios/RRVideo/UI/RouteDestination.swift  路由目的地（两平台共用）
ios/RRVideo/Resources/Info-mac.plist
ios/RRVideo/Resources/RRVideoMac.entitlements
```

## 已修改的 iOS 文件（都只是「平台化」，不改行为）

`Theme`（系统色写死深色值）、`PosterStore`/`PosterImage`/`PosterWallComponents`（UIImage→PlatformImage）、
`PlaybackHost`（音频会话/常亮/方向抽象）、`PlayerScreen`（VideoSurface/电量/玻璃）、
`PiPPresenter`、`VLCBridge`（双模块名 + PlatformView）、`DLNACaster`（LANAddress + 会话）、
`CastSheet`、`QRScannerView`（拆出 `QRCodeDecoder`，Mac 用选图识别）、
`ScrollEdgeBlur`、`TabBarAnimator`、`AppOrientation`、`RootView`、`RRVideoApp`、
`MineView`（分享/剪贴板/设备信息）、`DetailView`（字体测量）、以及若干 iOS 26 玻璃分支
（`CategoryView` / `SearchView` / `MediaTypeCatalog` / `CatalogTranslationHost`）。

## 版本

两端统一 **3.0.0**（平台扩展属 major）。`Info.plist` build 6，`Info-mac.plist` build 1。

## 补齐与实测（2026-12-13 第二轮）

| 项 | 结果 |
| --- | --- |
| 启动崩溃 | 唯一报告是首版 `RRVideoMacApp.init()` 里写 `NSApp.appearance`（NSApp 尚为 nil 的隐式解包）→ `EXC_BREAKPOINT`。04:15 已修；本轮再把外观锁到 `applicationDidFinishLaunching`，并加启动残留播放器窗口收敛（`PlaybackSessionFlag`） |
| 广告代理 | ✅ 实测：起播带 6 段 `/adjump/` 广告的清单，上游只收到 `seg*.ts` 请求，**从未请求任何广告分片** |
| DLNA 发现 | ✅ 实测：`-dlnaSelfTest` 发现局域网真实设备「Rodger的大屏」 |
| ⌘F / ⌘2 / 聚焦 | ✅ 实测：⌘2 切到搜索并自动把光标放进输入框；直接敲键盘即写入搜索框并发起检索 |
| Space 不劫持 | ✅ 实测：主窗口里 Space 正常作为文字输入 |
| 三栏检查器 | ✅ 实现 + 截图：≥1280pt 点海报回填右侧检查器（海报/标题/评分/播放/来源/相似/简介），「打开完整详情」进整页 |
| App 图标 | ✅ `AppIconMac.appiconset`（16–512 @1x/2x），由现有 1024 图标生成 |
| 打包 | ✅ `scripts/build-mac.sh`：Release 归档 → 签名 → 校验 → zip；Release 产物已实测启动 |
| 公证 | ⚠️ 脚本已就绪（`--notarize`），但本机只有 Apple Development 证书、没有 Developer ID，无法实际跑公证 |

### 「解锁后打开像崩了」的完整成因（2026-12-13 第三轮）

用户报告的现象由两件事叠加而成，都已在实机复现并修复：

1. **启动即崩（真实崩溃）**：首版 `RRVideoMacApp.init()` 直接写 `NSApp.appearance`。
   `NSApp` 在 App.init 阶段还是 nil 的隐式解包可选值 → `EXC_BREAKPOINT` /
   `_assertionFailure`，崩溃栈落在 `RRVideoMacApp.init()`。04:15 已整体改到
   `applicationDidFinishLaunching`；之后再无新崩溃报告。
2. **窗口跑到屏幕外（看起来像崩溃）**：系统会恢复上次窗口坐标
   （`NSWindow Frame SwiftUI.WindowGroup…`）。合盖唤醒 / 显示器配置变化后，
   旧坐标可能落在所有屏幕之外 —— 进程活着、窗口存在（`CGWindowList` 能查到），
   但屏幕上什么都没有。已复现：注入 `8000 8000` 坐标后启动，窗口不可见。
   修法：`MacAppDelegate.clampWindowsOnscreen()` 在启动后把不相交于任何屏幕可视区的
   窗口移回主屏中央。**实测有效**（注入屏幕外坐标 → 启动后回到 138,108 且 onscreen=1）。

另外两个实机问题同轮修复：
- 首页片源胶囊顶在窗口红绿灯按钮上（macOS 无导航栏，工具栏左侧项就在按钮区）→
  改为浮在 Hero 左上角。
- 播放自检写进了真实观看历史 → `siteKey == "debug"` 的请求不再 `recordOpen`。

### 视觉：向苹果官方观感对齐（3.0.2）

用户反馈「纯黑太不协调」「尽量所有组件用原生方案、多利用流体玻璃」。落地：

| 项 | 改法 |
| --- | --- |
| App 图标 | **直接复用移动端图标**：mac 的 10 个尺寸并入同一个 `AppIcon.appiconset`，不再单独维护 `AppIconMac` |
| 配色 | macOS 取苹果 darkAqua 实测值：窗口 `#1E1E1E`、卡片 `#282828`、控件 `#3A3A3C`、分隔线白 12%；文字用系统 label 阶梯（白 85/55/25%）。iOS 保持原色板不变 |
| 侧栏 | Finder / 音乐式度量：行高 28、图标 16、圆角 6、左内距 8、组标题 `.caption`；选中态用**系统强调色**（不抢品牌橙）；侧栏底比内容亮一档 |
| 窗口 | 隐藏标题、`fullSizeContentView`、底色用系统窗口色 —— 只留红绿灯，内容顶到上沿 |
| 玻璃 | `Platform/MacGlass.swift`：macOS 26+ 用系统 `glassEffect` / `GlassEffectContainer`（与 iOS 26 同一套 Liquid Glass），14–25 退回 `.ultraThinMaterial` |
| 检查器 | 16pt 外边距、系统字号、播放按钮 `.borderedProminent` 原生样式 |
| 片源胶囊 | **不用玻璃**：Liquid Glass 在近乎纯黑的 Hero 上取样接近黑，白字被反成白底白字（实机确认）。改用 `.regularMaterial`，可读性优先 |

### 剩余未做（都有明确的阻塞原因）

- **公证**：需要 Developer ID Application 证书 + notarytool 凭据（属账户/证书，不是代码）。
- 三栏检查器只在「点海报」路径生效；搜索结果的「直接起播」路径仍走播放器窗口 —— 与 iOS 一致。

