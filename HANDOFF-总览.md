# RR影视 · 项目交接总览（2026-11-26 收整版）

> **这份文档是「一页纸看清全项目」的入口。** 它不重复技术细节，只回答四个问题：
> 这是什么 / 现在到哪一步 / 怎么跑起来 / 还剩什么。
>
> 深水区分别在这两份，**按需跳转，不要只看本文档就动手改代码**：
> - 鸿蒙侧（ArkTS）→ [`HANDOFF.md`](HANDOFF.md)（1544 行，唯一权威）
> - iOS 侧（SwiftUI）→ [`ios/HANDOFF.md`](ios/HANDOFF.md)（1052 行，唯一权威）
>
> 最后收整：**2026-11-26**。本次只做收整（清理 + 文档校正 + 补一个交接坑），**没有改功能代码**。

---

## 1. 这是什么

同一个产品的**两个平台原生客户端**，共享同一套「配置源 → 抓取 → 播放」协议：

| 平台 | 目录 | 技术栈 | 代码规模 | 状态 |
|---|---|---|---|---|
| HarmonyOS | `entry/`（工程根） | ArkTS / ArkUI Stage，API 26 | 89 个 `.ets` / 33.7k 行 | **按需求已做完**，停在「待真机验收」 |
| iOS | `ios/` | SwiftUI + UIKit，iOS 17+ | 53 个 `.swift` / 15.8k 行 | **主力在推**，模拟器全绿，真机基础验证 |

两侧是**独立工程**，互相不影响（iOS 改动不碰 `entry/`，反之亦然）。
`bundleName` 都是 `com.rodger.rrvideo`，但那是两个平台各自的独立应用，**不是同一个安装包**。

**项目定位 = 技术资产 / 作品集母体，不作上架主体。**
影视聚合形态与合规上架互斥（依据见根 `HANDOFF.md` §0.2，含判例与资质分析），别投入"上架"方向。

### 公开物红线（★对外展示/开源前必读）

绝不可携带：`R18.json`、`yw_clean.json`、内置源配置（`config.json` / `merged.json` / `repo.json` / `js/`）、
任何站点适配代码、去广告逻辑、域名清单。
对外命名禁用：**TVBox、聚合、爬虫、解析、去广告**。
截图基线只用 `ios/scripts/rrmock`（本地假源）拍，不用真实源。

---

## 2. 现在到哪一步（2026-11-26 收整时快照）

### 2.1 已经能跑通的

**iOS 侧**（模拟器 iPhone 18 Pro Max / iOS 27.2 实测）：

```text
5 条 XCUITest 全绿（约 4 分钟）：
  testHomeFlow / testHeroSwipe / testSearchStreaming
  testSearchKeyboardFollowsFocus / testSettingsAndSources
7 个离线回归脚本全绿（macOS 直跑，不需要模拟器）：
  adfilter / jse / spider-config / jsspider / series / classtree / ratings
真机：iPhone 15 Pro Max 已签名安装成功（devicectl → App installed）
```

覆盖链路：首页 Hero 轮播 → 分类二级页（内联筛选器）→ 详情（四平台评分）→ 起播（默认横屏）→
横竖屏切换 → 播放设置面板 → 搜索流式上屏 → 我的/设置/源管理。

**鸿蒙侧**：功能全部落地并编译通过、装机过，**只差真机逐项验收**（清单见根 `HANDOFF.md` §7.0）。

### 2.2 明确还没验的（真机专属）

这些**代码都写好了**，但模拟器物理上验不了，别误判成"没做"：

| 项 | 为什么只能真机 |
|---|---|
| 系统画中画（PiP）悬浮窗 | 模拟器 `isPictureInPictureSupported()` **恒为 false**（实测） |
| VLC 解码（MKV/HEVC/DTS） | 模拟器只画右上角一小块，是 VLC 渲染限制 |
| 广告代理是否被 AVPlayer 接受 | 回环地址 + 媒体扩展名，模拟器网络栈不可信 |
| AirPlay | 需要真实 Apple TV / 支持 AirPlay 的电视 |
| 后台/锁屏播控、长时耗电与内存 | 模拟器无真实功耗模型 |
| 本地网络权限弹窗 | 只能真机触发 |

### 2.3 明确不做的

XBPQ（`csp_*` Java 源）、DLNA（改 AirPlay）、搜索历史、投屏电视音量、自动跳片头（仅中插广告）、
弹幕、安卓端。理由写在两份 HANDOFF 的「决策记录」与「已否决」表里，**别再提**。

---

## 3. 怎么跑起来

### 3.1 iOS（当前主力）

```bash
cd ios
./scripts/fetch-vlckit.sh              # VLCKit 233MB → 解压 1GB（唯一不在库的大件）
bash scripts/sync-builtin-sources.sh   # 从 ../entry/rawfile 合并私有内置源
xcodegen generate                      # .xcodeproj 是生成物，不要手改

# 真机构建 + 装机
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo -configuration Debug \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> \
  build/dev/Build/Products/Debug-iphoneos/RRVideo.app
```

★三种构建用三个独立 `derivedDataPath`：`build/dev`（真机）/ `build/sim`（模拟器测试）。
★**`ios/Tests/` 不能空**：它是 `project.yml` 里单元测试 target 的 sources 路径，
git 不跟踪空目录 → 目录空掉后 `xcodegen generate` 直接报
`Target "RRVideoTests" has a missing source directory`。
现在由 `Tests/PlaceholderTests.swift` 占位（本次收整新补，此前新人 clone 后第一次生成工程就失败）。

### 3.2 鸿蒙（已定格，改前先读根 HANDOFF）

```bash
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap
# 产物：entry/build/default/outputs/default/entry-default-signed.hap
```

★必须**非沙箱**；★**永不加 `--no-daemon`**（增量 1.5s vs 32s+）。

### 3.3 跑验收

```bash
# iOS 八个离线探针（无需模拟器/真机，改广告/爬虫/分类/评分/恢复流程后必跑）
cd ios && for p in adfilter jse spider-config jsspider series classtree ratings playback-recovery; do
  bash scripts/$p-probe/run.sh || echo "FAILED: $p"; done

# iOS UI 回归（模拟器，5 条约 4 分钟）
xcodebuild test -project RRVideo.xcodeproj -scheme RRVideo \
  -destination 'id=<SIM-UDID>' -derivedDataPath build/sim \
  -resultBundlePath /tmp/rr.xcresult -only-testing:RRVideoUITests/HomeFlowUITests
xcrun xcresulttool export attachments --path /tmp/rr.xcresult --output-path /tmp/shots
```

---

## 4. 目录地图（只列需要知道的）

```text
RRVideo/
├── HANDOFF.md              ★鸿蒙侧权威交接文档（1544 行）
├── HANDOFF-总览.md          ★本文（一页纸入口）
├── README.md               入口页（鸿蒙视角，指向 HANDOFF）
├── entry/                  鸿蒙工程：ets 源码 / cpp(QuickJS) / rawfile 内置源
├── ios/                    iOS 工程（独立，有自己的 HANDOFF/README/project.yml）
│   ├── HANDOFF.md          ★iOS 侧权威交接文档（1052 行）
│   ├── RRVideo/            App 源码：App / Core / Playback / UI / Resources
│   ├── ThirdParty/quickjs/ QuickJS 源码（有意入库，MIT，否则构建不可复现）
│   ├── Tests/              单元测试（★不能空，见 §3.1）
│   ├── UITests/            XCUITest：5 条用例，唯一能自动点 App 的路子
│   └── scripts/            7 个离线探针 + rrmock 本地假源 + VLCKit 下载脚本
├── docs/
│   ├── screenshots/ios/    8 张截图基线（2026-11-26 部分重刷）
│   ├── IOS_PORT_PLAN.md    iOS 移植方案书（「为什么这么设计」）
│   └── 附录/               历史调研（DoH / 代码审计 / 文档核对）
├── archive/                只读归档（旧规划与 v2.1 交接文档，**不要再参考**）
├── tools/                  离线测试台 / 源维护 / 图标生成
├── brand/logo/             品牌标识探索（SVG 源 + 各尺寸 PNG 渲染）
├── scripts/                build.sh / clean.sh / genicon.py
└── .workbuddy/memory/      Agent 长期记忆（人类请看 HANDOFF）
```

---

## 5. 本次收整做了什么（2026-11-26）

### 5.1 清理（工程 3.5G → 2.6G）

| 删除 | 体积 | 理由 |
|---|---:|---|
| `ios/build/Build` | 707M | 11-25 的旧 derivedData，与 `build/dev` 完全重复 |
| `ios/build/{Index,ModuleCache,SDKExplicitPrecompiledModules,...}.noindex` | 230M | 旧 `./build` 路径下的索引/模块缓存残留 |
| `ios/build/**/swbuild.tmp.*` | — | 编译器中断留下的临时目录 |
| `.DS_Store` | 6K | Finder 元数据 |
| `/tmp/rr*.xcresult`（16 个） | 350M | 工程外测试包，可随时重跑生成 |

**保留**（都是有用的）：
`ios/build/dev` 837M（真机构建增量缓存，已装机的产物在这）、`ios/build/sim` 876M（跑 UITest 必需）、
`ios/Vendor` 975M（VLCKit，构建必需且要外网下载）、`ios/scripts/rrmock/{posters,media}` 2.1M（假源测试数据）。

> 日常清理用 `scripts/clean.sh soft`（只清日志/DS_Store，不动增量缓存）；
> 交接/打包用 `scripts/clean.sh deep`（连 `entry/build` 一起清，下次全量构建约 26s）。

### 5.2 修的交接坑

1. **`ios/Tests/` 空目录导致新人构建失败** —— 补 `Tests/PlaceholderTests.swift`（真用例，target 可编译已验证）。
2. **截图基线失效** —— 旧的 `02-media-kind-picker`（弹出式媒体类型选择面板）/ `03-kind-action`
   对应界面**已不存在**（分类已改成二级页）。换成假源重拍的 `02-category` / `03-category-filtered`；
   另加 `05b-player-panel`（播放设置面板）。
3. **文档里的过时事实**：
   - 远端仓库 `studyguy/rrvideo` → 实际 **`Rodgervvv/rrvideo`**；
   - 代理端口 `7897` → 实际 **`7890`**（且已写进仓库级 git config，无需手动加环境变量）；
   - `ios/HANDOFF.md` 说「`ios/` 整个目录未跟踪，先提交进 git」→ 早已入库（`26c0c9b`）；
   - iOS 代码规模 40 文件/12.1k 行 → 实际 **53 文件/15.8k 行**；
   - 「工程未入库」从「已知风险 #1」里移除（已解除）。

### 5.3 没动的

- **没改任何功能代码**（唯一新增文件是 `Tests/PlaceholderTests.swift`，只为补 target）。
- **`build-profile.json5` 仍未入库**（含本机签名口令与绝对路径，这是既有约定，别改）。
- `archive/`（360K，已入库的历史归档）保留 —— 它明确标注「只读、不要再参考」，删掉反而丢掉历史。

---

## 6. 还剩什么（按优先级）

### P0 · 阻塞认知的（做完才知道东西真的能用）

1. **真机跑一遍播放**：本地网络权限 → 添加真实源 → 播出画面 → 看广告是否被代理剔除。
2. **真机验 PiP**：点右上画中画图标，退到后台看悬浮窗是否继续播；按「返回 App」能否拉回全屏。
3. **真机验 VLC**：找一个 MKV/HEVC/DTS 源，确认能解。

### P1 · 功能欠账

| 项 | 落点 |
|---|---|
| type3 真实源验收 | 代码已完接（五入口 + `parses`），只有本地夹具证据；找一条真实 JS 源跑 |
| 拼音搜索 | `ios/RRVideo/UI/SearchView.swift` |
| 无障碍走查 | 全站 `accessibilityLabel`，重点 Hero / 播放器 / 海报网格 |
| 鸿蒙侧 §7.0 那批真机验收 | 根 `HANDOFF.md` §7.0，设备插回即可闭环 |

### P2 · 保洁

- `01-home` 截图仍是旧构图（Hero 已压到 1.22×/530），下次用假源重拍。
- `UI/MineView.swift` 820+ 行塞了 6 个页面，**要拆但别和功能改动同批做**。

---

## 7. 三条最容易踩的坑（给接手的人）

1. **`hdc install` / `devicectl install` 失败不一定看退出码**。
   `hdc install` 失败时 exit code 仍是 0，要按输出里的 `install bundle successfully` 判；
   `devicectl` 装机成功但设备锁屏时，`process launch` 会报 `Locked` —— 那是设备状态，不是签名问题。

2. **`ios/build` 别整个删**。它是增量编译的命脉（删了下次全量 3–5 分钟）。
   要清就按 §5.1 的清单清，或直接跑 `scripts/clean.sh soft`。

3. **方向锁 / PiP / 安全区那三个坑都写在 `ios/HANDOFF.md` §5.23**。
   它们各自连错过三轮才定位（方向锁要刷到最顶层已呈现 VC、PiP 只吃 AVPlayerLayer、
   安全区必须状态化）。**改播放器前先读那一节**，别重新踩。
