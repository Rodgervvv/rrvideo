<div align="right">

<a href="README.en.md">English</a> · <strong>简体中文</strong>

</div>

<div align="center">

<img src="docs/readme/logo.png" width="104" height="104" alt="RR影视 App 图标">

# RR影视

**Your sources. Your library. A native player for iPhone.**

一个用 SwiftUI 写的 iPhone 原生播放器：接入自己的 TVBox 配置或 Emby，
把多源目录、找源、播放和投屏串成一套完整流程。

[![iOS 15+](https://img.shields.io/badge/iOS-15%2B-FF6A00?style=flat-square&logo=apple&logoColor=white)](https://developer.apple.com/ios/)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-FF6A00?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![Version](https://img.shields.io/badge/v3.2.1-build%2018-FF6A00?style=flat-square)](ios/RRVideo/Resources/Info.plist)
[![Portfolio project](https://img.shields.io/badge/Portfolio%20project-1F6FEB?style=flat-square)](#项目定位)
[![Built-in sources](https://img.shields.io/badge/built--in%20sources-0-2EA043?style=flat-square)](#支持的配置)
[![License](https://img.shields.io/badge/license-MIT-3DA639?style=flat-square)](LICENSE)
[![Downloads](https://img.shields.io/github/downloads/Rodgervvv/rrvideo/total?style=flat-square&label=downloads)](https://github.com/Rodgervvv/rrvideo/releases)

**不内置片源 · 不上架 App Store · 下载无签名 IPA 自行签名，或从源码构建**

[三步开始](#三步开始) · [功能](#功能亮点) · [支持的配置](#支持的配置) · [开发者](#开发者) · [FAQ](#常见问题)

</div>

![RR影视界面示意：海报墙、详情与找源、原生播放器](docs/readme/showcase.jpg)

> 以上为**界面示意**，展示当前产品的信息层级和交互形态；海报与剧照来自 TMDB，仅用于演示，**不代表 App 内置这些影片或片源**。

## 项目定位

RR影视是一个**作品集项目**：把分散在多个采集站里的内容，整理成一套可浏览、可检索、
可播放的 iPhone 体验。它不做账号体系，也不替你提供内容：片源、播放线路与观看记录都在你的设备和你自己的配置里。

| 两套播放内核 | 一份配置聚合多源 | 零账号、零内置内容 |
| :---: | :---: | :---: |
| 系统 AVPlayer 优先，MKV 等特殊编码交给 VLC | TVBox 订阅里的采集站可合并、排序、体检和换源 | 配置保存在本机，不上传服务器 |

## 功能亮点

- **海报墙与经典首页** — 默认开启新版首页，顶部以「编辑精选」「为你推荐」组织推荐内容。可在设置切换经典单源首页。
- **多源聚合与健康排序** — 一份 TVBox 配置可以带多个采集站；导入时解析、测速，失效源自动降权，播放失败时按健康度换源。
- **全源搜索与详情找源** — 首页右上角搜索会跨源聚合结果；点开影片后详情页自动寻找可播放线路，也可以手动选源。
- **原生播放与投屏** — AVPlayer / VLC 双内核，支持续播、自动连播、倍速；AirPlay 与 DLNA 两种投屏方式，手机可以当遥控器。
- **本地优先的数据** — 收藏、观看历史、想看清单、已看标记、备份和导入都在本机完成，不需要注册账号。
- **内容增强（可选）** — 豆瓣、IMDb、烂番茄、Trakt 评分，封面升清、简介翻译和广告过滤；不配置也不影响接入片源。

### 两种首页，先知道哪个是默认

| 模式 | 入口 | 适合谁 |
| --- | --- | --- |
| **新版海报墙（默认）** | 添加片源后直接看到 | 从自己的片库播放，也能逛榜单和发现作品 |
| **经典首页** | 设置 → 内容与推荐 → 关闭「新版首页」 | 只看当前片源的单源信息流 |

海报墙的编辑栏目由 `HomeCatalog` 编排，当前包括一周口碑榜、正在热映、年度 / 近期高分、
剧集与综艺推荐、IMDb 热门、TMDB 趋势、当季新番、豆瓣 Top 250 等；具体行数会随数据源开关和可用内容变化。

## 三步开始

### 1 · 选择安装方式

**方式 A：下载无签名 IPA（无需重新构建）**

前往 [Releases](https://github.com/Rodgervvv/rrvideo/releases/latest) 下载 `RRVideo-<版本>-unsigned.ipa`。
它由对应版本的发布源码构建，包含完整 App，但**不携带代码签名或描述文件**。
请使用自己的 Apple 开发者证书和设备 UDID 对应的描述文件，通过支持重签 IPA 的工具完成签名，
再安装到 iOS 15+ 的 iPhone。免费个人签名通常只有 7 天有效期，到期后重新签名同一份 IPA 即可。

**方式 B：从源码构建**

需要 **macOS + Xcode 15 或更高版本**、[XcodeGen](https://github.com/yonaskolb/XcodeGen) 和 Python 3。
工程面向 **iOS 15+、仅 iPhone**，不能直接在 App Store 下载。

```bash
git clone https://github.com/Rodgervvv/rrvideo.git
cd rrvideo/ios
brew install xcodegen
bash scripts/fetch-vlckit.sh   # 可选，但 MKV / 特殊编码播放需要
xcodegen generate
open RRVideo.xcodeproj
```

在 Xcode 中选择 `RRVideo` scheme 和你自己的 iPhone，在 **Signing & Capabilities** 里选个人 Team，
然后 **Run**。首次安装若提示“未受信任的开发者”，到 iPhone 的
**设置 → 通用 → VPN 与设备管理** 中信任证书即可。

> `fetch-vlckit.sh` 会下载约 233 MB 的 VLCKit，解压后占用更大空间；没有它也能构建，
> AVPlayer 可用，但 VLC 内核会退化为空实现。

### 2 · 接入你自己的片源

复制你的 TVBox 配置链接，打开 App，依次点 **添加片源 → 粘贴**（系统粘贴按钮）。
点「粘贴」后会自动连接，成功即进入首页；失败会保留链接，可以直接重试或修改。

你也可以手动输入链接、扫码，或在 **其他方式** 中接入 CMS、Emby 或恢复备份。
之后可以在 **设置 → 片源与配置** 中继续添加和管理。配置和 Emby 凭据仅保存在本机。

### 3 · 找到线路并开始播放

从首页点一张海报进入**详情页**，App 会在详情页内按源搜索可播放线路；找到足够的来源后显示播放按钮。
也可以点详情页右上角的 **更多**，在菜单里打开手动选源，自己挑选线路。

播放时：

- 首次播放可能请求**画中画**和**本地网络**权限，用于投屏或访问局域网片源；
- 右上角可以打开**播放设置**（选集、画幅、定时关闭等）和**倍速**；
- 点**投屏**按钮可使用 AirPlay 或 DLNA，把内容送到电视 / 盒子。

> 如果首页空白，先看 **设置 → 片源与配置** 里的源健康状态；没有可用源时，App 不会凭空显示内容。

## 支持的配置

| 配置 / 源类型 | 支持情况 | 说明 |
| --- | --- | --- |
| TVBox `type 0` / `type 1` | ✅ | 苹果 CMS 的 XML / JSON 接口 |
| TVBox `type 3`，`.js` 驱动 | ✅ | 内置 QuickJS，执行宿主提供的 JS 蜘蛛 |
| TVBox `type 3`，`csp_*` 驱动 | ❌ | 依赖 Java JAR / dex，iOS 端无法运行，会标记为不可用 |
| Emby 媒体服务器 | ✅ | 在「片源与配置」中单独登录添加 |
| TVBox / 配置的 Base64、AES 加密格式 | ✅ | 导入时解析；具体可用性取决于配置本身 |

RR影视**不附带任何片源清单，也不推荐具体订阅地址**。请自行确认配置来源的合法性与使用条款；
第三方采集站的可用性、内容合规性和访问速度都由该站点或配置提供者决定。

## 开发者

<details>
<summary><strong>展开：完整构建、签名与测试命令</strong></summary>

### 命令行构建

仓库使用 XcodeGen 生成工程。`RRVideo.xcodeproj` 是可再生产物，修改工程配置请改 `ios/project.yml`。
以下命令都在仓库根目录执行；也可以从 `ios/` 目录进入后省略开头的 `cd ios`。

```bash
cd ios
bash scripts/fetch-vlckit.sh
xcodegen generate
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev -allowProvisioningUpdates build
```

> 仓库里的 `DEVELOPMENT_TEAM` 不是你的签名团队。应在 Xcode 的 Signing 中选择自己的 Team，
> 或修改 `ios/project.yml` 里的 `DEVELOPMENT_TEAM`。只想验证编译时，可加 `CODE_SIGNING_ALLOWED=NO`。

### 16 个离线探针

这些 Swift / C 探针直接编译源码并跑断言，不需要真机或模拟器。每个探针的退出码都会被收集：

```bash
cd ios
failed=0
for probe in scripts/*-probe; do
  echo "==> $probe"
  if ! bash "$probe/run.sh"; then
    echo "FAILED: $probe" >&2
    failed=1
  fi
done
exit "$failed"
```

改动广告规则、配置解析、JS 引擎、标题归一、分类树、播放恢复或主线程 IPC 后，请重跑相关探针。

### Xcode 测试

单元测试位于 `ios/Tests/`，XCUITest 位于 `ios/UITests/`。在 Xcode 中选择测试 target 运行，
或使用 `xcodebuild test`。UI 测试依赖离线启动参数（如 `-offlinePosterWall`、`-offlineClassic`），
确保模拟器或真机可用后再跑。

### 没有片源时看界面

`ios/scripts/rrmock/` 提供一个本地假 CMS 源，包含假海报和 HLS 分片：

```bash
cd ios
bash scripts/rrmock/prepare_assets.sh   # 生成假海报与 24 秒 HLS；需要 ffmpeg
python3 scripts/rrmock/server.py        # 监听 127.0.0.1:8799
```

然后在 **片源与配置 → 添加片源 → CMS 接口** 中填：

```text
http://127.0.0.1:8799/api.php/provide/vod/
```

### 项目结构

```text
RRVideo/
├── ios/                        当前维护的 iOS SwiftUI 工程
│   ├── project.yml             XcodeGen 工程定义
│   ├── RRVideo/
│   │   ├── App/                AppStore、路由、启动
│   │   ├── Core/               配置解析、取数、健康检查、缓存、评分
│   │   │   └── Discovery/      海报墙目录层（豆瓣 / TMDB / IMDb / AniList 合并）
│   │   ├── Playback/           AVPlayer / VLC 双内核、投屏、广告代理
│   │   ├── UI/                 各页面（含 PosterWall/ 新版首页）
│   │   └── Resources/          Info.plist、JS 运行时、图标
│   ├── Tests/                  单元测试
│   ├── UITests/                XCUITest
│   └── scripts/                离线探针、本地假源、VLCKit 下载脚本
├── harmony-archive/            鸿蒙 ArkTS 旧版（只读归档，不参与构建）
└── docs/                       设计稿、截图、品牌素材
```

</details>

## 常见问题

<details>
<summary><strong>首页是空的，或者所有海报都是灰的？</strong></summary>

通常是没有可用片源，或当前网络访问不到采集站。到 **设置 → 片源与配置** 查看每个源的健康状态；
如果都显示失效，可以 **诊断日志** 里查看请求错误，或换一份自己的配置。

</details>

<details>
<summary><strong>播放时报「内核不可用」？</strong></summary>

VLC 内核没有装进 App。确认 `cd ios && bash scripts/fetch-vlckit.sh` 跑过、`ios/Vendor/MobileVLCKit-binary` 存在，
然后重新 `xcodegen generate` 并编译。只使用 AVPlayer 时，普通格式仍可播放。

</details>

<details>
<summary><strong>点了海报一直转圈，或提示没有来源？</strong></summary>

详情页会在后台按源搜索，源少或都不可达时会搜完才给结论。可以在 **设置 → 片源 → 并发检索数** 调高并发，
或补上更多健康片源；也可以从详情页的 **更多 → 手动选源** 里挑选。

</details>

<details>
<summary><strong>新版首页的 TMDB / IMDb 栏目不出现？</strong></summary>

这些栏目依赖可选数据源。到 **设置 → 内容与推荐 → 数据源与凭据** 检查 TMDB / Trakt 凭据和开关；
TMDB 需要 v3 API Key 或 v4 读访问令牌。没有凭据时，豆瓣栏目仍可用，只是少了对应行。

</details>

<details>
<summary><strong>能不能不配置直接看？</strong></summary>

不能。这个仓库不附带内容、片源或订阅地址；App 只负责解析你提供的配置并播放其中的内容。

</details>

## 隐私与边界

- **本地优先**：配置、收藏、历史、续播位置和设置保存在设备上；Emby / TMDB 等凭据存入本机 Keychain。
- **无账号体系**：RR影视不提供注册、登录或云端同步服务，也不运营任何内容平台。
- **不内置片源**：所有影视内容来自用户自行配置的第三方采集站或 Emby 服务器，与这些服务没有官方关联。
- **合规使用**：请遵守所在地区法律法规和内容来源的使用条款；由配置和使用产生的责任由使用者承担。

## 第三方组件与素材

VLCKit / VideoLAN 的许可见 [`VLCKit-COPYING.txt`](ios/RRVideo/Resources/VLCKit-COPYING.txt)（LGPL）；
QuickJS 位于 `ios/ThirdParty/quickjs`，许可见 [`LICENSE`](ios/ThirdParty/quickjs/LICENSE)（MIT）。

`ios/RRVideo/Resources/js/` 下的兼容脚本来自不同的上游项目或构建流程，
包括 CryptoJS（部分算法保留了 BSD 风格声明）和 Cheerio 等组件；其版权与许可归原作者，
修改、提取或再分发前请核验对应上游项目的许可。

README 主视觉使用 TMDB 的影视海报与剧照作为界面演示素材，相关作品与图片版权归原权利人；
本项目与 TMDB、豆瓣、IMDb、AniList、Trakt 或任何影视平台无官方关联。
如需重新生成主视觉，可运行：

```bash
bash docs/readme/generate.sh
```

## 许可证

RR影视的原创源代码、构建配置与文档采用 [MIT License](LICENSE)（SPDX: `MIT`），
Copyright (c) 2026 Rodger。你可以自由使用、修改、分发和再发布，
只需保留版权与许可声明。

该许可**不覆盖**仓库内的第三方组件和演示素材，包括 QuickJS、VLCKit / VideoLAN、
`ios/RRVideo/Resources/js/` 下的兼容脚本，以及 README 中来自 TMDB 的海报与剧照；
这些内容继续适用各自的权利声明与许可。

鸿蒙旧版已归档在 [`harmony-archive/`](harmony-archive/HANDOFF-总览.md)，不再维护。
