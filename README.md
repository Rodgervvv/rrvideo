# RR影视

一个 **iOS 17+ / macOS 14+ 的跨平台 TVBox 播放器**，SwiftUI 原生实现。
导入你自己的 TVBox 订阅（JSON/XML、JS 源或 Emby），即可浏览、搜索、播放与投屏。

> 当前版本 **3.0.5**。**不内置片源**，需自备订阅；鸿蒙旧版已归档到 [`harmony-archive/`](harmony-archive/HANDOFF-总览.md)，不再维护。

---

## 目录

- [这个 App 能做什么](#这个-app-能做什么)
- [新手引导：从零到能播](#新手引导从零到能播)
- [界面与功能地图](#界面与功能地图)
- [找片源：怎么拿到一份配置](#找片源怎么拿到一份配置)
- [配置项说明](#配置项说明)
- [从源码构建](#从源码构建)
- [项目结构](#项目结构)
- [常见问题](#常见问题)
- [免责声明](#免责声明)

---

## 这个 App 能做什么

| 能力 | 说明 |
| --- | --- |
| **多源片源管理** | 一份配置里有多个采集站；可多仓合并、按网速与成功率自动排序、失效源自动降权 |
| **新版首页（海报墙）** | 豆瓣 + TMDB 双主源的 20+ 个推荐栏目（口碑榜 / 题材 / 年代 / 地区 / 当季新番…），按口味排序 |
| **经典首页** | 单源信息流 + 沉浸大图 Hero + 媒体类型入口，适合只想看一个源的时候 |
| **全源搜索** | 一个关键词在不同源上聚合去重；结果边走边出 |
| **详情与找片源** | 目录条目点开后会按可用源逐个搜索，够 2 个来源就停；半屏显示进度与候选 |
| **播放** | 两套内核：系统 AVPlayer 与 VLC（MKV / 特殊编码用 VLC）；续播、连播、倍速 |
| **投屏** | AirPlay 与 DLNA 双模式，手机可当遥控器 |
| **内容增强** | 豆瓣 / IMDb / 烂番茄 / Trakt 多平台评分；广告过滤；封面升清；简介机翻 |
| **数据管理** | 本地快照备份 / 导入、播放历史、收藏、想看清单 |

**它不是什么**：不上架、不做账号体系、不含任何片源。播放的是你自己配置的第三方采集站，
内容合规与可用性由你的配置决定。

---

## 新手引导：从零到能播

### 第 1 步：安装 App

App 不上架 App Store，需要用 **Xcode 编译并安装到你的 iPhone / iPad 真机**：

1. 打开 `ios/RRVideo.xcodeproj`（首次先按 [从源码构建](#从源码构建) 跑一次 `xcodegen generate`）；
2. Scheme 选 `RRVideo`，运行目标选你自己的 iPhone / iPad；
3. 在 Signing 里选择自己的 Apple ID / Team，点 **Run**；
4. 首次安装后若提示「未受信任的开发者」，到手机 **设置 → 通用 → VPN 与设备管理** 里信任即可。

macOS 版在 Xcode 里选 `RRVideoMac` 直接运行即可。

### 第 2 步：准备一份片源配置

TVBox 生态的配置是一个 URL，返回 JSON（或加密的 JSON）。**App 不内置任何片源**，
你需要自己找一份订阅地址。参考 [找片源](#找片源怎么拿到一份配置)。

### 第 3 步：导入配置

打开 App → 底部「我的」→ **片源与配置** → 右上角 **+** → 选择方式：

| 入口 | 什么时候用 |
| --- | --- |
| **添加配置源** | 粘贴订阅 URL（TVBox 配置地址） |
| **扫码添加** | 配置以二维码形式提供时 |
| **添加媒体服务器** | 自己的 Emby（地址 / 账号 / 密码） |
| **从内置源选择** | 仅当安装包里带了内置清单时出现；公开构建**没有**这一项 |

导入后 App 会拉取配置、枚举采集站、自动探测速度与可达性，排出默认源。

### 第 4 步：确认能播

1. 首页出现海报或片单 → 说明数据源工作正常；
2. 点任意一张海报 → 会进入「找片源」半屏，逐个源搜索；
3. 找到来源后点「播放」。第一次播放会请求画中画 / 本地网络权限，按需允许。

如果首页空白：多半是**还没有可用的片源**，或者当前位置网络访问不到采集站。
到「我的 → 片源与配置」里看每个源的健康状态（可用 / 较慢 / 疑似异常 / 已失效）。

### 第 5 步（可选）：打开新版首页

默认是经典首页（单源信息流）。到 **设置 → 内容与推荐 → 新版首页** 打开开关，
就会切换到豆瓣 + TMDB 双主源的海报墙。

TMDB 需要凭据（选填，不填也能用，只是少一个数据源）：
**设置 → 内容与推荐 → 数据源与凭据 → TMDB**，填入 v3 API Key **或** v4 读访问令牌（二选一），
点「验证」通过后保存即可。Trakt 的 Client ID 同理。

---

## 界面与功能地图

底部三个 Tab：

### 发现 / 首页

两种形态，由「新版首页」开关决定：

- **新版首页（海报墙）**：一条向下滚的长页。最上面是「编辑精选」与「为你推荐」，
  然后是 20 个不同角度的栏目（一周口碑榜、豆瓣 Top 250、剧集 / 电影 / 综艺 / 纪录片、
  喜剧 / 剧情 / 悬疑 / 科幻 / 动作、冷门佳片、治愈、九十年代、韩剧、国产剧、动画电影、
  TMDB 高分、IMDb 榜单、当季新番）。右上角两个按钮：✨ 口味设置、🔍 搜索。

  **所有节目都以中文片名和中文元信息展示**：豆瓣与 TMDB 本身就是中文；
  IMDb 榜单和 AniList 当季番先用 TMDB 反查 / 豆瓣检索换成中文条目，
  实在查不到才保留原文并标「译」。**同一部片只出现一次** ——
  跨数据源按 IMDb ID / 豆瓣条目 ID / 归一标题 + 年份去重，先到的栏目优先
  （《肖申克的救赎》会留在「一周口碑榜」，不会又在「剧情片」「九十年代」里再出现）。

  **「已看过」标记**：海报卡长按可选「标记已看过 / 取消已看过」，详情页播放键旁也有入口。
  一集或一部电影播放完成度超过 **95%** 会自动标记。标记过的节目**不再进入「为你推荐」**
  （首页其它榜单栏目仍保留它，那里是编辑榜单，不是推荐）；卡片左下角显示「看过」角标。
  标记按「归一标题 + 年份 + 内容形态」存，所以在片源里看完、回到首页同一部片也会亮起来，
  换源、换中英文写法都能对上；剧集按季区分（第 2 季不会被第 1 季的标记吞掉）。
- **经典首页**：当前片源的信息流 + 沉浸式大图推荐 + 媒体类型圆钮 + 海报网格。
  左上角胶囊可以切换片源。

### 搜索

顶部「全源搜索」输关键词即可。结果按片名聚合去重，每个条目下面列出命中它的源。
搜索过程中会边搜边显示。

### 我的

| 区块 | 作用 |
| --- | --- |
| 继续观看 / 历史 | 上次看到哪一集，点一下接着播 |
| 想看 / 收藏片单 | 海报墙模式下才有：目录条目「收藏到想看」、片单收藏 |
| 片源与配置 | 管理订阅、Emby、每个源的重命名 / 删除 / 恢复 |
| **设置** | 播放偏好、内容与推荐、片源并发、数据管理、诊断、关于 |

---

## 找片源：怎么拿到一份配置

App 本身不提供内容。你需要一份 **TVBox 配置地址**，常见来源：

- 别人分享的订阅链接（GitHub 上的 TVBox 配置仓库、论坛帖子里常见）；
- 自己搭的 CMS 采集站（`api.php/provide/vod/` 结尾的地址）；
- 自己的 Emby 服务器。

一份典型配置长这样：

```json
{
  "sites": [
    { "key": "example", "name": "示例源", "type": 1, "api": "https://example.com/api.php/provide/vod/", "searchable": 1 }
  ]
}
```

支持的源类型：

| 类型 | 说明 | 支持情况 |
| --- | --- | --- |
| `type 0` / `type 1` | 苹果 CMS 的 XML / JSON 接口 | ✅ 完整支持 |
| `type 3`（`api` 是 `.js`） | 需要 JS 蜘蛛引擎 | ✅ 内置 QuickJS 引擎 |
| `type 3`（`api` 是 `csp_XXX`） | 需要 Java 类（JAR/dex） | ❌ iOS 无法运行，会标为不可用 |
| Emby | 媒体服务器 | ✅ 单独入口添加 |

> 导入时 App 会自动识别源类型、过滤掉跑不了的源，并给出原因。

---

## 配置项说明

设置页（我的 → 设置）分几组，按需改：

### 播放偏好（右上角播放器面板内也有同样的开关）

| 项 | 默认 | 说明 |
| --- | --- | --- |
| 默认倍速 | 1.0 | 新开播放时的初始速度 |
| 进入详情自动播放 | 关 | 详情页打开即起播 |
| 自动连播 / 自动续播 | 开 | 下一集 / 上次进度 |
| 跳过广告 | 开 | 基于规则的片头广告过滤 |
| 保持常亮 | 开 | 播放时不息屏 |

### 内容与推荐

| 项 | 默认 | 说明 |
| --- | --- | --- |
| **新版首页** | 关 | 打开后使用豆瓣 + TMDB 海报墙；关闭则用经典首页 |
| 口味设置 | 空 | 内容形态 / 题材 / 年代 / 地区 / 不想看；影响「为你推荐」排序 |
| **数据源与凭据** | — | 集中管理 TMDB / Trakt 凭据、豆瓣 / IMDb / AniList 开关、翻译缓存 |

### 片源

| 项 | 默认 | 说明 |
| --- | --- | --- |
| 片源与配置 | — | 管理订阅与单个采集站 |
| **并发检索数** | 8 | 每一轮同时搜多少个源（2–16）；一轮没找够会自动开下一轮 |

### 数据与其它

| 项 | 说明 |
| --- | --- |
| 数据管理 | 备份 / 导入快照、清理缓存与历史 |
| 诊断 | 网络与源体检日志 |
| 关于 | 版本号、开源许可 |

---

## 从源码构建

> **两个平台，同一份源码。** 仓库现在产出 `RRVideo`（iOS）与 `RRVideoMac`（macOS）两个目标，
> 共用 `ios/RRVideo/` 下的全部代码；平台差异集中在 `ios/RRVideo/Platform/` 与 Mac 壳层
> （`ios/RRVideo/App/MacApp.swift`、`ios/RRVideo/UI/MacShell.swift`）。

### 环境

- macOS + Xcode 15 或更高（iOS 部署目标 17.0 / macOS 部署目标 14.0）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- Python 3（只有离线回归脚本用得到）

### 步骤

```bash
git clone <本仓库地址> && cd RRVideo/ios
./scripts/fetch-vlckit.sh        # iOS：MobileVLCKit（约 233MB，解压后 ~1GB）
./scripts/fetch-vlckit.sh --mac  # macOS：VLCKit（约 88MB）—— 只构建 Mac 时可以不跑
xcodegen generate                # 生成 RRVideo.xcodeproj（生成物，不要手改）
```

两个 VLC 二进制**不能互相替代**；任一没下载时工程仍能编译，只是对应平台的
VLC 内核退化为空实现（`canImport` 为假，AVPlayer 内核正常工作）。

### 用 Xcode 安装到手机

1. 用 Xcode 打开 `ios/RRVideo.xcodeproj`；
2. Target 选 `RRVideo` → Signing & Capabilities，选择你自己的 Team；
3. 顶部运行目标选择已连接的 iPhone / iPad，点 **Run**；
4. 首次安装后按手机提示信任开发者证书。

下面的命令行方式适合自动化；手动安装直接用 Xcode 更简单。

编译 iOS 并安装到你的 iPhone / iPad：

```bash
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev -allowProvisioningUpdates build
```

运行前在 Xcode 的 Signing 中选你自己的 Team（见下文），把 App 装到真机。

编译 macOS（本机直接运行）：

```bash
xcodebuild -project RRVideo.xcodeproj -scheme RRVideoMac \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath ./build/mac build
```

打包 macOS 版（Release → 签名 → 可选公证 → zip）：

```bash
bash scripts/build-mac.sh              # 本机自用（开发证书）
bash scripts/build-mac.sh --notarize   # 分发用（需要 Developer ID Application 证书）
```

`--notarize` 需要先存一次 notarytool 凭据：
`xcrun notarytool store-credentials rrvideo-notary --apple-id <ID> --team-id <TEAM> --password <专用密码>`。
仓库不保存任何凭据；没有 Developer ID 证书时脚本会明确报错并提示当前可用身份。

> 首次需要在 Xcode 里打开工程 → Target `RRVideo` / `RRVideoMac` → Signing → 选你自己的 Team，
> 或改 `project.yml` 里的 `DEVELOPMENT_TEAM`。仓库里的 Team ID 不是你的，签名会失败。
> 不签名本地自测可以加 `CODE_SIGNING_ALLOWED=NO`。

### 离线回归脚本

这些脚本在 Mac 上直接编译源码跑断言，无需真机：

```bash
for p in adfilter jse jspider series classtree ratings playback-recovery homehero; do
  bash scripts/$p-probe/run.sh || echo "FAILED: $p"
done
```

改动广告规则、配置解析、JS 引擎、标题归一、分类树之后务必重跑。

### 没有片源也想看看界面？

`ios/scripts/rrmock/server.py` 是一个本地假 CMS 源（含假海报与假分片）：

```bash
python3 scripts/rrmock/server.py      # 监听 127.0.0.1:8799
```

然后在 App 里添加配置源 `http://127.0.0.1:8799/api.php/provide/vod/`。

---

## 项目结构

```
RRVideo/
├── ios/                     两个平台的工程（SwiftUI）
│   ├── project.yml          XcodeGen 工程定义（RRVideo / RRVideoMac 双目标）
│   ├── RRVideo/
│   │   ├── App/             AppStore、路由、启动（iOS `RRVideoApp` / Mac `MacApp`）
│   │   ├── Core/            配置解析、取数、健康体检、缓存、评分
│   │   │   └── Discovery/  海报墙目录层（豆瓣 / TMDB / IMDb / AniList 合并）
│   │   ├── Playback/        AVPlayer / VLC 双内核、投屏、广告代理
│   │   ├── Platform/        ★ 平台抽象层（音频会话、图片、常亮、LAN 地址、窗口）
│   │   ├── UI/              各页面（含 PosterWall/ 新版首页、Mac 壳层 MacShell）
│   │   └── Resources/       Info.plist、Info-mac.plist、JS 运行时、图标
│   ├── scripts/             离线探针 + 本地假源 + VLCKit 下载脚本
│   └── HANDOFF.md           ★ iOS 侧完整交接文档（想看设计取舍就看它）
├── harmony-archive/         鸿蒙 ArkTS 版（2026-12-12 归档，只读，不参与构建）
└── docs/                    设计稿、截图、归档
    └── mac/                 macOS 移植方案（MD + 可视化 HTML）
```

**接手/深入之前先读 [`ios/HANDOFF.md`](ios/HANDOFF.md)**，
那里记录了每条不变量背后的踩坑过程（为什么这样写、改哪里会连环炸）。
macOS 侧的架构与决策见 [`docs/mac/MAC_PORT_PLAN.md`](docs/mac/MAC_PORT_PLAN.md)。

---

## 常见问题

**首页是空的，或者所有海报都是灰的？**
没有可用片源。到「我的 → 片源与配置」检查每个源的状态；如果全显示「已失效」，
换一个订阅地址或者到「诊断」里看网络。

**播放报「内核不可用」？**
VLC 内核没装进包。确认 `./scripts/fetch-vlckit.sh` 跑过且 `ios/Vendor/` 存在
（macOS 用 `--mac`），必要时重新 `xcodegen generate` 后编译。

**点了海报一直转圈 / 提示没有来源？**
「找片源」会按源质量逐个搜索，源少或都不可达时会搜完才告诉你。
可以到设置里把「并发检索数」调高，或者补充更多片源。

**新版首页里的 TMDB 栏目一直不出现？**
TMDB 凭据没配或网络访问不到 `api.themoviedb.org`。
「数据源与凭据」页会显示「已验证 / 无效 / 未验证（网络不可达）」。

**能不能不配置直接看？**
不能。这个仓库不附带任何片源或内含内容。

---

## 免责声明

- 本项目是个人学习与自用的 TVBox 客户端实现，**不提供任何影视内容**。
- 所有内容均来自用户自行配置的第三方采集站 / 媒体服务器，与其无任何关联。
- `type 3` JS 蜘蛛引擎与广告过滤仅用于解析用户自有配置，不针对任何特定网站。
- 请遵守你所在地区法律法规与内容来源站点的使用条款；由使用产生的责任由使用者自负。

---

## 许可证

第三方组件许可见 [`ios/RRVideo/Resources/VLCKit-COPYING.txt`](ios/RRVideo/Resources/VLCKit-COPYING.txt)
（VLCKit / VideoLAN，LGPL）与 `ios/ThirdParty/quickjs`（MIT）。
本项目自身代码未声明开源许可证。
