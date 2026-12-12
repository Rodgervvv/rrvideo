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

## 未完成 / 下一步

- 广告代理（`HLSAdProxy`）在 Mac 上的入站监听尚未实测（entitlements 已开 network.server）。
- DLNA 发现与投屏在 Mac 上尚未实测（逻辑复用，地址来源已修）。
- 菜单栏「播放」菜单的 Space 快捷键在非播放器窗口是否正确不劫持，尚未逐项验证。
- 三栏检查器（≥1280pt）首期未做，详情仍走推送页（方案 §4.1 的后续项）。
- 打包分发（Developer ID + notarytool）未做。
