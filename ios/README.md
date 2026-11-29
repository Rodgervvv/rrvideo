# RR影视 · iOS

> **接手这个工程先读 [`HANDOFF.md`](HANDOFF.md)** —— 交接文档，含构建踩坑、文件地图、
> 关键不变量、type3 协议边界、真机待验清单。本文只讲功能范围与首次构建。

原生 SwiftUI + UIKit 的 iOS 客户端，功能对齐 `../entry` 的 HarmonyOS 工程。
目标机 iPhone 15 Pro Max（430 × 932 pt），最低 iOS 17.0，iPhone-only，支持竖屏与播放器横屏。

## 当前状态（2026-11-26）

已完成真机目标编译，并已签名安装到 iPhone 15 Pro Max；首页、内置 CMS 源列表与详情页已目验：

- 工程与构建：XcodeGen、iPhone-only、个人 Team 持久化、无第三方 UI 依赖、App 图标/启动背景、ATS 放开、Local Network 权限声明。
- 适配：**原生共享导航栏**（标题/返回/工具项由系统导航栏管理，固定屏幕位置、转场时由系统刷新；首页片源入口是系统工具项；搜索页使用原生 `.searchable`；系统边缘返回手势）；Hero 整体下沉 28pt 并用顶部 alpha 遮罩从纯黑淡入（按宽高比算高）；搜索/我的走原生 TabView 三页签；海报图强制裁进卡片边界。
- 首页推荐：横幅不是取列表前几张，而是按更新/年份/豆瓣缓存热度/评分/连载状态打分，按系列去重、按类型限量混排（移植鸿蒙 `buildHeroPicks`，见 `Core/HomeHeroPicker.swift`）；媒体类型圆钮只保留类型色底 + 图标，不再叠海报。
- 数据层：CMS JSON/XML 内容嗅探、type3 JS 蜘蛛（QuickJS 五入口 / 远程模块 / `parses`）、分类/列表/详情/搜索、播放串解析、Emby（稳定 DeviceId / 400ms 限频 / DirectStreamUrl）、配置解析（明文 / Base64 / AES-ECB）、多仓选择、Keychain、本地快照持久化。
- 页面：Splash、沉浸首页（Hero 轮播/继续观看/媒体类型/分页/下拉刷新/换源）、聚合首页（多源并发 + 按片名归一去重）、分类二级页（单行独立原生下拉筛选：类型/排序/年代/地区等，iOS 26+ 为系统 Liquid Glass，选中后显示当前值，无卡片底色）、搜索（并发 + 按片聚合 + 按源视图 + 排序 + 分页）、详情（多线路/选集/续播/相似推荐）、我的、收藏与历史、设置四类页面、配置管理（TVBox/CMS/Emby）。
- 播放：AVPlayer + MobileVLCKit 3.7.5 双内核，按扩展名选路、AVPlayer 失败自动回退 VLC；播放/暂停/seek/倍速/画幅/选集/上下集/睡眠定时/自动连播/续播/断点保存/锁屏播控；VLC 路径支持音轨与字幕轨选择。2026-11-26 新增：失败自动原地重试并切下一线路、8 秒断流 watchdog、耳机拔出/来电中断处理、AV 路径拖动预览、VLC 睡眠定时修复；播放器控件改为顶栏 Liquid Glass 按钮 + 底部原生进度条，双击暂停/播放，返回即退出播放（不再后台续播）。
- 广告过滤（两层）：本机 HLS 代理改写播放清单，广告分片不下发（`Core/HLSAdProxy.swift` + `Core/AdFilter.swift`）；代理异常自动回退上游直连，并用运行时兜底 seek 兜住漏网广告，跳过时有可撤销提示。
- JS 运行时：QuickJS 2024-01-13 编入 App，`host.js` 原样运行，`req/pdfh/pdfa/pd/local` 等生态全局可用；type3 五个入口与播放头已接入，HTTP 驱动及相对模块按 URL 哈希缓存。
- 数据：备份导出（可选是否含 Emby 凭据）与导入；配置支持相机扫码 / 相册识别二维码。
- 元数据：豆瓣 suggest + rexxar 详情（评分/简介/导演/演员/封面），未收录时百度百科兜底；串行闸门与 403 静默期，避免软限流。
- 外观：统一**夜间模式**（纯黑背景 + 深色表面），没有日间色板、也不跟随系统；`Info.plist` 里 `UIUserInterfaceStyle=Dark` 一并锁住系统 sheet/键盘。

## 首次构建

```bash
cd ios

# 1) 拉播放内核 + 合并个人私有内置源（BuiltinSources.json 不入库）
./scripts/fetch-vlckit.sh
bash scripts/sync-builtin-sources.sh
# 国内网络可先设置代理：
# HTTPS_PROXY=http://127.0.0.1:7890 ./scripts/fetch-vlckit.sh

# 2) 生成 Xcode 工程
xcodegen generate

# 3) 编译（无签名校验，用于 CI/语法验证）
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev CODE_SIGNING_ALLOWED=NO build
```

真机运行：

1. `project.yml` 已保存个人 Team；若换 Team，在 Xcode 改完后同步写回 `project.yml`；
2. Bundle ID 默认 `com.rodger.rrvideo`，如冲突请修改 `project.yml` 后重新 `xcodegen generate`；
3. 手机开启开发者模式并信任本机，选择设备 Run。

> 本机环境若禁止嵌套 `sandbox-exec`（宏插件服务会报 `malformed response`），工程已在
> `OTHER_SWIFT_FLAGS` 中加入 `-disable-sandbox`，仅影响编译期宏进程，不影响 App 沙箱与签名。

## 目录

```
ios/
  project.yml                 XcodeGen 工程定义
  RRVideo/
    App/                      App 入口、路由、全局弹层、AppStore
    Core/                     模型、网络、CMS/Emby、配置、缓存、持久化、元数据
    Playback/                 播放宿主、AVPlayer/VLC 桥、播放器 UI
    UI/                       首页/搜索/详情/分类/我的/设置/主题
    Resources/                Info.plist、Assets、VLC 许可证
  RRVideo/Core/JSEngine/      QuickJS 宿主桥（C）+ Swift 封装
  RRVideo/Resources/js/       host.js 与 lib/*.js（folder 引用，保留目录结构）
  ThirdParty/quickjs/         QuickJS 源码（MIT，随仓库）
  Tests/                      单元测试（需模拟器/真机 runtime 才能执行）
  scripts/fetch-vlckit.sh     第三方播放内核下载
  scripts/adfilter-probe/     广告规则回归（macOS 直跑，无需模拟器）
  scripts/jse-probe/          QuickJS 宿主桥验收（同上）
  scripts/spider-config-probe/ type3 配置解析与旧数据兼容
  scripts/jsspider-probe/     type3 五入口 + HTTP 驱动全链路探针
```

## 已知边界与待办

- **type3 已接通、真源待验**：`home/category/detail/search/play` 与 `parses` 已接线，本地 HTTP 驱动夹具全绿；
  尚未用真实源检查各生态驱动的宿主兼容性，也未做真机网络验收。
- **XBPQ 不做**：`csp_*` 依赖 Java 解释器，导入时保留条目并标为不可运行，不投入实现。
- **广告过滤需真机复验**：规则引擎已用真实形状清单回归（`scripts/adfilter-probe`），
  本机代理能否被 AVPlayer 接受、上游是否拒绝回环请求，都要真机跑一遍。
- **DLNA 已按决策改为 AirPlay**：AVPlayer 路径可用系统路由投送；VLC 路径（MKV/DTS）不能 AirPlay，界面会隐藏投送入口。
- **扫码识别为地址**：二维码内容若是纯文本（比如一段 Base64 配置），会提示改用粘贴入口。
- **拼音搜索暂不做**：CMS/type3 源只认中文关键词；本地也没有可靠的全站片名索引，按用户决定暂不实现。
- **外挂字幕未做**：当前只有 VLC 内嵌字幕轨选择，不下载外部 `.srt/.ass`。
- **真机深水区未完成**：首页/详情已有真机证据；VLC 解码、广告代理、PiP 悬浮窗、AirPlay、局域网权限与长时性能仍需复验。本轮新增的自动换线路、断流重连、音频中断、拖动预览也需真机逐项确认。
- **Emby 外部阻塞**：原 HANDOFF §3.8 记录的 `/Videos/*/stream` 超时属服务器侧，客户端无法绕过。

## 数据与安全

- Emby token / 密码写入 Keychain；快照文件只保存脱敏后的站点信息。
- ATS 已放开任意 HTTP，仅适用于私有自用；不具备上架条件。
- 内置源在本机生成：`scripts/sync-builtin-sources.sh` 从 `../entry/rawfile` 合并 `BuiltinSources.json`；
  该文件已 gitignore，首次启动自动导入，旧“内置源”配置会原地升级。
- 备份文件默认不含 Emby 凭据；选「包含登录凭据」时会带明文账号密码，请勿外传。
- 广告过滤代理只绑定 `127.0.0.1`，不在局域网暴露端口。
- MobileVLCKit 以 LGPLv2.1 动态框架引入，许可证随包附于 `Resources/VLCKit-COPYING.txt`。
