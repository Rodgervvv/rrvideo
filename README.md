# RR影视（原 TVBoxHarmony）· HarmonyOS + iOS 双平台

> **2026-11-02 改名**：应用显示名 `TV Box` → **RR影视**，`bundleName` → **`com.rodger.rrvideo`**，工程目录 `TVBoxHarmony` → **`RRVideo`**（中文目录名会被 hvigor 直接拒绝：00306003 Invalid project path）。
> 改 `bundleName` 等于一个全新应用：原调试证书的 profile 绑的是旧 bundleName，**必须重新自动签名**（DevEco → File > Project Structure > Signing Configs → 勾选 Automatically generate signature → 登录华为账号 → Apply）。该签名已于 **2026-11-02 晚重新配置完成**：`build-profile.json5` 的 `signingConfigs` 启用，默认产出 `entry-default-signed.hap`（约 7.8MB）可直接装机；★该文件的本机签名配置改动**有意不入库**（含本机材料路径与 DevEco 加密口令），详见 `harmony/HANDOFF.md` §0.4 / §9。代码内部标识（`tvbox_prefs` / `TvBoxConfig` / Emby 设备 ID 兜底值）**有意保持不变**。

> ## 📖 先读 **[《交接总览》](HANDOFF-总览.md)** —— 一页纸看清全项目：这是什么 / 现在到哪一步 / 怎么跑起来 / 还剩什么。**不知道从哪开始就从这里开始。**
>
> 之后按平台跳转，这两份是各自的唯一权威：
> - 鸿蒙侧（ArkTS）→ **[`harmony/HANDOFF.md`](harmony/HANDOFF.md)**（约 730 行）
> - iOS 侧（SwiftUI）→ **[`ios/HANDOFF.md`](ios/HANDOFF.md)**（约 1660 行）
>
> 本文只作为入口页，**不再维护功能描述**（早期版本已多处滞后，例如 type3 JS 蜘蛛引擎、Emby 媒体服务器、导航改版、沉浸式首页等新能力）。

## 这是什么

**[scovis/TVBox](https://github.com/scovis/TVBox) 配置源仓库的两个平台原生客户端**，不依赖任何 Android 代码，
从零实现 TVBox 核心协议：加载 TVBox 配置源 → 抓取影片数据 → 播放 / 投屏。

| 平台 | 目录 | 技术栈 | 交接文档 |
|---|---|---|---|
| HarmonyOS | `entry/`（工程根） | ArkTS / ArkUI Stage，API 26 | [`harmony/HANDOFF.md`](harmony/HANDOFF.md) |
| iOS | `ios/` | SwiftUI + UIKit，iOS 17+ | [`ios/HANDOFF.md`](ios/HANDOFF.md) |

两者是**独立工程**，互不影响。`bundleName` 都是 `com.rodger.rrvideo`，但是两个平台各自的独立应用。

**项目定位 = 技术资产 / 作品集母体，不作上架主体**（影视聚合形态与合规上架互斥，详见[HANDOFF §0.2](harmony/HANDOFF.md)）。

## 快速开始

**鸿蒙**（已定格，改前先读 `harmony/HANDOFF.md`）：

```bash
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap
# 产物：entry/build/default/outputs/default/entry-default-signed.hap
```
★ 必须**非沙箱**运行；★ **不要加 `--no-daemon`**（增量 1.5~1.8s vs 32s+，见HANDOFF §1.6）。

**iOS**（当前主力）：

```bash
cd ios
./scripts/fetch-vlckit.sh              # VLCKit 233MB → 解压 1GB（唯一不在库的大件）
bash scripts/sync-builtin-sources.sh   # 从 ../entry/rawfile 合并私有内置源
xcodegen generate
xcodebuild -project RRVideo.xcodeproj -scheme RRVideo -configuration Debug \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath ./build/dev -allowProvisioningUpdates build
```
详见 [`ios/HANDOFF.md`](ios/HANDOFF.md) §1。

## 目录速览

| 位置 | 说明 |
|---|---|
| `HANDOFF-总览.md` | ★**先读这个**：一页纸看清全项目 |
| `harmony/HANDOFF.md` | ★ 鸿蒙侧唯一权威文档 |
| `harmony/docs/` `harmony/tools/` `harmony/scripts/` | 鸿蒙专属调研文档、离线测试台、构建脚本 |
| `ios/HANDOFF.md` | ★ iOS 侧唯一权威文档 |
| `entry/src/main/ets/` | 鸿蒙源码（`pages/` 页面、`api/` 各源协议、`spider/` QuickJS 蜘蛛、`cast/` DLNA 投屏） |
| `entry/src/main/cpp/` | QuickJS 原生引擎 + napi 桥 |
| `entry/src/main/resources/rawfile/` | 内置源配置（`config.json` / `merged.json` / `repo.json`）与 JS 蜘蛛运行时 |
| `ios/RRVideo/` | iOS 源码（`App` / `Core` / `Playback` / `UI` / `Resources`） |
| `ios/scripts/` | 7 个离线探针 + `rrmock` 本地假源 + VLCKit 下载脚本 |
| `docs/screenshots/ios/` | 截图基线（8 张，假源拍摄，可公开） |
| `docs/archive/` | 只读归档（历史规划文档与旧版交接文档，**不要再参考**） |
| `docs/ios/` `docs/brand/` | iOS 专属文档（移植方案、搜索解析）、品牌标识探索 |
| `scripts/clean.sh` | ★跨平台清理（`soft` / `deep`，鸿蒙与 iOS 的构建产物一起管） |
| `.workbuddy/memory/` | Agent 侧长期记忆（人类请看 HANDOFF） |

## 不要放进工程根目录的东西

`R18.json` / `yw_clean.json`（合规红线资产，已移出到工程外 `../TVBox_offline_assets/`）、构建产物与 IDE 缓存（见 `.gitignore`）。
