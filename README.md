# RR影视（原 TVBoxHarmony）· HarmonyOS / OpenHarmony 版

> **2026-11-02 改名**：应用显示名 `TV Box` → **RR影视**，`bundleName` → **`com.rodger.rrvideo`**，工程目录 `TVBoxHarmony` → **`RRVideo`**（中文目录名会被 hvigor 直接拒绝：00306003 Invalid project path）。
> 改 `bundleName` 等于一个全新应用：原调试证书的 profile 绑的是旧 bundleName，**必须重新自动签名**（DevEco → File > Project Structure > Signing Configs → 勾选 Automatically generate signature → 登录华为账号 → Apply）。该签名已于 **2026-11-02 晚重新配置完成**：`build-profile.json5` 的 `signingConfigs` 启用，默认产出 `entry-default-signed.hap`（约 7.8MB）可直接装机；★该文件的本机签名配置改动**有意不入库**（含本机材料路径与 DevEco 加密口令），详见 `HANDOFF.md` §0.4 / §9。代码内部标识（`tvbox_prefs` / `TvBoxConfig` / Emby 设备 ID 兜底值）**有意保持不变**。

> ## 📖 唯一权威文档：**[《HANDOFF.md》](HANDOFF.md)**
> 构建命令、架构地图、核心机制、**踩坑清单**、交互规范定稿、待办清单、合规红线、工程整洁与构建效率约定，全部以该文档为准。
> 本文只作为"入口页"，**不再维护功能描述**（早期版本已多处滞后，例如 type3 JS 蜘蛛引擎、Emby 媒体服务器、导航改版、沉浸式首页等新能力）。

## 这是什么

[scovis/TVBox](https://github.com/scovis/TVBox) 配置源仓库的**鸿蒙原生客户端**（ArkTS / ArkUI Stage 模型），不依赖任何 Android 代码，从零实现 TVBox 核心协议：加载 TVBox 配置源 → 抓取影片数据 → 播放 / DLNA 投屏。原仓库只有配置源（`R18.json` 等），没有 App 源码。

**项目定位 = 技术资产 / 作品集母体，不作上架主体**（影视聚合形态与合规上架互斥，详见HANDOFF §0.2）。

## 快速开始

```bash
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap
# 产物：entry/build/default/outputs/default/entry-default-signed.hap
```
★ 必须**非沙箱**运行；★ **不要加 `--no-daemon`**（增量 1.5~1.8s vs 32s+，见HANDOFF §1.6）。

## 目录速览

| 位置 | 说明 |
|---|---|
| `entry/src/main/ets/` | 应用源码（`pages/` 页面、`api/` 各源协议、`spider/` QuickJS 蜘蛛、`cast/` DLNA 投屏） |
| `entry/src/main/cpp/` | QuickJS 原生引擎 + napi 桥 |
| `entry/src/main/resources/rawfile/` | 内置源配置（`config.json` / `merged.json` / `repo.json`）与 JS 蜘蛛运行时 |
| `HANDOFF.md` | ★ 唯一权威文档 |
| `archive/` | 只读归档（历史规划文档与旧版交接文档，**不要再参考**） |
| `tools/` `scripts/` | 离线测试台、源维护、图标生成、构建与清理脚本（`scripts/clean.sh soft\|deep`） |
| `.workbuddy/memory/` | Agent 侧长期记忆（人类请看 `HANDOFF.md`） |

## 不要放进工程根目录的东西

`R18.json` / `yw_clean.json`（合规红线资产，已移出到工程外 `../TVBox_offline_assets/`）、构建产物与 IDE 缓存（见 `.gitignore`）。
