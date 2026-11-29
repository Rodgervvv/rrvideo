# 鸿蒙 Ability Kit 能力融入评估（TVBoxHarmony）

> 评估日期：2026-10-18
> 评估对象：`TVBoxHarmony`（ArkTS / ArkUI Stage 模型，API 26，单 HAP，EntryAbility + Navigation）
> 评估范围：Huawei Developer 文档中心 `Ability Kit（程序框架服务）` 入口及其递归子文档，辅以 Background Tasks Kit、AVSession Kit、PiPWindow、Share Kit、DFX（hiAppEvent）等相邻能力
> 结论性质：**调研 + 落地方案**。本文中的代码均为示意/待实施，不代表已合入或已在真机验证。

> **代码基线（2026-10-18 独立只读审计）**：`entry/src/main/ets` 共 74 个 `.ets` / 27,918 行；`Player.ets` 实测 5,112 行；工程根无 `.git`。本文中的行号以 2026-10-18 15:00 前后的代码为准；`HomeView.ets` 在审计期间有过改动，涉及它的行号需重测。

---

> **阅读指引**：赶时间看 §0（结论/优先级）→ §4 的 P0-1/P0-2/P0-3（三件先做的事）→ §6 路线图；需要方案细节看 §4 各节的“落点/代码示意/验收/风险”；需要文档依据看 §9。

## 0. 一页结论

### 0.1 先说结论

这个项目在“框架层”其实已经用得不错：Stage 模型、UIAbility、Want/WantAgent、长时任务、AVSession、preferences、Navigation/NavPathStack 都在位，投屏保活也有。真正的空白不在 UI，而在四个“工程能力”上：

1. **故障可观测与状态恢复**：目前只有 hilog，没有 `lastExitReason`、没有全局异常观察者、没有 `onSaveState`/`setRestoreEnabled`。项目历史上出现过“收藏闪退但拿不到日志”（交接文档 §7.0），这正是 Ability Kit 能直接补的洞。
2. **跨应用链接**：没有深链、没有 `onNewWant`、没有分享到系统的入口。项目作为“作品集母体”，这是最能被外部感知的一项能力。
3. **后台任务治理**：投屏只申请了 `AUDIO_PLAYBACK`，没有监听 `continuousTaskCancel`；API 21 起已支持多类型长时任务，投屏场景可把 `MULTI_DEVICE_CONNECTION` 一起纳入（需真机确认系统是否判定业务匹配）。
4. **启动/线程/内存治理**：没有 AbilityStage、没有 `onMemoryLevel`、没有 TaskPool；`JsBridge.init` 在首屏后 120ms 同步做 1.2MB 落盘 + VM 启动（`EntryAbility.ets:115`），冷启动链路上还有可观的并行/延后空间。

### 0.2 推荐优先级

| 优先级 | 能力 | 项目场景 | 预期收益 | 成本 | 风险 |
|---|---|---|---|---|---|
| **P0** | 异常退出诊断 + UIAbility 备份恢复 | 收藏/播放闪退、后台被系统回收、播放进度丢失 | 可定位、可恢复、可解释；直接补上“拿不到 faultlog”的短板 | 1.5–2.5 人日 | 低–中（序列化/恢复时机需真机；只恢复 Detail） |
| **P0** | Deep Linking + `onNewWant` + 系统分享 | 分享某部片、从备忘录/浏览器/其他应用直达详情 | 作品集可见度、分享闭环、外部唤起 | 1–2 人日 | 低（新增入口，不改现有导航） |
| **P0** | 投屏长时任务治理 | 投屏切后台/锁屏/通知被划掉 | 投屏更稳，避免“UI 以为在投、系统已停任务” | 0.5–1 人日 | 低–中（需真机验证） |
| **P1** | 冷启动治理（预加载/AppStartup/懒加载） | 冷启 1.2–1.8s 的 Splash、首屏后 JsBridge 初始化 | 首屏更快、卡顿更少 | 2–4 人日（先测量） | 中（需基准测试） |
| **P1** | CPU 任务下沉 TaskPool | AdFilter、配置/HTML/XML 解析 | 播放起播、切源、详情页少掉帧 | 1–2 人日 | 中（序列化/顺序约束） |
| **P1** | `AbilityStage.onMemoryLevel` + 缓存治理 | 海报/聚合/搜索缓存、长列表 | 降低被系统回收概率 | 0.5–1 人日 | 低 |
| **P1** | 数据备份/迁移（BackupExtensionAbility） | 收藏、历史、配置源 | 换机/克隆不丢数据 | 0.5 人日 | 低 |
| **P1** | Emby 凭据安全存储（Asset Store Kit） | 第三方服务器账号/密码/token | 去掉 prefs 明文凭据 | 1 人日 | 中（迁移/兼容） |
| **P2** | 系统画中画 PiP | 播放中切到其他 App | 体验上限最高的“跨应用悬浮播放” | 3–5 人日 | 高（与“不做后台播放”冲突，默认不做） |
| **P2** | 跨端接续/流转 | 手机 ↔ 平板/PC 接续播放 | 生态演示价值 | 5+ 人日 | 高（分布式权限/多设备） |
| **P2** | 意图框架 / ArkAF | 小艺搜索/建议、智能体调用 | 生态入口 | 高 | **仅企业开发者/中国境内** |
| **P2** | 扩展进程隔离 QuickJS | type3 蜘蛛崩溃隔离 | 稳定性上限 | 高 | 高（IPC/架构改动） |
| **P2** | 2in1/自由窗口适配 | 平板/PC 多窗口 | 形态完整度 | 中 | 中（需设备） |

### 0.3 明确不建议现在做

- **App Linking（https 应用链接）**：需要 AGC 开通、**自有/可控的 HTTPS 域名** + 域名校验、手动签名，且仅支持中国境内；**“未上架”不是普通 App Linking 的硬前提**（只有“直达应用市场”要求已上架），但本项目没有自有域名，无法完成域名校验。当前做 Deep Linking 即可，未来若有域名再迁移，URI 设计可保持不变。
- **应用快启（HyperStartup）**：API 24+，面向企业开发者且需 AGC 申请，个人项目不适用。
- **Insight Intent / ArkAF 智能体**：仅面向企业开发者、仅中国境内；个人开发者无法申请/注册。可以作为“未来有企业资质时”的方向，不要现在投入。
- **后台播放 / AVSession 播放**：交接文档 §4.3 已明确定稿“不做”，PiP 也不能被包装成后台播放。
- **跨端接续作为近期目标**：DLNA 投屏已经覆盖“电视大屏”主场景；跨端接续需要分布式权限、同账号、双设备联调，收益/成本比不理想。

---

## 1. 调研范围与方法

### 1.1 文档抓取

从 `https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/ability-kit` 入口开始，递归抓取该入口下的子文档（含被正文引用的系统/媒体/NDK 页面），去重后得到 **443 篇**正文，覆盖：

- 应用模型：Stage 模型、UIAbility、ExtensionAbility、AbilityStage、Want、进程/线程模型、应用配置文件
- 应用生命周期与恢复：前后台、onNewWant、onSaveState、lastExitReason、appRecovery、UIAbility 备份恢复
- 应用间跳转：Deep Linking、App Linking、openLink/startAbility、canOpenLink、应用链接说明、分享跳转
- 后台任务：长时任务、短时任务、延迟任务、代理提醒
- 启动：AppStartup、应用预加载、应用快启、模块加载副作用、动态 import
- 并发：TaskPool/Worker、Sendable、CPU 密集型任务
- 多窗口/画中画：PiPWindow（XComponent/typeNode/NDK）、智慧多窗、自由窗口
- 数据与安全：BackupExtensionAbility、应用数据迁移/克隆、权限与访问控制、密码保险箱
- 生态：意图框架、ArkAF/端侧 A2A、ModularObjectExtensionAbility
- 相邻 Kit：AVSession、Share Kit、DFX（hiAppEvent/faultLogger）

其中大量页面属于跨 Kit 的垂域文档（相机、联系人、支付、地图、扫描等），与播放器/媒体聚合无关，已排除；**精读 60+ 篇**与本项目直接相关的文档。所有 API 结论均用本机 DevEco SDK 26 的 `.d.ts` 做过二次核对，关键约束在文中标注。

> 说明：递归抓取以 `doccenter-capabilities` 为主；个别位于其他文档中心、但被 Ability Kit 正文引用的页面（如 `transient-task`）未进入本地语料，已用官方在线页补齐并核对。

抓取语料的主题分布（按文件名/标题粗分，共 443 篇；一篇可能跨类，仅作覆盖度参考）：

| 主题 | 篇数 | 与本项目关系 |
|---|---|---|
| 应用模型 / 生命周期 | 43 | 高（UIAbility、AbilityStage、Want、进程/线程、配置） |
| 应用间跳转 / 链接 | 43 | 高（Deep Linking、App Linking、openLink、canOpenLink、分享） |
| 后台任务 | 6 | 高（长时/短时/延迟任务） |
| 启动 / 性能 | 8 | 中高（AppStartup、预加载、快启、动态 import、模块副作用） |
| 并发 / Sendable / NAPI | 19 | 中高（TaskPool、Worker、线程通信） |
| 画中画 / 多窗口 | 12 | 中（PiP、智慧多窗、自由窗口） |
| 数据 / 备份 / 安全 | 41 | 中（备份、迁移、权限、密码保险箱、Asset） |
| 意图 / 智能体 / 模块化对象 | 24 | 低（当前资质/场景不匹配） |
| 媒体 / 播放 / 投屏 | 12 | 高（AVSession、音频、播放） |
| 其他垂域（相机/支付/地图/联系人等） | 96 | 低（与本项目无关） |
| 未归类（ArkTS/ArkUI/工具链等） | 139 | 低–中（部分 ArkUI 文档与现有 UI 相关） |


### 1.2 评估口径

- 只评估**能在本机、不依赖云侧账号/企业资质**落地的能力；需要 AGC/企业开发者的能力单独标注。
- 不违背交接文档已定稿的交互（§4）和“已否决”清单（§7.3）。
- 涉及播放行为/内容识别的改动，遵循 §5.4：**先探针、再方案、后实现**；本文中的 P1/P2 项均建议先做基准测试或纯观测探针。

---

## 2. 项目现状（Ability Kit 视角）

### 2.1 已经用到的能力

| 能力 | 使用位置 | 评价 |
|---|---|---|
| Stage 模型 / UIAbility | `entryability/EntryAbility.ets` | 标准；但只有一个 UIAbility，所有页面在 `Index` 的 `NavPathStack` 里 |
| Want / WantAgent | `Player.ets:2160` 起 | 仅用于长时任务通知点击回到应用 |
| 长时任务 | `Player.startKeepAlive()`（`Player.ets:2153`） | 只申请 `AUDIO_PLAYBACK`，仅投屏时启停 |
| AVSession | `common/MediaSession.ets` | 系统播控显示/遥控；明确不做后台播放 |
| preferences | `model/AppState.ets` | 收藏/历史/配置/续播，已有内存缓存 + 刷盘合并 |
| Navigation / NavPathStack | `Index.ets:41`、`common/NavStack.ets` | 统一路由；单例栈 |
| 沉浸式窗口/安全区 | `EntryAbility.onWindowStageCreate`、`common/SafeArea.ets` | 已处理全屏、旋转、系统栏 |
| 剪贴板 | `Player.ets:2479` | 复制播放地址 |
| 屏幕常亮/锁屏 | `@ohos.power` / `@ohos.screenLock` | 播放/定时锁屏场景 |
| 应用信息 | `Splash` 的 `bundleManager` | 版本号展示 |

### 2.2 尚未使用 / 缺口

| 能力 | 现状 | 影响 |
|---|---|---|
| `AbilityStage` | 无 | 没有模块级 `onMemoryLevel`、`onConfigurationUpdate`、启动框架挂载点；`module.json5` 也没有 `srcEntry` |
| `lastExitReason` / `lastExitDetailInfo` | 无 | 闪退后无法解释“上次为什么退出”、RSS/PSS |
| 全局 `errorManager` 观察者 | 无 | 未处理 JS 异常只剩系统日志，无法落盘/展示 |
| `onSaveState` / `setRestoreEnabled` | 无 | 后台被回收/异常退出后页面栈与播放状态丢失 |
| `appRecovery` | 无 | 故障后不能自动恢复到原页面 |
| `onNewWant` | 无 | 应用已运行时再次拉起（深链/通知/分享）无法路由 |
| Deep Linking | 无 | 不能从外部直达详情 |
| `openLink` / `canOpenLink` | 无 | 不能优雅跳豆瓣/浏览器/其他应用 |
| 系统分享 | 无 | 只能复制链接，不能走系统分享面板 |
| `continuousTaskCancel` 监听 | 无 | 通知被划掉/系统取消任务后 UI 仍以为在保活 |
| 多类型长时任务 | 无 | API 21 起支持一次申请多种（本项目 API 26 可用），投屏可同时用 `MULTI_DEVICE_CONNECTION` |
| 短时任务（transient task） | 无 | 退后台收尾（停止投屏、保存状态）没有配额保护 |
| WorkScheduler | 无 | 没有“闲时预热/源健康检查”的低优先级任务 |
| TaskPool/Worker | 无 | 解析类 CPU 工作都在主线程 |
| `onMemoryLevel` | 无 | 内存压力下没有主动释放缓存的钩子 |
| AppStartup / 应用预加载 | 无 | 启动任务全在 `UIAbility.onCreate` 串行 |
| BackupExtensionAbility | 无 | 系统备份/换机克隆不覆盖收藏/历史/配置源 |
| PiPWindow | 无 | 只有应用内迷你条，不能跨应用悬浮 |
| Insight Intent / ArkAF | 无 | 生态入口（当前资质不可用，见 §8） |
| 跨端接续 | 无 | 手机↔平板接续（DLNA 已覆盖电视） |
| 多窗口/自由窗口 | 部分 | `deviceTypes` 含 2in1，但未针对自由窗口做专项 |

### 2.3 关键链路现状

**冷启动（当前）**

```
UIAbility.onCreate（EntryAbility.ets:18）
  ├─ PosterCache.init（扫描/准备海报缓存目录）
  ├─ 读取 appearance，setColorMode
  └─ AppState.init（AppState.ets:70）
       ├─ preferences.getPreferencesSync
       ├─ migrateScoped()
       └─ loadConfig()（AppState.ets:407）
            ├─ builtin:// → rawfile 读取
            └─ 远程 URL → Http.getText（网络）
UIAbility.onWindowStageCreate（:69）
  ├─ SafeArea.setup / publishWindowSize
  └─ loadContent('pages/Splash', cb)
       └─ cb: WindowBar.applyTo、Toast.attach
            └─ setTimeout(120ms) → JsBridge.init（:115）
                 ├─ deployAssets（约 1.2MB 写入沙箱）
                 └─ jspider.configure / setSinks（启动 QuickJS VM）
Splash（pages/Splash.ets）
  ├─ 最早 1200ms、最迟 1800ms 离场
  └─ poll AppState.sites.length > 0 后提前离场
Index（pages/Index.ets）
  ├─ Navigation + NavPathStack
  └─ HomeView/NewHomeView 首屏加载
```

**代码审计补充（2026-10-18 实测）**：首帧之前叠了三处同步 IO/IPC —— `PosterCache.init`（`EntryAbility.ets:21`，`fs.accessSync/mkdirSync`）、`getPreferencesSync` + `getSync('appearance')`（`:24-26`）、`migrateScoped()`（`AppState.ets:78`，同步 `JSON.parse` 全量收藏/历史）；`Splash` 首帧还有 `getBundleInfoForSelfSync`（`Splash.ets:30`，同步 IPC）。这些是比“Splash 停留”更直接的损耗点，且都可以低风险延后。

可优化点：
- `PosterCache.init` 改惰性（首次 `hit()/fetch()` 时初始化，`PosterCache.ets:38-52` 已幂等）。
- `migrateScoped()` 移到 `afterBoot()` 或宏任务（幂等一次性迁移）。
- `getBundleInfoForSelfSync` 改异步，先渲染空版本号。
- `JsBridge.init` 与首屏渲染竞争主线程/IO；type3 源未使用时其实可以延后或懒加载。
- `AppState.loadConfig` 的远程配置请求在 Splash 前段；可缓存上次配置文本，先出首屏再刷新。
- `Splash` 的 1200ms 最早离场是“品牌动效”需要，但数据早已就绪时仍要等 1200ms；可评估是否把最早离场降到 800–900ms（需产品确认）。
- 所有页面在 `Index` 顶部静态 import，`Player.ets` 5,112 行、`Detail.ets` 1,836 行（2026-10-18 实测），模块加载成本在冷启动里无法忽略。

**投屏保活（当前）**

`Player.startKeepAlive()`（`Player.ets:2153`）在投屏开始时：
1. 构造 `Want` 指向 `EntryAbility`；
2. `wantAgent.getWantAgent`；
3. `backgroundTaskManager.startBackgroundRunning(ctx, AUDIO_PLAYBACK, agent)`；
4. `stopKeepAlive()` 在退出投屏/页面销毁时 `stopBackgroundRunning`。

缺口：
- 没有 `backgroundTaskManager.on('continuousTaskCancel')`；用户划掉通知或系统判定“业务不匹配”后，保活已停，但 `keepAliveOn` 仍为 true。
- 只申请 `AUDIO_PLAYBACK`；投屏时本机没有音频，文档明确提示“申请 AUDIO_PLAYBACK 但设备没有有效音频播放，应用可能被系统冻结”。投屏属于“音视频投播”，AUDIO_PLAYBACK 本身覆盖该场景；`MULTI_DEVICE_CONNECTION` 虽是已声明的模式，但引入它可能触发新的挂起判定（见 P0-3），**不要盲换**，先用 `continuousTaskSuspend` 的 reason 验证。
- `stopKeepAlive()` 在 `aboutToDisappear`/退出投屏多处调用，重复调用已做幂等，但没有处理“系统已取消”的情况。

**崩溃/异常可观测性（当前）**

- `EntryAbility.onCreate` 只打 `Ability onCreate`，没有读取 `launchParam.lastExitReason`。
- 没有 `errorManager.on('error')`、`unhandledRejection` 观察者。
- `SettingsDiag` 只有运行时诊断，没有“上次异常退出”卡片。
- 交接文档 §7.0 记录：收藏闪退时系统崩溃日志目录无权限读（零售机非 root），只能靠 hilog；`lastExitReason`/`lastExitDetailInfo` 正是无需 root 的官方通道。

---

## 3. Ability Kit 能力地图（按本项目相关性）

| 文档域 | 关键能力 | 本项目相关性 | 结论 |
|---|---|---|---|
| 应用模型/组件 | UIAbility、ExtensionAbility、AbilityStage、Want | 高 | 已有 UIAbility；建议补 AbilityStage（生命周期/内存/启动） |
| 应用生命周期 | onCreate/onForeground/onBackground/onNewWant/onSaveState | 高 | 补 `onNewWant`、`onSaveState`、`setRestoreEnabled` |
| 应用间跳转 | Deep Linking、App Linking、openLink/startAbility、canOpenLink | 高 | 先做 Deep Linking + openLink；App Linking 暂不 |
| 后台任务 | 长时/短时/延迟任务 | 高 | 补多类型长时任务、cancel 监听、短时收尾 |
| 应用恢复 | appRecovery、UIAbility 备份恢复、lastExitReason | 高 | P0；先做“可观测 + 轻恢复”，再考虑自动重启 |
| 应用启动 | AppStartup、应用预加载、快启、动态 import | 中高 | 先测量；预加载/懒加载可做，快启不可用 |
| 线程/并发 | TaskPool、Worker、Sendable | 中高 | 解析类任务可下沉；先测量 |
| 多窗口/画中画 | PiPWindow、智慧多窗、自由窗口 | 中 | PiP 体验上限但与“不做后台播放”冲突（默认不做）；自由窗口需设备 |
| 数据/备份 | BackupExtensionAbility、数据迁移/克隆 | 中 | 收藏/历史/配置源备份，低成本 |
| 权限/访问控制 | 权限声明、受限权限、canOpenLink 的 querySchemes | 低中 | 深链/分享不需要新权限；跨端才需要 |
| 生态 | Insight Intent、ArkAF/A2A、Skill | 低（当前资质） | 仅企业开发者/中国境内；个人开发者暂不可用 |
| 模块化对象/NDK | ModularObjectExtensionAbility、扩展进程 | 低 | 与 QuickJS 蜘蛛隔离是远期项 |
| 跨端 | Call/continuation/distributed | 低中 | DLNA 已覆盖电视；跨端接续远期 |

---

## 4. 融入方案（按优先级）

> 以下“代码示意”用于说明落点与接口，不是已实施代码。所有改动涉及播放/投屏的，必须先真机探针。

### P0-1 异常退出诊断 + UIAbility 备份恢复

#### 为什么值得做

- 项目曾出现“收藏闪退，系统 faultlog 目录无权限读”的情况（交接文档 §7.0）。代码里 `.catch(` 有 103 处、`throw new Error` 17 处，async 链路很多，但**没有一个全局兜底**——漏 catch 的 rejection 只会静默。`launchParam.lastExitReason`、`lastExitMessage`、`lastExitDetailInfo`（API 18+）能在**不需要 root** 的情况下拿到上次退出原因、子原因、pid/rss/pss/timestamp。
- `UIAbilityContext.setRestoreEnabled(true)`（API 14+）+ `onSaveState` 可以在应用被系统回收/异常退出后，下一次启动恢复页面栈和自定义状态（最大 200KB、保存 7 天、重启设备不恢复、PC/2in1 不支持）。
- 这两项都不改播放主链路，属于“低风险、高解释力”的工程能力。
- 补充：`faultLogger.querySelfFaultLog` 可以查“自己”的 JS_CRASH/CPP_CRASH/APP_FREEZE 记录（无需 root），适合放进 `SettingsDiag`；该 API 自 API 18 起标记废弃，新代码优先 `hiAppEvent`，但作为“零配置自查”仍然可用。

#### 能力与约束

| 项 | 说明 |
|---|---|
| `lastExitReason` | `AbilityConstant.LastExitReason`：UNKNOWN/NORMAL/JS_ERROR/CPP_CRASH/APP_FREEZE/RESOURCE_CONTROL/SIGNAL/… |
| `lastExitMessage` | 字符串，系统给出的退出说明 |
| `lastExitDetailInfo` | API 18+；含 `exitSubReason`、`pid`、`processName`、`rss`、`pss`、`uid`、`timestamp` |
| `setRestoreEnabled` | API 14+；在 `onCreate` 里调用；异常退出后下次启动恢复；正常启动不恢复 |
| `onSaveState` | 返回 `OnSaveResult.ALL_AGREE`；数据放 `wantParam`；≤200KB |
| `appRecovery` | API 9+；`enableAppRecovery` + `recoverable: true`；支持 JS_CRASH（对应 `LastExitReason.JS_ERROR`）/APP_FREEZE 自动重启；CPP_CRASH 自动重启从 API 24 起；两次重启需 >1 分钟 |
| 限制 | 备份恢复依赖任务保留；`removeMissionAfterTerminate=true` 或 PC/2in1 不生效；重启设备不恢复；页面栈在 `onWindowStageCreate` 恢复，业务数据在 `onCreate` 的 `want.parameters` 取 |
| ★Navigation 注意 | 官方说的“页面栈恢复”主要面向 router 页面栈；本项目是 **Navigation + 单 NavPathStack**，**不能假设 `NavPathStack` 会被自动恢复**。按最坏情况设计：用 `AppSnapshot` 手动保存 `{page, siteKey, vodId}`，在 `Index` 就绪后重建；真机再验证自动恢复是否可用 |

#### 落点

1. `model/AppState.ets`：新增 `ExitRecord` 模型与 `recordExit/readExit/clearExit`，存 prefs（只保留最近 3 条，单条截断 4KB）。**不要恢复 Player 页面**：播放器实例不可序列化，恢复即“自动起播”，与现有“有观看记录且 ≥5s 才续播”的定稿冲突；只恢复 Detail / 首页上下文。
2. `entryability/EntryAbility.ets`：
   - `onCreate` 读取 `launchParam.lastExitReason/lastExitMessage/lastExitDetailInfo`，落库并 `Logger.warn`；
   - 电话/平板调用 `this.context.setRestoreEnabled(true)`（2in1 跳过）；
   - `launchParam.launchReason === APP_RECOVERY` 时读取 `want.parameters['tvbox_state']`；
   - 注册 `errorManager.on('error', observer)` 与 `on('unhandledRejection', ...)`，只记录，不吞异常。
3. `entryability/EntryAbility.ets` 或新增 `common/AppSnapshot.ets`：
   - `snapshot()`：`{v:1, page:'Detail'|'Home', siteKey, vodId, ts}`；**不存 Player**（见上）。
   - `restore(snapshot)`：应用 UI 就绪后由 `Index` 消费，推入 Detail；播放地址不落盘、不自动起播，解析失败则回首页并 Toast。若确实要“回到播放页”，只恢复 Detail 并提示“上次看到第 X 集”，由用户点播放。
4. `components/SettingRows.ets` / `pages/SettingsDiag.ets`：新增“上次异常退出”入口行 + 诊断卡片（原因映射、时间、RSS/PSS、复制按钮）。
5. 可选：`AbilityStage` + `appRecovery`。建议先上 `setRestoreEnabled`，观察 1–2 个版本后再决定是否自动重启；若启用 `appRecovery`，必须加“10 分钟内最多 3 次”的崩溃循环保护。

#### 代码示意

```ts
// EntryAbility.onCreate
onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
  this.recordLastExit(launchParam);          // 新增
  try { this.context.setRestoreEnabled(true); } catch (e) {} // 新增；2in1 会失败，静默
  if (launchParam.launchReason === AbilityConstant.LaunchReason.APP_RECOVERY
      && want.parameters !== undefined
      && want.parameters['tvbox_state'] !== undefined) {
    AppSnapshot.accept(String(want.parameters['tvbox_state']));
  }
  // ... 原有逻辑
}

private recordLastExit(p: AbilityConstant.LaunchParam): void {
  const d = p.lastExitDetailInfo;
  AppState.recordExit({
    reason: p.lastExitReason,
    message: p.lastExitMessage ?? '',
    subReason: d?.exitSubReason ?? -1,
    rss: d?.rss ?? 0,
    pss: d?.pss ?? 0,
    at: d?.timestamp ?? Date.now()
  });
}

// onSaveState
onSaveState(reason: AbilityConstant.StateType,
            wantParam: Record<string, Object>): AbilityConstant.OnSaveResult {
  wantParam['tvbox_state'] = AppSnapshot.serialize(); // ≤200KB
  return AbilityConstant.OnSaveResult.ALL_AGREE;
}
```

#### 验收

- 开发态在“我的”页手动 `throw new Error('probe')`，杀进程重启：`SettingsDiag` 显示“上次退出：JS_ERROR”，hilog 有完整记录。
- 播放中从最近任务划掉（系统回收/低内存路径）后重启：能回到详情页的合理位置（不自动播放网络流）。**注意：`aa force-stop` 属强杀，通常不会触发 `onSaveState`，不能用来验证恢复**；恢复验证要用系统低内存/后台回收场景，或先只验证 lastExitReason 的落库。
- 多次快速崩溃：不会出现无限重启（若启用 `appRecovery`）。
- 构建：验收时 `BUILD SUCCESSFUL`；真机验证需用户配合。

#### 风险

- 恢复时源站 URL/配置已变：只恢复“影片标识 + 集数 + 进度”，播放地址必须重新解析，失败回详情。
- 200KB 限制：不要把播放列表/弹幕/海报 base64 塞进去。
- `setRestoreEnabled` 在 2in1 不生效：按 `deviceInfo.deviceType` 或 `deviceInfo.marketName` 判断，失败静默。
- `appRecovery` 自动重启可能掩盖 bug：先只记录，不自动重启；要开启必须加循环保护。

---

### P0-2 Deep Linking + `onNewWant` + 系统分享

#### 为什么值得做

- 现在只能“复制播放地址”，没有“分享这部片/从外部直达详情”的入口。
- 项目定位作品集；深链是最容易被外部感知、也最容易演示的能力。
- 实现不改现有导航：入口仍然是 `Index` 的 `NavPathStack`，只是多了一个“外部请求 → 路由”的适配层。

#### 能力与约束

| 项 | 说明 |
|---|---|
| Deep Linking | 自定义 scheme，不需要域名校验；目标方在 `module.json5` 的 `abilities[].skills` 新增独立 skill；`actions` 含 `ohos.want.action.viewData`；`uris` 配 `scheme/host/pathStartWith` |
| 取链接 | `onCreate(want, launchParam)` / `onNewWant(want, launchParam)` 的 `want.uri`；用 `@kit.ArkTS` 的 `url.URL.parseURL` 解析 query |
| 拉起方 | `context.openLink(link, { appLinkingOnly: false })` 或 `startAbility({ uri: link })` |
| 能否从浏览器/微信点击 | **Deep Linking 一般不能**；自定义 scheme 的链接在浏览器/社交软件里通常不可点击。App Linking（https）才能“点开即达”，但需要 AGC + 自有域名 + 域名校验 + 手动签名 |
| 本项目选择 | 先做 Deep Linking；分享出去的是“文本 + tvbox:// 链接”，接收方需在 App 内/支持 openLink 的场景打开。未来若有域名/上架，可把同一 URI 迁移为 `https://<domain>/detail?...` + App Linking |
| `canOpenLink` | 需在 `module.json5` 配 `querySchemes`（API 21+ 最多 200 个；之前 50 个）；仅用于判断“目标应用是否可访问”，不支持判断 App Linking 目标 |

#### URI 设计

```
tvbox://detail?site=<siteKey>&id=<vodId>&title=<urlencoded title>
tvbox://search?q=<urlencoded keyword>
```

- `site` 可选：没有或当前配置里找不到时，用 `title` 走跨源搜索。
- `id` 必填（详情页需要）；`title` 用于兜底和分享文案。
- 不要把播放地址、token 放进 URI。

#### 落点

1. `entry/src/main/module.json5`：新增 skill（独立对象，不能塞进 home skill）：

```json5
// 建议拆成两个独立 skill 对象（文档要求：多个跳转场景分别建 skill）
{
  "entities": ["entity.system.browsable"],
  "actions": ["ohos.want.action.viewData"],
  "uris": [{ "scheme": "tvbox", "host": "detail" }]
},
{
  "entities": ["entity.system.browsable"],
  "actions": ["ohos.want.action.viewData"],
  "uris": [{ "scheme": "tvbox", "host": "search" }]
}
```

2. 新增 `common/DeepLink.ets`：
   - `parse(want: Want): DeepLinkTarget | null`
   - `accept(want)`：把目标写入 `AppStorage['deepLink']` 并 `deepLinkEpoch++`
   - `take(): DeepLinkTarget | null`：一次性消费
   - `linkOf(siteKey, vodId, title): string`
3. `EntryAbility.onCreate` / `onNewWant`：调用 `DeepLink.accept(want)`；`onNewWant` 必须判空、校验 scheme，避免文档提到的“非预期 onNewWant”导致乱跳。
4. `Index.ets`：
   - `@StorageProp('deepLinkEpoch') @Watch('onDeepLink')`
   - `onDeepLink()`：如果 `AppState.sites.length === 0` 先挂起，等 `tick`/`AppState.init` 完成后再消费；
   - `siteKey` 命中 → `NavStack.push('Detail', DetailParams)`；未命中 → `NavStack.push('Search', keyword)`；详情参数只带 `siteKey/vodId/movie=null`，由详情页自行拉取。
5. `Detail.ets` 顶栏或信息区加“分享”入口（注意 §4.3 的顶栏三按钮定稿，建议放“更多”或信息区动作行，不要直接加第四个图标）：
   - 首选 `systemShare`（Share Kit）分享文本 + 海报缩略图；
   - 降级 `pasteboard` 复制 `tvbox://` 链接 + 文案；
   - 分享文案不出现“聚合/解析/去广告”等敏感词（§0.3）。
6. 可选：详情页“在豆瓣查看/在浏览器打开源站”：
   - `context.openLink('https://movie.douban.com/subject/<id>', { appLinkingOnly: false })`；
   - 若用 `canOpenLink`，先在 `module.json5` 配 `querySchemes`。

#### 代码示意

```ts
// common/DeepLink.ets
import { url } from '@kit.ArkTS';
import { Want } from '@kit.AbilityKit';

export class DeepLinkTarget {
  kind: string = 'detail'; // 'detail' | 'search'
  siteKey: string = '';
  vodId: string = '';
  title: string = '';
}

export class DeepLink {
  static parse(want: Want): DeepLinkTarget | null {
    const uri = want.uri;
    if (!uri || uri.indexOf('tvbox://') !== 0) return null;
    const u = url.URL.parseURL(uri);
    const t = new DeepLinkTarget();
    t.kind = u.host === 'search' ? 'search' : 'detail';
    t.siteKey = u.params.get('site') ?? '';
    t.vodId = u.params.get('id') ?? '';
    t.title = u.params.get('title') ?? '';
    if (t.kind === 'detail' && t.vodId.length === 0) return null;
    return t;
  }
  static accept(want: Want): void {
    const t = DeepLink.parse(want);
    if (t === null) return;
    AppStorage.setOrCreate('deepLink', JSON.stringify(t));
    AppStorage.setOrCreate('deepLinkEpoch', (AppStorage.get<number>('deepLinkEpoch') ?? 0) + 1);
  }
}
```

> 注意：`url.URL.parseURL` 的 `params` 是 `URLParams`，`get` 返回 `string | null`；代码里用 `?? ''` 兼容。实际编译需按 SDK 类型微调。

#### 验收

- 冷启：`hdc shell aa start -a EntryAbility -b com.scovis.tvbox -U "tvbox://detail?site=...&id=..."`（具体参数以本机 `aa help` 为准），能直达详情。
- 热启：应用已在前台/后台，再次 `aa start` 触发 `onNewWant`，能切换详情而不是重启。
- 非法链接：不崩溃、不跳错页，Toast 提示“链接无效”。
- 分享：系统分享面板出现；无分享目标时降级复制成功。
- 构建：验收时 `BUILD SUCCESSFUL`。

#### 风险

- 自定义 scheme 可被其他应用仿冒；只用于“打开本应用页面”，不做敏感操作（不自动播放、不自动登录）。
- **合规**：URI 里只放 `siteKey/vodId/title`，绝不放源站域名、播放地址、token；对外分享/演示时不要附带内置源配置（交接文档 §0.3）。
- `onNewWant` 可能被系统在非预期场景触发（文档明确提醒）；建议在 `onCreate` 调 `setOnNewWantSkipScenarios()`（API 20+）跳过三种 Scenarios，同时仍校验 `want.uri` 的 scheme/host，且只消费一次。实例仍在启动中时重复 `startAbility()` 会返回 `16000082`，需兜底。
- 分享链接在微信/浏览器里不可点击，这是 Deep Linking 的固有限制；目标方未安装时也没有网页兜底。不要把它宣传成“点开即达”。要真正“点开即达”，只能上 App Linking（见 §8）。

---

### P0-3 投屏长时任务治理

#### 为什么值得做

投屏是项目的核心差异化能力，但当前保活只做了“申请/释放”，没有处理“系统取消”。用户划掉通知、系统判定业务不匹配、或设备无有效音频时，可能出现“电视还在播、手机端以为保活中”的错位。**代码审计还发现一条更明确的路径**：投屏中按“悬浮”时 `Player.handoffToMini()` 会 `stopKeepAlive()`（`Player.ets:547`，实测行号），但投屏会话仍由 `MiniPlayerHost` 持有（`MiniPlayerHost` 全文没有 `backgroundTaskManager`）→ “投屏中 → 悬浮 → 回首页 → 锁屏”这条路径上没有任何长时任务。这是本报告认为最值得先修的一处。

#### 能力与约束

- `AUDIO_PLAYBACK`：音频/视频后台播放、**音视频投播**；投播退后台时，系统会检测“音视频播放/投屏”任一业务在跑，不会终止。
- `MULTI_DEVICE_CONNECTION`：分布式业务连接、投播；本项目 `module.json5` 已声明 `multiDeviceConnection`。
- **API 21 起**：一个 UIAbility 可同时申请多个长时任务（最多 10 个）；`startBackgroundRunning(context, request)` 可指定 `BackgroundTaskMode[]`；API 26 起元服务也可用该重载。
- `continuousTaskCancel`：API 15+ 可监听取消原因；用户划掉通知、系统取消都会回调。它是**建议**的可靠性措施，不是强制要求。
- `continuousTaskSuspend`：API 20+ 可监听“系统首次检测到业务不匹配”的挂起态（`suspendState/suspendReason/suspendMessage`）；此时任务尚未取消，回到前台会自动激活，是**最适合本项目“先观测、后处置”**的信号。
- 短时任务：`requestSuspendDelay/cancelSuspendDelay`（API 9+），用于退后台后的短时间收尾。

#### 落点

1. `Player.startKeepAlive()`（`Player.ets:2153-2196`，实测）：**先不动模式，只补状态机**。
   - 保持 `AUDIO_PLAYBACK`，在 `startBackgroundRunning` 成功后注册 `on('continuousTaskCancel')` 与 `on('continuousTaskSuspend')`；保存 `continuousTaskId`/监听器引用，`stopKeepAlive()` 时 `off` + `stopBackgroundRunning`。
   - 申请失败时把 `keepAliveOn` 复位（当前是先置 true 再申请，失败后标志仍为真）。
   - `MULTI_DEVICE_CONNECTION` 虽是已声明的死配置，但 SDK 有 `SYSTEM_SUSPEND_MULTI_DEVICE_NOT_USED=10` 的挂起条件，DLNA 是否算“多设备连接服务在用”需真机抓 reason 再决定；**不要盲换模式**。
   - 若真机确认 `AUDIO_PLAYBACK` 因“本机无音频流”被挂起（`SYSTEM_SUSPEND_AUDIO_PLAYBACK_NOT_RUNNING=6`），再评估改用 `MULTI_DEVICE_CONNECTION` 或 `MODE_AV_PLAYBACK_AND_RECORD`；后者涉及权限/审核，先不走。
2. 保活归属从“Player 页面”上移到“投屏会话”：`handoffToMini`（`Player.ets:547`）不要无条件停，改由 `MiniPlayerHost` 的会话收尾点（`MiniPlayerHost.ets:201` 附近，已有 `MediaSession.stop()` 同一收尾点）统一释放。
3. 取消/挂起回调里：
   - `keepAliveOn = false`；
   - `Logger.warn` + Toast“后台保活已被系统停止”；
   - 若仍在投屏：优先 `castSession.reconnect()` 或提示用户“回到前台继续投屏”；不要静默。
4. 短时任务：在 `onBackground` 且正在 `stopCast()`/切源/保存状态时，`requestSuspendDelay('tvbox-finish', cb)`，完成后 `cancelSuspendDelay(id)`；只在确实需要收尾时申请。配额：单次最大 3 分钟（低电量默认 1 分钟）、单日默认 10 分钟、同时最多 3 个，且必须在前台或 `onBackground` 内申请。
5. 可选：`WorkSchedulerExtensionAbility` 做“每日源健康检查/海报缓存清理”，但必须默认关闭、用户可开，避免与“不预取/不轮询”的风控原则冲突。

#### 代码示意

```ts
// Player.startKeepAlive（改造示意）
private startKeepAlive(): void {
  if (this.keepAliveOn) return;
  const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
  const w: Want = { bundleName: 'com.scovis.tvbox', abilityName: 'EntryAbility' };
  const info: wantAgent.WantAgentInfo = {
    wants: [w], actionType: wantAgent.OperationType.START_ABILITY,
    requestCode: 0, wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
  };
  wantAgent.getWantAgent(info).then((agent: Object) => {
    return backgroundTaskManager.startBackgroundRunning(
      ctx, backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
  }).then(() => {
    this.keepAliveOn = true;
    this.keepAliveCancelCb = (info: backgroundTaskManager.ContinuousTaskCancelInfo) => {
      this.keepAliveOn = false;
      Logger.error(TAG, `keepalive cancelled: id=${info.id} reason=${info.reason}`);
      Toast.warn('后台保活已被系统停止');
    };
    this.keepAliveSuspendCb = (info: backgroundTaskManager.ContinuousTaskSuspendInfo) => {
      Logger.warn(TAG, `keepalive suspended: reason=${info.suspendReason} state=${info.suspendState}`);
    };
    backgroundTaskManager.on('continuousTaskCancel', this.keepAliveCancelCb);
    backgroundTaskManager.on('continuousTaskSuspend', this.keepAliveSuspendCb);
  }).catch((e: Error) => {
    this.keepAliveOn = false;
    Logger.error(TAG, `keepalive fail: ${e.message}`);
  });
}

private stopKeepAlive(): void {
  if (!this.keepAliveOn) return;
  this.keepAliveOn = false;
  if (this.keepAliveCancelCb !== null) {
    backgroundTaskManager.off('continuousTaskCancel', this.keepAliveCancelCb);
    this.keepAliveCancelCb = null;
  }
  if (this.keepAliveSuspendCb !== null) {
    backgroundTaskManager.off('continuousTaskSuspend', this.keepAliveSuspendCb);
    this.keepAliveSuspendCb = null;
  }
  const ctx = this.getUIContext().getHostContext();
  backgroundTaskManager.stopBackgroundRunning(ctx).catch(() => {});
}
```

> 注意：`keepAliveOn` 改成“申请成功后才置 true”；`Toast.warn` 需按项目现有 `common/Toast.ets` 的 API 调整；`ContinuousTaskCancelInfo`/`ContinuousTaskSuspendInfo` 的类型名以本机 SDK 为准（`backgroundTaskManager.d.ts`）。

#### 验收

- 投屏中切后台 10 分钟、锁屏，电视不断流；回前台进度校正正常。
- 投屏中划掉长时任务通知：App 收到 cancel 回调，UI 有提示，不假装还在保活。
- 退出投屏/换设备：`stopBackgroundRunning` 只调一次，无异常。
- 构建：验收时 `BUILD SUCCESSFUL`；真机验证。

#### 风险

- 系统会校验“申请的类型与实际业务一致”；不要申请 `LOCATION`/`TASK_KEEPING` 等不相关类型。
- 多类型长时任务会显示通知；用户划掉即取消，这是系统设计，不要对抗。
- `MULTI_DEVICE_CONNECTION` 与 `AUDIO_PLAYBACK` 同时申请时，通知行为需真机确认。

---

### P1-1 冷启动治理（预加载 / AppStartup / 懒加载）

#### 先测量，再改

按交接文档 §5.4 的方法论：先加纯观测探针（`hilog` 时间戳或 `hiTraceMeter`），量出：

- `UIAbility.onCreate` → `loadContent` 回调 → Splash 首帧 → Index 首帧 → 首页首屏数据就绪；
- `AppState.loadConfig` 的网络耗时（远程配置）；
- `JsBridge.init` 的落盘/VM 启动耗时；
- 各页面模块加载耗时（可通过 `import` 副作用日志/`AppStartup` 监听）。

#### 可落地的三件事

1. **`appPreloadPhase: "abilityStageCreated"`（API 20+）**
   - 在 `AppScope/app.json5` 增加 `appPreloadPhase`；系统按用户习惯决定是否预加载。若选 `windowStageCreated`，entry 的 `launchType` 必须为 `singleton` 或 `specified`。Phone/Tablet 预加载到 windowStage 会先走 `onCreate → onWindowStageCreate → onBackground`（不触发 `onForeground`）；仅 PC/2in1（或 tablet+2in1）走隐藏窗口前台初始态，不触发 `onBackground`。点击后统一走 `onNewWant → onForeground`。
   - 前提：新增 `AbilityStage`，并确保 `AbilityStage.onCreate` 只做轻量、可复用、无用户数据依赖的初始化；磁盘/网络/事件监听等“快启风险操作”后置到 `onAboutToCreateAbility`（API 24+）或 `UIAbility.onCreate`。
   - 收益：模块加载/AbilityStage 创建提前；对“冷启慢”的应用有意义，但系统不保证每次触发。

2. **AppStartup（HAP API 12+；HSP/HAR 与 SO 预加载 API 18+）**
   - `module.json5` 配 `"appStartup": "$profile:startup_config"`；
   - 把可并行的初始化拆成 `StartupTask`：`PosterCache.init`（mainThread，快）、外观色（mainThread）、`JsBridge` 预热（taskPool/manual）、`libjspider.so` 预加载（`appPreloadHintStartupTasks`）。
   - 注意：`StartupTask` 必须 `@Sendable`；taskPool 任务不能碰 UI/AppStorage；`waitOnMainThread` 决定是否阻塞首屏。
   - 不建议把 `AppState.init` 直接搬进 taskPool：它依赖 `UIAbilityContext`、preferences 和主线程语义，改动大、收益不确定。

3. **懒加载 JsBridge / 动态 import**
   - 现在 `EntryAbility.ets` 顶部静态 `import { JsBridge }`，导致 `libjspider.so` 在冷启动即加载；`setTimeout(120ms)` 又做 1.2MB 落盘 + VM 启动。
   - 改法：把 `JsBridge.init` 改为“首次使用 type3 源时初始化”，冷启动只在 idle 时预热；或保留启动预热但放到 `taskPool`/`requestIdleCallback`。
   - **硬前提**：改懒加载前必须先改三处“未就绪即失败”的守卫 —— `JsSpider.invoke`（`JsSpider.ets:160` 直接 throw）、`CmsApi.probeJs`（`CmsApi.ets:50` 直接 `return -1`，等于把源判死）、`JsSpider.selfTest`（`JsSpider.ets:475`）。统一成 `await JsBridge.ensureReady(ctx)`，否则 type3 源首启会被误判为不可用。
   - 页面级：`Player`/`Detail`/`HomeView` 的静态 import 是冷启动的大头；可评估 `import()` 动态加载（本地 `.ets` 路径支持），但 `Navigation` 的 `navDestination` builder 对动态组件有约束，需先做 POC。
   - 注意：交接文档 §3.7 明确 `JsBridge.init` 在 `loadContent` 后 120ms 调用；改动要保证 type3 源首次打开时 `isReady()` 为真，否则 `JsApi` 会失败。建议加 `ensureReady(): Promise<void>` 门面。

#### 代码示意

```json5
// module.json5
"appStartup": "$profile:startup_config"
```

```json5
// AppScope/app.json5
"appPreloadPhase": "abilityStageCreated"
```

```ts
// ets/startup/StartupTask_PosterCache.ets
import { StartupTask, common } from '@kit.AbilityKit';

@Sendable
export default class StartupTask_PosterCache extends StartupTask {
  async init(context: common.AbilityStageContext): Promise<string> {
    // 只做轻量、无用户数据依赖的初始化；真正的 context 相关操作放 onAboutToCreateAbility
    return 'PosterCache';
  }
}
```

#### 验收

- 冷启动（`aa force-stop` 后 `aa start`）连续 5 次，取中位数；目标：首屏时间下降 ≥15%，且首页数据不晚于现状。`force-stop` 只用于冷启动计时，不用于验证 `onSaveState`。
- `appPreloadPhase` 开启后，`launchParam.launchReason === PRELOAD` 场景不出现白屏/重复 Splash。
- type3 源首次打开：`JsBridge.isReady()` 为真，蜘蛛正常。
- 回退开关：`AppStorage`/prefs 里保留开关，出问题可一键关闭预加载/懒加载。

#### 风险

- 预加载/快启对“初始化时序”很敏感；`AbilityStage.onCreate` 里不要读用户数据、不要注册长生命周期监听。
- `appPreloadPhase` 由系统决定，不能保证收益；必须用数据说话。
- 懒加载 JsBridge 会改变 type3 首开时序；必须补 `ensureReady` 和超时提示。

---

### P1-2 CPU 任务下沉 TaskPool

#### 候选（按收益/风险排序）

| 任务 | 位置 | 为什么适合 | 风险 |
|---|---|---|---|
| `AdFilter.filter` | `common/AdFilter.ets:92` | 纯字符串进/出，HLS 清单可达数百行；起播/切线路时调用 | 返回值是类实例，建议返回 JSON/plain object |
| `ConfigParser.parse` | `api/ConfigParser.ets` | 大配置 JSON 解析，冷启动/切源时调用 | 解析结果含类实例，跨线程序列化需验证 |
| `CmsXmlApi` XML 解析 | `api/CmsXmlApi.ets` | 大 XML 列表，主线程解析 | 同上 |
| `Html` 解析 | `common/Html.ets` | 详情简介/播放页提取 | 依赖正则，纯函数 |
| `JsonFix` | `api/JsonFix.ets` | 修 JSON 的字符串处理 | 纯函数 |

#### 约束

- `@Concurrent` 函数不能访问闭包、不能是类方法；只能使用入参/局部变量/import 的模块。
- 任务同步 CPU 时长 ≤3 分钟；序列化数据 ≤16MB；不能使用 AppStorage/UI/非线程安全模块。
- 网络请求不要放进 TaskPool（`Http` 是主线程/异步的，放进去收益不大且增加复杂度）。

#### 落点

```ts
// common/AdFilterTask.ets
import { AdFilter, AdFilterResult } from './AdFilter';

@Concurrent
function filterAdTask(text: string, baseUrl: string): string {
  const r: AdFilterResult = AdFilter.filter(text, baseUrl);
  return JSON.stringify(r); // 返回 plain JSON，主线程再 parse
}
```

```ts
// Player.ets（示意）
const json = await taskpool.execute(new taskpool.Task(filterAdTask, media, mediaUrl)) as string;
const r: AdFilterResult = JSON.parse(json) as AdFilterResult;
```

#### 验收

- 用 `Date.now()` 包住调用点，先记录主线程耗时；只有 >8ms 的任务才值得下沉。
- 下沉后起播/切线路无可感知延迟，广告跳过行为与现状一致（用 `harmony/tools/ad_filter_check.py` 回归）。
- 构建：验收时 `BUILD SUCCESSFUL`。

#### 风险

- TaskPool 返回值/入参的序列化边界容易踩坑；先做一个 AdFilter 的最小 POC，不要一次性全搬。
- 任务顺序：广告过滤必须在拿到清单后、播放器设置 URL 前完成；不要和现有 `async` 链路竞争。

---

### P1-3 内存压力治理（AbilityStage.onMemoryLevel）

#### 能力

- `AbilityStage.onMemoryLevel(level: AbilityConstant.MemoryLevel)`；等级：`MEMORY_LEVEL_MODERATE=0`、`LOW=1`、`CRITICAL=2`；API 24 起还有 `MEMORY_LEVEL_UI_HIDDEN=3`、`MEMORY_LEVEL_BACKGROUND_MODERATE=4`、`MEMORY_LEVEL_BACKGROUND_LOW=5`。
- 回调在主线程；文档提醒“释放 UI 组件可能阻塞主线程”，所以只做轻量清理 + 日志。

#### 落点

1. 新增 `ets/abilitystage/AppAbilityStage.ets`，`module.json5` 的 `module` 级配 `"srcEntry"`（注意不是 ability 的 `srcEntry`）。
2. `onMemoryLevel`：
   - MODERATE：`Logger.warn` + 清理 `SearchCache`/`AggCache` 的过期项（不碰当前 UI 数据）。
   - LOW：额外 `PosterCache.trim()`（保留最近使用的前 N 张/降到 30MB）。
   - CRITICAL：`AppState.flushNow()` + 清理所有可重建缓存；不要清收藏/历史/续播；不要销毁播放器。
3. 验证：`hdc shell aa send-memory-level -p <pid> -l <level>`（API 13+ 调试命令）触发回调，观察日志与 UI 不崩。

#### 验收

- 三个等级都能触发；MODERATE/LOW 后列表/海报仍可正常重载；CRITICAL 不丢收藏/历史。
- 构建：验收时 `BUILD SUCCESSFUL`。

#### 风险

- `onMemoryLevel` 不是“一定会来”，不能依赖它做唯一清理；现有 TTL/LRU 仍要保留。
- 不要在回调里做同步网络/大量 IO。

---

### P1-4 数据备份/迁移（BackupExtensionAbility）

#### 能力

- `BackupExtensionAbility`（`@kit.CoreFileKit`）+ `module.json5` 的 `extensionAbilities`（`type: "backup"`，`metadata` 指向 `backup_config.json`）。
- `backup_config.json`：`allowToBackupRestore`、`includes`、`excludes`、`fullBackupOnly`。
- 可空实现 `onBackup/onRestore`；系统备份/换机克隆时触发。

#### 落点

1. 新增 `ets/backup/BackupExtension.ets`：
   ```ts
   import { BackupExtensionAbility, BundleVersion } from '@kit.CoreFileKit';

   export default class BackupExtension extends BackupExtensionAbility {
     async onBackup(): Promise<void> {}
     async onRestore(bundleVersion: BundleVersion): Promise<void> {}
   }
   ```
2. `module.json5`：
   ```json5
   "extensionAbilities": [{
     "name": "BackupExtensionAbility",
     "type": "backup",
     "exported": false,
     "srcEntry": "./ets/backup/BackupExtension.ets",
     "metadata": [{ "name": "ohos.extension.backup", "resource": "$profile:backup_config" }]
   }]
   ```
3. `resources/base/profile/backup_config.json`：
   ```json
   {
     "allowToBackupRestore": true,
     "includes": ["/data/storage/el2/base/preferences/"],
     "excludes": []
   }
   ```
   - 只备份 preferences（收藏/历史/配置/续播）；海报缓存走 `cacheDir`，系统默认不备份，无需处理。
   - 如果要备份 `filesDir` 下的其它数据，再按实际目录追加。

#### 验收

- 系统“备份与恢复”/换机克隆后，收藏、历史、配置源、续播仍在。
- 备份/恢复不包含 token/密码等敏感字段（当前 Emby `pass` 已不落库；确认配置列表里的 token 是否要排除）。
- 构建：验收时 `BUILD SUCCESSFUL`。

#### 风险

- 备份路径必须准确；`preferences` 目录在不同设备/版本可能有差异，需真机确认。
- 备份恢复是系统级行为，调试成本高；先只做 preferences，不要一上来全量。

---

### P1-5 Emby 凭据安全存储（Asset Store Kit）

> 这是审计中发现的“非 Ability Kit 但值得一起做”的安全项。Emby 的 `account/pass/token` 目前和普通偏好一起明文存在 `tvbox_prefs`（`AppState.ets:32-33/208/301-322/325-348`），而 `EmbyApi.ets:16-22` 自己把“第三方服务器风控”写成硬约束——凭据的存放方式与这个约束不匹配。

#### 能力

- `@kit.AssetStoreKit`（`@ohos.security.asset`）：系统级敏感数据（密码/token）生命周期管理，支持 add/query/update/remove；基础使用不需要额外权限（只有 `IS_PERSISTENT` 需要 `ohos.permission.STORE_PERSISTENT_DATA`）。
- 注意：它不是“密码保险箱自动填充”（那是 PasswordVault），而是**应用自己存取密钥材料**的正确位置；不要把它和系统自动填充混为一谈。

#### 落点

1. `AppState` 新增 `saveEmbySecret/loadEmbySecret/removeEmbySecret`，alias 用 `emby_<siteKey>`；`ConfigEntry` 的 `pass/token` 不再参与 `JSON.stringify`（或迁移后置空）。
2. `addEmbyEntry/updateEmbyEntry`：先写 asset，再写 prefs 的非敏感字段；失败时回退旧路径并记录，不阻塞登录。
3. `loadConfig()` 的 Emby 分支：从 asset 读 `pass/token`；读不到时回退 prefs（兼容旧数据），成功后一次性迁移并清空 prefs 中的明文。
4. 卸载/重装/换机：asset 的生命周期与系统账号/设备相关，需真机确认是否随备份恢复；不要把“换机后 token 还在”作为承诺。

#### 验收

- 新添加 Emby 源后，`tvbox_prefs` 中不再出现明文 `pass`；重启 App 仍能 token 失效重登。
- 旧数据首次启动自动迁移，登录不失败。
- 删除 Emby 源时同步删除 asset。
- 验收时构建通过 + 真机。

#### 风险

- Asset Store 的访问控制属性（解锁/认证）配置不当会导致后台重登读不到凭据；建议先用“设备解锁可用”级别，不要要求每次生物认证。
- 迁移必须幂等；失败要保留旧明文并记录，不能把用户锁在门外。
- 这不是 Ability Kit 的核心项，优先级低于 P0；但它是审计里唯一“安全”类问题，建议与 P1 一起排。

---

### P1-6 顺手修（审计附带发现，非 Ability Kit）

这三项不在 Ability Kit 范围内，但审计时与上述改动同区域，成本低、收益明确：

1. **`probePlayUrl` 只应对 Emby 生效**：`Player.ets:1059` 在通用 `p.on('error')` 里调用，而探针是为 Emby 写的（`Player.ets:1533-1578`）。任何源播放失败都会多 3–5 个对照请求（含一个 `originOf(u)/System/Info`），对非 Emby 源没有诊断意义。建议加 `site.type === 4` 判据。
2. **`onWindowStageDestroy` 反注册窗口监听**：`EntryAbility.ets:124-126` 目前只有日志，`win.on('windowSizeChange')`（`:78`）没有 `off`；单 Ability 下影响有限，但属整洁性问题。
3. **`deviceTypes` 是否加 `tv`**：当前 phone/tablet/2in1（`module.json5:7-11`），但代码已有 TV 焦点链（`MovieCard.ets:103`、`SeriesCard.ets:109`、`HomeView.ets:1661`）。若产品目标含 TV/盒子，加 `tv` 并补焦点走查；若只做手机+平板，不要加。**这是产品决策，不是技术缺口。**

---

### P2-1 系统画中画（PiP）

#### 价值

当前“悬浮播放”是应用内迷你条（`MiniPlayerHost`）；用户切到其他 App 就看不到画面。系统 PiP 可以把 `XComponent` 画面变成系统级小窗，跨应用悬浮，是体验上限最高的一项。

#### 可行性

- `@ohos.PiPWindow`：`isPiPEnabled` / `create(config)` / `startPiP` / `stopPiP` / `setAutoStartEnabled`。
- XComponent 方式要求 `type: XComponentType.SURFACE`（本项目 `Player.ets:4436` 正是 `type: 'surface'`）。
- UIAbility 使用 Navigation 时，需要给 `Navigation` 设 `id`，并把该 id 传给 PiP 控制器（`navigationId`），保证还原时回到原页面。
- 应用在后台不允许 `startPiP`；需要自动进入时用 `setAutoStartEnabled(true)`。

#### 落点（POC）

1. `Index.ets` 的 `Navigation` 加 `.id('tvbox_nav')`。
2. `Player.ets` 新方法 `enterPiP()`：
   - `PiPWindow.isPiPEnabled()`；
   - `PiPWindow.create({ context, componentController: this.xcController, navigationId: 'tvbox_nav', templateType: VIDEO_PLAY, contentWidth, contentHeight, controlGroups: [VideoPlayControlGroup.VIDEO_PLAY_PAUSE, ...] })`；
   - `controller.startPiP()`；
   - 监听 `stateChange`/`controlEvent`，把播放/暂停/上一集/下一集接到现有方法。
3. 还原时重新绑定 surface（项目已有“任意已就绪状态重绑”的机制，`Player.ets:4438` 附近），避免黑屏有声音。
4. 与现有 `MiniPlayer` 的关系：二选一或设置项；不要同时存在两套悬浮，否则用户会看到两个小窗。
5. 与“不做后台播放”的关系：PiP 是前台可见小窗，不是后台音频；**但系统 PiP 的语义就是“应用退到后台继续出画面”**，与交接文档 §4.3“不做后台播放”的定稿存在直接冲突。代码审计建议把它写死为红线（见 §8）；若产品坚持，必须明确修订定稿，而不是以“PiP 不算后台播放”绕过。本报告把它列为 P2 探索项，默认不做。

#### 验收

- 播放中触发 PiP：系统小窗出现，画面/声音正常；切到其他 App 仍可见。
- 点 PiP 还原：回到原页面，surface 正常，进度不跳。
- 关闭 PiP：播放器状态正确，无内存泄漏/重复实例。
- 验收时构建通过 + 真机。

#### 风险

- PiP 与 XComponent/surface 生命周期耦合，容易出现“黑屏有声音”；必须复用现有换绑机制并真机验证。
- 与自定义迷你条并存会产生两套悬浮；需要产品决策。
- 部分设备/系统版本 PiP 不可用；要 `isPiPEnabled` 兜底。

---

### P2-2 跨端接续/流转

- `continuable: true` + `onContinue(wantParam)` + `onCreate` 的 `launchReason === CONTINUATION`；需要 `ohos.permission.DISTRIBUTED_DATASYNC` 和用户授权。
- 适合“手机看到一半，平板/PC 接着看”；但本项目已有 DLNA 投屏，电视场景已覆盖；跨端接续要双设备、同账号、分布式组网，调试成本高。
- 建议：先不做；如果要做，先做“只接续播放进度，不接续播放器实例”的最小闭环。

### P2-3 意图框架 / ArkAF

- Insight Intent：仅面向企业开发者，个人开发者无法申请/注册；仅中国境内；API 11+（装饰器 API 20+）。
- ArkAF 三种机制版本不同：意图 API 11+（装饰器 20+）、Skill API 26+、端侧 A2A API 24+；A2A 客户端为系统应用，Skill 由系统智能体调用。当前项目不具备企业资质/生态接入条件。
- 建议：不在近期投入；若未来有企业资质，可把“搜索影片/继续观看/投屏”做成意图，接入小艺搜索/建议。

### P2-4 扩展进程隔离 QuickJS

- 当前 QuickJS 以原生线程跑在主进程内；JS/CPP 崩溃会带走整个应用。
- 可用 `isolationProcess`/`onNewProcessRequest` 或独立子进程 + IPC 隔离，但需要重做 JsBridge 的上下文/回调/生命周期，成本高。
- 建议：先用 P0-1 的 `lastExitReason` 确认崩溃是否真来自 QuickJS；有数据再评估。

### P2-5 2in1 / 自由窗口

- `deviceTypes` 已含 2in1；窗口尺寸变化已写 `winWidth/winHeight`，但自由窗口的标题栏、分屏、最小尺寸、焦点链需要专项适配。
- 可用 `GridRow/SideBarContainer`、`window.on('windowStatusChange')` 等；不属于 Ability Kit 核心，但和“多窗口”同属形态完整度。
- 建议：有 2in1/折叠屏设备时再做，不盲改。

---

## 5. 架构级建议

1. **把 AbilityStage 作为“模块生命周期”的唯一入口**
   - 承载 `onMemoryLevel`、`onConfigurationUpdate`、未来的 `appRecovery`/AppStartup 配置；
   - 不要在 `AbilityStage.onCreate` 做重 IO/网络/用户数据读取，给预加载留出安全边界。

2. **新增 `AppLifecycle`/`AppSnapshot` 服务**
   - 统一处理：上次退出记录、快照序列化/恢复、深链待处理队列、错误观察者；
   - 页面只负责“消费快照/深链”，不直接读 `Want`；
   - 快照只存“可重建的标识”，不存 URL/token。

3. **能力开关化**
   - PiP、预加载、自动恢复、备份、TaskPool 下沉都应有 prefs/AppStorage 开关；
   - 出问题可一键回退，符合项目“先探针、后方案”的文化。

4. **可观测性三件套**
   - `hilog`（现有）；
   - `lastExitReason` + `lastExitDetailInfo`（新增，无需 root）；
   - `hiAppEvent` 的 APP_CRASH/APP_FREEZE（替代已废弃的 faultLogger）或 `errorManager` 观察者（新增）。
   - 在 `SettingsDiag` 里汇总展示，支持复制。

5. **不破坏既有 UX 定稿**
   - 不加后台播放、不加电视音量、不加亮度手势、不加搜索历史；
   - 新入口优先复用 `Toast`/`DialogCenter`/`SettingRows`，不要引入第五套弹窗；
   - 顶栏按钮数量/位置是定稿，分享入口建议放“更多/信息区”，不要直接加第四个图标。

---

## 6. 实施路线图

### Phase 0（0.5–1 人日）：先看见问题

- [ ] `EntryAbility.onCreate` 读取并落库 `lastExitReason/lastExitMessage/lastExitDetailInfo`。
- [ ] 注册 `errorManager.on('error')` + `unhandledRejection`，只记录不吞。
- [ ] `SettingsDiag` 新增“上次异常退出”卡片。
- [ ] `Player.startKeepAlive` 注册 `continuousTaskCancel`，先只记录 + Toast。

> 这一阶段不改播放/投屏行为，风险最低，先拿到真实数据。

### Phase 1（3–5 人日）：恢复 + 深链 + 投屏任务

- [ ] `setRestoreEnabled(true)` + `onSaveState` + `AppSnapshot`（详情/播放进度）。
- [ ] `DeepLink` + `module.json5` skill + `onNewWant` + `Index` 路由。
- [ ] 分享入口（systemShare + 复制降级）。
- [ ] 投屏长时任务补状态机（cancel/suspend 监听、失败复位、悬浮态保活归属）；模式先用 `AUDIO_PLAYBACK`，不盲换。
- [ ] 构建 + 真机验收。

### Phase 2（5–8 人日）：启动 + 线程 + 内存 + 备份

- [ ] 冷启动埋点，出基线报告。
- [ ] `AbilityStage` + `appPreloadPhase` + AppStartup（按基线决定任务拆分）。
- [ ] `JsBridge` 懒加载/预热（带 `ensureReady` 门面）。
- [ ] AdFilter TaskPool POC → 扩展到配置/HTML 解析。
- [ ] `onMemoryLevel` + 缓存 trim。
- [ ] BackupExtensionAbility + backup_config。
- [ ] Emby 凭据迁移到 Asset Store Kit（含旧数据兼容）。
- [ ] 回归构建 + 真机。

### Phase 3（探索）：PiP / 跨端 / 进程隔离

- [ ] PiP POC（XComponent + Navigation id + 还原换绑）。
- [ ] 跨端接续 POC（仅进度，不接播放器实例）。
- [ ] QuickJS 隔离（等崩溃数据）。
- [ ] 2in1/自由窗口适配（等设备）。

---

## 7. 验证清单

### 构建

```bash
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap
```

### 装机/日志

```bash
HD=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc
"$HD" install -r entry/build/default/outputs/default/entry-default-signed.hap
"$HD" shell aa force-stop com.scovis.tvbox
"$HD" shell aa start -a EntryAbility -b com.scovis.tvbox
"$HD" shell "hilog -x 2>/dev/null | grep A05456 | tail -100"
```

### 深链

```bash
# 具体参数以本机 aa help 为准；不同版本可能是 -U / --uri
"$HD" shell aa start -a EntryAbility -b com.scovis.tvbox -U "tvbox://detail?site=xxx&id=123&title=%E6%B5%8B%E8%AF%95"
```

### 内存等级

```bash
"$HD" shell aa send-memory-level -p <pid> -l 0   # MODERATE
"$HD" shell aa send-memory-level -p <pid> -l 1   # LOW
"$HD" shell aa send-memory-level -p <pid> -l 2   # CRITICAL
```

### 投屏

- 投屏中切后台 10 分钟、锁屏、划掉长时任务通知；
- 检查 `keepalive`/`continuousTaskCancel` 日志；
- 回前台检查进度校正、无黑屏有声音。

### 异常退出

- 开发态手动 `throw new Error('probe')`；
- `aa force-stop`（验证 lastExitReason）/ 最近任务划掉（验证恢复，需系统回收路径）；
- 重启后看 `SettingsDiag` 与 hilog。

---

## 8. 不采纳 / 不可行清单

| 项 | 结论 | 依据 |
|---|---|---|
| App Linking（https 应用链接） | **暂不做** | 需 AGC 开通、自有/可控 HTTPS 域名 + 域名校验、手动签名；本项目无自有域名。“未上架”不是普通 App Linking 的硬前提（只有直达应用市场要求已上架），但无域名同样无法校验。Deep Linking 可先用，URI 设计保持一致，未来可迁移 |
| 应用快启 HyperStartup | **不可用** | API 24+，面向企业开发者，需 AGC 申请 |
| Insight Intent | **不可用（当前）** | 仅面向企业开发者，个人开发者无法申请/注册；仅中国境内 |
| ArkAF / 端侧 A2A | **暂缓** | 意图 11+（装饰器 20+）/ Skill 26+ / 端侧 A2A 24+；A2A 客户端为系统应用，Skill 由系统智能体调用，需要生态接入 |
| 后台播放 / AVSession 播放 | **不做** | 交接文档 §4.3 定稿 |
| 系统 PiP 画中画 | **默认不做** | 系统 PiP 语义 = 应用退后台继续出画面，与“不做后台播放”直接冲突（见 P2-1）；若产品要改定稿，再单独立项 |
| 恢复播放器实例 | **不做** | 恢复即自动起播，与“有观看记录且 ≥5s 才续播”的定稿冲突；只恢复 Detail |
| 投屏电视音量 / 切回本机 / 音量滑条 / 静音快捷键 | **不做** | 交接文档 §7.3 定稿 |
| 跨端接续作为近期目标 | **暂缓** | DLNA 已覆盖电视；分布式权限 + 双设备联调成本高 |
| 显式 Want 拉起其他应用 | **不推荐** | API 12 起不推荐三方应用使用显式 Want；优先 `openLink` + 应用链接 |
| ModularObjectExtensionAbility | **不相关** | C/C++ 模块化对象扩展，与播放器/聚合无关 |
| 强制 `launchType: multiton` | **不需要** | 单实例 + 深链 `onNewWant` 足够；多实例会带来通知/任务栈复杂度 |
| 直接读系统 faultlog 文件 | **不推荐** | 零售机 `/data/log/faultlog` 无权限；改用 `faultLogger.querySelfFaultLog`（查自己的故障、无需权限）或 `hiAppEvent`。注意 `faultLogger` API 18 起标记废弃，新代码优先 `hiAppEvent` |

---

## 9. 附录：关键文档索引

### 9.1 Ability Kit 七个一级入口

| 文档 | 链接 |
|---|---|
| Ability Kit 简介 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/abilitykit-overview |
| 应用模型 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/application-models |
| 应用生命周期 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/app-lifecycle |
| 应用间跳转 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/inter-app-redirection |
| 方舟智能开发框架 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/ark-agentic-framework |
| ModularObjectExtensionAbility | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/modular-object-extension-ability |
| Ability Kit 术语 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/ability-terminology |

### 9.2 本方案直接引用的文档

| 主题 | 文档 |
|---|---|
| UIAbility 生命周期 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/uiability-lifecycle |
| UIAbility 启动模式 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/uiability-launch-type |
| UIAbility 备份恢复 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/ability-recover-guideline |
| 应用恢复 appRecovery | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/apprecovery-guidelines |
| 获取应用异常退出原因 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/ability-exit-info-record |
| 应用重启 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/app-restart |
| Deep Linking | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/deep-linking-startup |
| App Linking | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/applinking-introduction |
| 应用链接说明 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/app-uri-config |
| canOpenLink | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/canopenlink |
| 应用间跳转概述 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/link-between-apps-overview |
| 长时任务 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/continuous-task |
| 延迟任务 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/work-scheduler |
| 后台任务概述 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/background-task-overview |
| AppStartup | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/app-startup |
| 应用预加载 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/preload-application |
| 应用快启 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/hyperstartup-application |
| 模块加载副作用 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkts-module-side-effects |
| 动态 import | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkts-dynamic-import |
| TaskPool | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/taskpool-introduction |
| CPU 密集型任务 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/cpu-intensive-task-development |
| AbilityStage | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/abilitystage |
| 画中画概述 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/pipwindow-overview |
| XComponent 画中画 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/pipwindow-xcomponent |
| 数据备份恢复 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/app-file-backup-overview |
| 备份扩展 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/app-file-backup-extension |
| 意图框架 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/insight-intent-overview |
| ArkAF | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkaf-overview |
| 端侧 A2A | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/agent-overview |
| 跨端 Call | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/uiability-cross-device-interaction |
| 分享 Kit | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/share-introduction |
| 社交分享跳转 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/social-sharing-redirection |
| 权限声明 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/declare-permissions |
| 密码保险箱概述 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/passwordvault-overview |
| 受限权限 | https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/restricted-permissions |

### 9.3 本次交叉核对说明

为避免“只读文档、不看代码”的偏差，本报告的事实结论做了两路独立核对：

- **文档/API 核对**：18 条关键技术结论逐条对官方文档 + 本机 SDK `.d.ts`，修正了 4 条（App Linking 上架前提、长时任务多任务 API 21、预加载 PC/2in1 生命周期例外、ArkAF 各机制版本不同）。
- **代码审计**：全量只读扫描 74 个 `.ets` / 27,918 行，逐项确认 24 类能力的使用/未使用状态，并定位了 11 个文件的精确锚点。审计纠正了两处文档漂移：`Player.ets` 实际 5,112 行（交接文档写 4,847）、`entry/src/main/ets` 实际 74 个文件 / 27,918 行（交接文档写 73 个 / 27,289 行）。

报告中凡是“行号/行为”均以 2026-10-18 代码为准；`HomeView.ets` 在审计期间有改动，涉及它的行号未作为核心依据。原始审计与核对文件作为附录保存在 `harmony/docs/附录/`：`代码审计-2026-10-18.md`（584 行，24 类能力逐项证据/12 条缺口/精确锚点）、`文档与API核对-2026-10-18.md`（18 条结论逐条核对 + 4 条修正）。

### 9.4 API/版本速查（本项目 26.0.0）

| 能力 | 起始版本 | 备注 |
|---|---|---|
| `UIAbilityContext.setRestoreEnabled` | API 14 | 2in1/无任务保留不支持 |
| `onSaveState` | API 9 | 数据 ≤200KB，保存 7 天 |
| `lastExitDetailInfo` | API 18 | 含 rss/pss/timestamp |
| `appRecovery.enableAppRecovery` | API 9 | 需 `recoverable: true`；两次重启 >1min |
| `Deep Linking` | API 9+ | 自定义 scheme，无需域名 |
| `App Linking` | API 12+ | 需 AGC + 自有/可控 HTTPS 域名 + 手动签名；普通链接不要求上架，直达应用市场才要求 |
| `onNewWant` | API 9+ | 单实例再次拉起 |
| `openLink` | API 12+ | `appLinkingOnly` |
| `canOpenLink` | API 12+ | `querySchemes` 50/200 |
| `continuousTaskCancel` | API 15+ | 监听系统取消 |
| `continuousTaskSuspend` | API 20+ | 监听挂起态/原因，未取消，回前台自动激活 |
| 多类型长时任务 | API 21/26 | 最多 10 个 |
| `requestSuspendDelay` | API 9+ | 短时任务 |
| `WorkSchedulerExtensionAbility` | API 9+ | 单次回调 ≤2 分钟 |
| AppStartup | API 12+（HAP）；HSP/HAR 18+；SO 预加载 18+ | `StartupTask` 需 @Sendable |
| `appPreloadPhase` | API 20+ | 系统决定是否预加载；windowStageCreated 需 launchType=singleton/specified |
| 应用快启 | API 24+ | 企业开发者 |
| TaskPool | API 9+ | @Concurrent；3min/16MB |
| `AbilityStage.onMemoryLevel` | API 9+ | MODERATE/LOW/CRITICAL |
| PiPWindow（XComponent） | API 11/12 | 6.0 起支持 PC/2in1；需 SURFACE |
| BackupExtensionAbility | API 9+ | 需 backup_config |
| Insight Intent | API 11+ | 企业开发者、中国境内 |
| ArkAF | 意图 11+（装饰器 20+）/ Skill 26+ / 端侧 A2A 24+ | 智能体生态；A2A 客户端为系统应用 |

---

## 10. 落地前的检查清单（避免“接了 API 却引入回归”）

| 检查项 | 为什么 | 怎么查 |
|---|---|---|
| 是否触碰三条投屏铁律 | 投屏轮询只读、查询失败≠断开、电视以最快网速播放（交接 §3.1） | diff 里是否改 `CastSession.tickNow`/`LOST_GRACE_MS`/`this.playing` 写入源 |
| 是否改变“本机播放切后台暂停” | 交接 §4.3 定稿 | `Player.onLeave`（`:689-693`）是否仍暂停；`MediaSession` 是否仍只做前台播控 |
| 是否新增第五套弹窗/提示 | 交接 §4.2 单一入口 | 用 `Toast`/`DialogCenter`，不要 `openCustomDialog` |
| 是否在渲染期改状态 | 交接 §5.1#25 | 新回调里是否有 `this.xxx = ...` 落在 build 帧内；`onComplete/onError` 要延后到宏任务 |
| 是否破坏 `@Reusable` 复用 | 交接 §5.1#2/#25 | 新列表/卡片是否仍“Image 始终渲染”；`aboutToReuse` 回填是否保留 |
| 是否给 type3 源误判死源 | `JsSpider.ets:160` / `CmsApi.ets:50` / `JsSpider.ets:475` | 懒加载 JsBridge 前先改这三处守卫 |
| 是否让启动更慢 | 预加载/AppStartup 可能增加初始化 | 冷启动 5 次中位数对比；有回退开关 |
| 是否泄露敏感信息 | 合规红线（§0.3） | URI/日志/分享文案不含域名、token、内置源配置 |
| 是否影响 2in1/平板 | `deviceTypes` 含 2in1 | 恢复/窗口/长时任务在 2in1 上的降级路径 |
| 是否有回退开关 | 新能力不确定 | prefs/AppStorage 开关，默认值保守 |

---

## 11. 一句话总结

**这个项目不需要“更多 API”，需要的是把 Ability Kit 的“生命周期/恢复/跳转/后台任务/启动/并发”这六件事补成工程闭环。** 先做 P0 的“看得见（异常退出）+ 进得来（深链）+ 稳得住（投屏保活）”，再按测量数据做 P1 的启动/线程/内存/备份；PiP 和生态类能力等产品与资质条件成熟后再上。
