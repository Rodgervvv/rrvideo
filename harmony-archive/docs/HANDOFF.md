# RR影视（原 TVBoxHarmony）· 项目交接文档（单一权威版）

> **iOS 移植（2026-11-23 起）**：iOS 侧是独立工程 `ios/`，**交接请看 [`ios/HANDOFF.md`](ios/HANDOFF.md)**
> （含构建踩坑、文件地图、关键不变量、type3 落点、真机待验清单）。**本文档只覆盖鸿蒙侧**，
> 其中的 ArkUI / hvigor 结论不要套用到 iOS 代码上。

> **2026-11-02 改名**：项目对外名 `TV Box` → **`RR影视`**；`bundleName` `com.scovis.tvbox` → **`com.rodger.rrvideo`**；工程目录 `TVBoxHarmony` → **`RRVideo`**（★不能叫中文名：hvigor 直接报 00306003「Invalid project path」，项目路径只允许字母/数字/`-_.()`/空格/`@`）。改 bundleName 等于全新应用，**需在 DevEco 重新自动签名**（旧 `.p7b` 里 bundle-name 仍是旧值，签名报 00303074），旧安装的数据不继承；改后 DevEco 自动签名于 **2026-11-02 晚重新配置完成**（`signingConfigs` 恢复启用，材料在 `~/.ohos/config/`，产物 `entry-default-signed.hap` 约 7.3MB；★该 `build-profile.json5` 改动**有意不入库**（截至 2026-11-08 仍只在本机，详见 §0.4 / §9）。代码内部标识（`tvbox_prefs`、`TvBoxConfig`、Emby 设备 ID 兜底值 `tvboxharmony`、协议名「TVBox 标准配置」）**保持不变** —— 尤其 Emby 设备 ID 不能动（改了服务端会判新设备、403 设备超限）。


> **版本 v3（2026-10-16 合并整理，2026-11-28 目录收整）** —— 本文档是鸿蒙侧**唯一权威交接文档**。
> 原先堆在标题下的 850 行「逐批改动流水」已删除（内容与 §5 踩坑清单重复，追历史看 git）。

> **阅读顺序**：§0 合规红线 → §1 构建环境 → §2 架构地图 → §3 核心机制 → §4 交互规范 →
> §5 踩坑清单 → §6 规划结论 → **§7 ★待办清单**（§7.0 已实现待真机验收 / §7.1 已闭环 /
> §7.2 真待办 / §7.3 已否决）→ §8 源维护与接口 → §9 git 与多会话

> **工程规模**（2026-11-28 复核）：89 个 `.ets` / 33.7k 行 + QuickJS 原生引擎（约 8.5k 行 C）
> + NAPI 桥（约 1.1k 行 C++，不含 thirdparty）。最大文件 `Player.ets`（5,314 行）。
> ★引用数字前先实测（`find entry/src/main/ets -name '*.ets' | wc -l`）。

> **给接手者的第一句话**：type3 引擎的**离线测试台**（§3.7）是最重要的开发工具 —— 它能在开发机上
> 跑通整条 JS 蜘蛛链路、**不需要真机**；本体在 `harmony/tools/jshost_test.cpp`。

> **合并来源**（旧文件已归档到 `docs/archive/`，内容已并入本文，**不要再参考**）：
> 原《交接文档.md》v2.1、《项目交接说明.md》、四份规划文档（原生组件复用 / 投屏 / 搜索 / 构建性能）。

---

## 0. 项目定位与合规红线（★接手前必读）

### 0.1 这是什么

scovis/TVBox 配置源仓库的 **HarmonyOS 原生客户端**（ArkTS / ArkUI Stage 模型，API 26，从零编写，不依赖任何 Android 代码）。内置若干第三方影视源配置 → 抓取影片数据 → 播放，同时支持 DLNA 投屏。形态接近 TVBox 的 HarmonyOS 移植版。

- **代码位置**：独立工程 `/Users/Rodger/Desktop/Project/RRVideo/`（2026-11-02 起脱离原 tvbox 仓库自成 git 仓库；bundle `com.rodger.rrvideo`，versionName 1.0.0 / versionCode 1000000）。
- **技术栈**：ArkTS / ArkUI Stage 模型，API 26，DevEco Studio 26.0.0 自带工具链（hvigor 6.26.8）。
- **声明权限**：`INTERNET`、`GET_NETWORK_INFO`、`KEEP_BACKGROUND_RUNNING`；ability 已声明 `backgroundModes: ["audioPlayback","multiDeviceConnection"]`（投屏保活必需）。

### 0.2 合规结论（2026-10-15 评估，**不要投入"上架"方向**）

| 结论 | 依据 |
|---|---|
| **影视聚合形态与合法上架互斥** | ① AVSP（视听节目）资质对聚合类应用不可得；② 已有"帮助侵权"判例（最高检"平民解析"案、江苏"盗链第一大案"主犯 5年6个月+2000万）；③ 应用商店存续风险 |
| **"按播放工具类目上架"同样不成立** | 审核按**实测功能**判定：包内存在源管理/爬虫/聚合/解析/去广告即被认定为影视聚合 |
| 商店"类似产品"仅三类 | 持牌平台 / 无源通用播放器（MX Player 式） / 灰色漏网（在架≠合规；华为年报自述 2022 年复测处置违规在架应用 8 万+ 款次） |
| 禁止手段 | 功能伪装、云端解锁 = 欺骗审核，**绝对不要碰** |

**本工程定位：技术资产 / 作品集母体，不作上架主体。**

### 0.3 公开物红线（若开源或对外展示）

绝不可携带：`R18.json`、`yw_clean.json`、任何内置源清单（`config.json` / `merged.json` / `repo.json` 已于 2026-12-12 从仓库删除）、任何站点适配代码、去广告逻辑、域名清单。`rawfile/js/` 是 JS 蜘蛛**运行时**（工具库，非片源清单），保留入库。
对外命名禁用：TVBox、聚合、爬虫、解析、去广告。

### 0.4 交接包与 git 状态

- **交付物**：`RRVideo/` 文件夹（DevEco 工程根）。本工程**无外部三方 ohpm 依赖**（唯一依赖是工程内 `libjspider.so` 本地 file 依赖：`entry/oh-package.json5` 指向 `file:./src/main/cpp/types/libjspider` 纯类型声明包，ohpm 据此在 `entry/oh_modules/` 生成 symlink）。
- **打包时建议剔除**（不影响构建，接手侧会自动重建）：`entry/build/`、`.idea/`、`.hvigor/`、`oh_modules/`（空壳）。若想附一份现成安装包，单独保留 `entry/build/default/outputs/default/entry-default-signed.hap`。
- **git（2026-11-02 起为独立仓库）**：工程根自含 `.git`，远端 **`github.com/Rodgervvv/rrvideo`**（**私有**；
  2026-11-25 从 `studyguy/rrvideo` 迁来时 GitHub 报 moved，已 `git remote set-url` 改好）。
  ★**push/pull 必须走代理**，代理已写进**仓库级 git config**（`http.proxy` / `https.proxy` +
  `http.version=HTTP/1.1`），直接 `git push` 即可，**不要再手动加环境变量**。
  ★**代理端口会变，别信文档里的旧值**：这里曾长期写 `7897`，2026-11-25 实测 7897 已关闭、**7890 才通**。
  连不上先 `nc -z 127.0.0.1 7890` / `... 7897` 试，再 `curl -x http://127.0.0.1:<port> https://github.com` 确认，
  最后改 `.git/config` 里那两项。
  基线：`0ba836b` 改名+初始提交 → `b5fdabf` 记忆归档 → `4c174aa` 功能迭代（37 文件 / +4814 −1190）→
  `26c0c9b` **iOS 工程首次入库**（130 文件 / +10 万行，含 UITests 与交接文档）→
  `569a34c` iOS 播放器默认横屏 + 系统画中画。共 **216+ 个文件入库**，无按公开标准的内容删减；
  仅排除构建产物 / IDE 状态 / 签名证书 / 已移出工程的合规红线资产。
  ★**`build-profile.json5` 的本机改动有意不入库**：仓库 HEAD 版不含任何凭据，本机版本含 `keyPassword` / `storePassword` 与 `/Users/Rodger/.ohos/config/...` 绝对路径（`.gitignore` 注释也写明"签名与本地凭据绝不入库"）。提交固定用 `git add -A && git restore --staged build-profile.json5` 排除，工作区常驻一条 ` M`。换机器按该文件注释用 DevEco 自动签名即可，不影响编译装机。
  ★**`build-profile.json5` 的本机改动有意不入库**：仓库 HEAD 版不含任何凭据，本机版本含 `keyPassword` / `storePassword` 与 `/Users/Rodger/.ohos/config/...` 绝对路径（`.gitignore` 注释也写明"签名与本地凭据绝不入库"）。提交固定用 `git add -A && git restore --staged build-profile.json5` 排除，工作区常驻一条 ` M`。换机器按该文件注释用 DevEco 自动签名即可，不影响编译装机。
- **合规红线资产存档**：`R18.json` / `yw_clean.json` 已移到工程外同级目录 `../TVBox_offline_assets/`（2026-10-16 整理，grep 全仓 0 引用）；原仓库根其余参考资产（`TVBoxWinMac/`、`LIVE/` 等）与鸿蒙版无关，按需索取。

---

## 1. 构建与调试环境（当前开发机 = macOS）

> 历史环境曾是 Windows（DevEco 在 `D:\Program Files\DevEco Studio\`），现已迁回 macOS。**下面以 macOS 为准。**

### 1.1 环境

- DevEco Studio：`/Applications/DevEco-Studio.app`（自带 SDK / node v24 / hvigor）；SDK 26.0.0。
- 签名材料：`~/.ohos/config/`（`build-profile.json5` 已指向本机可用的一组，可用）。
- hdc：`/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc`。

### 1.2 构建命令（★必须非沙箱运行）

沙箱会拦 hvigor 缓存写入，表现为卡 16 分钟后报 `00308018`。

```bash
cd TVBoxHarmony
export DEVECO_SDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk"
/Applications/DevEco-Studio.app/Contents/tools/node/bin/node \
  "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js" \
  --mode module -p product=default assembleHap
```

**⚠️ 不要加 `--no-daemon`**（实测对比）：`--no-daemon` 40~55s；**daemon（推荐）** 首次 26s、改单文件后 8.5s。慢的根因是每次冷启动 Node 进程，**不是编译本身**。产物：`entry/build/default/outputs/default/entry-default-signed.hap`（约 6.9MB）。

### 1.3 原生模块不是瓶颈（曾误判，勿再踩）

工程内置 QuickJS（`cpp/thirdparty/quickjs/quickjs.c` 单文件 55,546 行）作为 type3 引擎。但 **ninja 增量生效**：中间产物在 `entry/.cxx/default/default/debug/arm64-v8a/CMakeFiles/jspider.dir/**/*.o`，`BuildNativeWithNinja` 阶段仅 **302ms**。`entry/build/` 下 `.o=0` 是被搬到了 `.cxx`，属正常。**不需要引入 ccache。**

### 1.4 装机与调试

```bash
HD=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc
"$HD" list targets                                    # 设备经常拔线，先确认在线
"$HD" install -r entry/build/default/outputs/default/entry-default-signed.hap
"$HD" shell aa force-stop com.scovis.tvbox            # ★必须：aa start 不会重启进程
"$HD" shell aa start -a EntryAbility -b com.scovis.tvbox
# 日志（hilog 是流式输出，管道 grep 会挂住；须用 -x 一次性导出）
"$HD" shell "hilog -x 2>/dev/null | grep -E 'scovis.tvbox' | tail -60"
```

- 工程脚本都在 `harmony/` 下：`harmony/scripts/build.sh`（一键构建）、`harmony/scripts/genicon.py`（APP 图标生成器，需临时 venv 装 numpy）、`harmony/tools/build_jshost_test.sh`（JS 宿主测试台，依赖 clang，见 §3.7）。
  ★跨平台的 `scripts/clean.sh` 留在仓库根（它同时管鸿蒙与 iOS 的产物）。
- **APP 图标有三个引用点，换图标必须全换**：`AppScope/resources/base/media/app_icon.png`、`entry/.../media/icon.png`、`startIcon.png`。
- 真机 `uitest uiInput click` 命中率不稳 → 验证策略优先「编译通过 + 离线数据校验 + **用户手动点验**」，不要依赖自动化点击做结论（用户常自己肉眼验收）。

### 1.5 真机验证工作流

```bash
# 截图（手机 1320×2120，横屏 2120×1320）
"$HD" shell snapshot_display -f /data/local/tmp/s.jpeg && "$HD" file recv /data/local/tmp/s.jpeg /tmp/s.jpeg
# 精确点击（截图估算误差大，必须 dump 布局）
"$HD" shell uitest dumpLayout -p /data/local/tmp/ui.json && "$HD" file recv /data/local/tmp/ui.json /tmp/ui.json
# ui.json：attributes.bounds "[x1,y1][x2,y2]"，取中心点击
"$HD" shell uitest uiInput click 660 400
"$HD" shell uitest uiInput swipe 660 1600 660 700 500   # 末参是时长 ms
```

- **日志**：统一用 `common/Logger.ets`（域名 0x5456），过滤 `"$HD" shell hilog -x | grep A05456`。
- **用户会实时操作手机**：自动化点击可能与其互相干扰（页面跳来跳去不是 bug）；装机/点击前先看屏幕状态，必要时等用户空闲。
- 控制层 3.5s 自动隐藏 → 自动化点顶栏/控制条要"呼出（点视频中部）→ 0.6~1s 内点击目标"一条命令完成。
- **★设备输入法是中文（拼音）时 `uitest uiInput text` 会被输入法截流**：往里灌 ASCII（URL/账号/密码）会变成拼音候选（实测把 `test.28.al` 输成 `.28.` 并弹出候选条）。要自动化填英文表单，先把设备输入法切到英文键盘，否则改用人工输入。
- **★弹窗自动化**：软键盘弹出会把对话框整体上移 → 填下一个字段前**必须重新 dump 布局取新坐标**；用旧坐标会点到遮罩，`autoCancel` 直接把弹窗关掉（表现为"什么都没保存"）。

### 1.6 工程整洁与构建效率（2026-10-16 整理，★接手请遵守）

**整理记录**：2026-10-16 首次整理 89MB→55MB；**2026-11-05 复核再清**（`clean.sh soft` + 删 clangd 索引）：84MB→**59MB**（`entry/build` 43MB / `entry/.cxx` 6.1MB 为有意保留的增量缓存，勿当垃圾删）。首次整理内容如下：
1. **删除纯噪音**：`.hvigor/outputs/`（17MB 构建日志轮转）、`.hvigor/report/`（2.4MB）、`.idea/.deveco/cxx/.cache/clangd/`（15MB C++ 索引，IDE 重开自动重建）、`.DS_Store`、两个 0 引用图标（`ic_shrink.svg` / `ic_brightness.svg`）、`color.json` 里两个 0 引用条目（`tv_tab_bg` / `tv_tab_border`）。
2. **归档**：根目录两份旧报告（`优化调研报告.md` / `内存泄漏排查报告.md`，结论已并入本文）→ `docs/archive/`；`.workbuddy/memory/` 的逐日过程日志（10-13~10-16）→ `docs/archive/agent-memory/`（只留 `MEMORY.md` 作为 Agent 速查）。
3. **去重**：`.workbuddy-ai/memory/` 与 `.workbuddy/memory/` **逐字节相同（md5 全等）**，已删除前者 —— **今后 Agent 记忆只维护 `.workbuddy/memory/` 一处**，不要再双写（双写必然漂移）。
4. **合规红线资产移出工程**：`R18.json`（原始 101 源）与 `yw_clean.json`（净化快照）**不在运行期/脚本依赖内**（grep 全仓 0 引用），但被 §0.3 列为"绝不可携带" → 已移到工程外 `../TVBox_offline_assets/`（与工程同级），工程内不再出现。
5. **新增**：根 `.gitignore`（构建产物/IDE/签名/合规资产一律不入库）+ `scripts/clean.sh`（见下）。

**构建效率结论（实测，勿凭感觉优化）**：
| 项 | 实测 |
|---|---|
| 增量构建（改 1 个文件） | **1.5~1.8s** 墙钟（daemon） |
| 空转构建（无改动） | ~0.14s（hvigor 自报 141ms） |
| 全量构建（删 `entry/build` 后） | ~26s |
| `--no-daemon` | **32s+（慢 20 倍，且 `CompileArkTS` 从 1.7s 涨到 10-15s）→ 永远不要加** |
| `execution.optimizationStrategy: "performance"` | **实测无收益**（1580ms vs 基线 1520ms，改配置本身还会触发一次缓存失效）→ 已回退，保持默认 |
| 原生 QuickJS（ninja 增量） | 8~26ms —— 不是瓶颈，**不要引 ccache / PCH** |
| ArkTS 编译占比 | 约 75%（真正的大头，靠 daemon 与增量缓存压） |

**所以"提速"的关键是保住缓存，而不是清缓存**：
- **保留**：`.hvigor/cache/`（增量索引）、`entry/.cxx/`（ninja 中间产物）、`entry/build/default/cache/`（ArkTS 增量缓存）。删掉它们 = 下次全量 26s。
- **可随时清**：构建日志/报告/`.DS_Store` → `scripts/clean.sh soft`（不影响下次构建速度）；clangd 索引 `.idea/.deveco/cxx/.cache/`（IDE 重开自动重建，10-16 与 11-05 均已清过）。
- **交接/打包前**：`scripts/clean.sh deep`（连产物与缓存一起清，工程约 5MB；接手侧首次构建自行重建）。
- 触发全量的常见原因：加 `--no-daemon`、改 `build-profile.json5`/`hvigorfile.ts`、改 `resources/rawfile/js/*`（会失效 `CompileArkTS` 的 rawfile 输入）。

---

## 2. 架构地图

```
entry/src/main/ets/
├── entryability/EntryAbility.ets   入口 Ability（前后台生命周期、窗口初始化、JsBridge 延迟初始化）
├── pages/                          页面（除 Index/Splash 外全部为 NavDestination）
│   ├── Index.ets          ★ 路由宿主：Navigation + NavStack 单例；顶层挂 DialogHost / MiniPlayer
│   ├── Splash.ets         启动页（首帧与系统启动窗同底色同图形，品牌动效后淡出进主页）
│   ├── HomeView.ets       旧首页（按片源浏览，含"切换源"弹层）
│   ├── NewHomeView.ets    新版聚合首页（跨源聚合 + 多季合并；默认关）
│   ├── Detail.ets         详情（选集/换源/相似推荐/季切换/线路）★1834 行
│   ├── Player.ets         播放器（本机/投屏/画幅/选集/线路/悬浮）★★5314 行，最大文件
│   ├── Search.ets         搜索（单源 / 聚合搜索）
│   ├── Mine.ets           我的（收藏/历史/设置入口）
│   ├── MyList.ets         收藏/历史列表页
│   ├── Settings.ets       设置一级页
│   ├── Settings{Agg,Appearance,Data,Diag}.ets   设置二级页
│   └── About.ets          关于
├── common/                通用能力
│   ├── NavStack 路由 / Theme 主题 / Safe 安全转换 / Logger / Haptic / Toast / WindowBar
│   ├── AggCache / ClassTree / Html      聚合缓存 / 分类树 / HTML 解析
│   ├── AdFilter.ets       ★ 广告识别引擎（HLS 清单级，纯逻辑可单测）
│   ├── PosterCache.ets    海报磁盘缓存（LRU 60MB）
│   ├── AggEngine / TitleKey / CategoryAlign  聚合与片名归一
│   ├── ArrayDataSource.ets 通用 IDataSource（配 LazyForEach）
│   ├── DialogCenter.ets   ★ 全局对话框中心（弹窗唯一入口）
│   ├── MediaSession.ets   ★ AVSession 封装（系统播控）
│   ├── MiniPlayerHost.ets ★ 悬浮播放全局宿主
│   ├── LineProbe.ets      线路延迟/清晰度探测
│   └── SafeArea / EnterAnim / MovieMeta / GridLayout / SearchCache
├── cast/                  DLNA 投屏
│   ├── CastSession.ets    ★ 会话状态机（轮询/进度插值/断连宽限）
│   ├── CastProxy.ets      流式转发代理（仅兼容模式启用）
│   ├── DlnaControl.ets    UPnP SOAP 封装
│   ├── SsdpDiscovery.ets  设备发现
│   └── DlnaDevice / CastTypes / CastXml
├── ad/AdProxy.ets         广告过滤回环代理（★当前停用，见 §3.4）
├── api/                   CmsApi / CmsJsonApi / CmsXmlApi / **EmbyApi(type4 媒体服务器)** / DoubanApi / **BaikeApi(百科兜底)** / TranslateApi / ConfigParser / Http / JsonFix / MultiRepoParser
├── model/                 AppState 存储门面（★在 model/，**不在 common/**） / Models
├── spider/                JsSpider + JsBridge（type3 源，桥接 QuickJS）
└── components/            PosterImage / MovieCard / SeriesCard / QuickStrip
                           SettingRows / DialogHost / MiniPlayer / Skeleton / StatusView
entry/src/main/cpp/         QuickJS 原生引擎 + napi 桥（napi/js_engine.{h,cpp} / napi/napi_init.cpp / napi/js_util.h）+ types/libjspider/index.d.ts（ArkTS 侧类型声明）+ thirdparty/quickjs
entry/src/main/resources/
├── rawfile/                js/(JS蜘蛛运行时)。★内置源清单（config/merged/repo.json）已于 2026-12-12 剔除，公开仓不携带片源
├── base/element/color.json + dark/element/color.json   （日/夜双份颜色资源）
tools/                      jshost_test.cpp(★离线测试台) / build_jshost_test.sh / jshost_cases/(6 个用例) / mock_dmr.py / ad_filter_check.py / test_and_merge_sources.py / airplay_probe.py(AirPlay 探测，待用户自跑) / make_starticon.py
scripts/                    build.sh(一键构建) / clean.sh(soft|deep 清理) / genicon.py(APP 图标)
```

**页面导航协议**：`main_pages.json` 仅保留 `Splash` / `Index`；其余页面全部以 `NavDestination` 压入同一个 `NavPathStack`（统一走 `common/NavStack.ets` 的 `pushPage` / `pop`，**不要直接用已废弃的 @ohos.router**）。路由参数用 Models 里的类实例（ArkTS 禁止无类型对象字面量）。

---

## 3. 核心机制（接手必须理解的部分）

### 3.1 投屏（DLNA）——三条铁律

**① 手机绝不为"同步进度"下发任何控制命令**
`CastSession.tickNow()` 的轮询是**纯只读**（`getPosition` + `getTransportState`）。手机进度靠本地时钟插值，只在偏差超过 `DRIFT_TOLERANCE_MS = 1200ms` 时才把基准拉回电视值。**任何在轮询里下发 Seek/Play/Stop 的改动都是错的。**

**② "查询失败" ≠ "电视断开"**
电视播放高码率流时，同一 WiFi 下的 SOAP 查询可能被挤到超时——这属于"查不到"，不是"断了"。若误判会 `cleanupCastUi()` 结束投屏会话，等于手机把一次正常播放打断。故设 `LOST_GRACE_MS = 30000` 宽限期：期内静默重试、保持上次已知状态、进度继续插值，**不下发任何控制命令**；超过宽限期且仍连续失败（`LOST_FAIL_RUNS=3`）才判定断连。

**③ 电视以最快网速播放**
投屏中本机**只解析地址、不加载视频流**（`Player.startSource` 的投屏早退分支，结果存 `castResolvedUrl` 交给 `castEpisodeTo`）；`probeLine` 在投屏中直接 return；`castCompat` 关闭时电视直连源站，**手机不在数据路径上**。

**架构补充**：
- **发现** SsdpDiscovery：MulticastSocket 发 M-SEARCH，错开发三个 ST（MediaRenderer:1 / upnp:rootdevice / ssdp:all）；响应按 uuid 前缀去重。★**时序订正（2026-10-17）**：代码里是 `ST_MR`(0ms) → `ST_ROOT`(400ms) → `ST_ALL`(800ms) → **再重发一次 `ST_MR`(1600ms)**（`SsdpDiscovery.ets:86/88/93/98`，注释为"三个 ST 错开发送 **+ 一轮重发**，UDP 可能丢包、有些电视只应答其中一个 ST"）—— 即 **1.6s 那一发不是第三个 ST，是 ST_MR 的补发**。★**鸿蒙上 addMembership 必失败**（系统投屏服务占用 SSDP 组），但 **M-SEARCH 响应是单播回源端口的，不加入组播组照样能发现设备**——这是方案成立的关键，别"修复"它。
- **控制** DlnaControl：SOAP（AVTransport/RenderingControl），client 池化复用、失效自动换连接重试一次；轮询类动作超时 2s、控制类 4s。SetAVTransportURI 的 CurrentURIMetaData 必须非空 DIDL-Lite（LG 等空串直接拒）。
- **兼容代理** CastProxy（默认关，`cast_compat_v1`）：TCPSocketServer 随机端口，电视请求 `/s/<短引用>?h=<头集id>` → 注入 Referer/UA 拉上游；**流式转发**（`requestInStream` 边收边发）+ **HLS 播放列表逐级重写**（分片/子列表行 + `#EXT-X-KEY`/`#EXT-X-MAP` 的 `URI="..."` 全代理化）+ 短引用映射（`i<十进制id>`）+ Range 透传。**前插 `AdFilter.filter()`（投屏也过滤广告）。**
- **保活**：`backgroundTaskManager.startBackgroundRunning(ctx, AUDIO_PLAYBACK, wantAgent)`。断连/播完/格式不支持统一走 `cleanupCastUi()`。
- **投屏中本机绝不出声**：`this.playing` 在投屏期间**唯一合法写入源 = 电视状态**（`castSession.onState` / `togglePlay` 投屏分支）；本机 `onState` 不得覆盖（5 处兜底，见开发日志）。投屏中本机只解析不播放（铁律 ③）。
- **UI 定稿**：投屏中视频区被遮罩覆盖（★**XComponent surface 层合成顺序高于普通 UI，遮罩必须靠 `visibility(casting ? Hidden : Visible)` 隐藏 surface 才能盖住**）；遮罩内容 = 投屏图标 +「正在投屏中」+ 设备名 +「轻触屏幕显示遥控器」。
  **控制条（2026-10-17 第三十九批统一，用户定稿"投屏与非投屏大体一致，仅个别区别"）**：投屏态与非投屏**同一套顺序** `播放/暂停 → 当前时间 → 进度条 → 总时长 → ±10 秒 → 倍速/音轨/字幕/全屏 → 设置 → 退出投屏`；投屏时**可用的回到原位**（播放/暂停、拖进度 seek 电视、±10 秒、设置面板里的选集/定时），**不可用的置灰**（倍速 / 音轨 / 字幕 / 全屏 / 设置面板里的画幅）——**不再隐藏、也不再维护两套布局**（旧版投屏分支没有进度条，导致"一拖就消失"）。
  **投屏面板**：竖屏顶部拖拽柄 + 实底背景 `#FF121218` + 顶部描边；功能行=兼容转发/复制链接/搜索设备；设备卡片=名称+类别标签+上次投屏徽标+品牌·型号+连接中 spinner。进播放页 3s 后后台预扫描一次。
- **投屏自动连播下一集**（已实现）：`castSession.onEnded` 内 `if (AppState.autoPlayNext() && canNext()) switchEpisode(epIndex+1)`，与本机连播同一开关同一路径。
- **车机投屏（已结项）**：结论=目标车机走 DLNA 即可直投。期间的 mDNS 嗅探工具已从工程移除（仅存 git 历史），**不要再恢复**。
- ★**已移除（勿加回）**：投屏电视音量控制、`castBackToPhone`（切回本机）——用户 2026-10-15 定稿删除（与退出投屏语义重复）。

### 3.2 播放器（`Player.ets`，5,314 行，最大文件）

- **画面适配**：`surfaceW()` / `surfaceH()` 决定 XComponent 尺寸。★**AVPlayer 是拉伸铺满 surface 的**（surface 不会自行 letterbox），**比例不符即变形**——任何"适应"都必须让 surface 自身等比，**横竖屏两处逻辑必须一致**（竖屏分支曾漏掉等比、导致 2.39:1 宽画幅被拉扁，已修）。
- **手势组**：`GestureGroup(Exclusive)`，双击暂停 / 长按 3x / 横向快进退 / 单击显隐。★**PanGesture 必须 `PanDirection.Horizontal` + `distance: 12`**，否则（All + 默认 5vp 持续型）会吞掉单击。
- **进度条**：`Slider` + 拖动预览气泡（静音微播放取帧，`setVolume(0)`；`prepared` 状态 seek 不渲染画面，须"静音微播放"出帧）。
- **竖屏全屏**：`portraitFull` 状态，与横屏全屏同款屏幕占用（统一走 `fullScreenUi()` = landscape||portraitFull）。
- **悬浮播放**：顶栏画中画按钮主动触发（`handoffToMini`），**返回键直接退出、不弹窗**（用户定稿）。跨页面迷你条由 `MiniPlayerHost` 全局单例持有，`Index` 根 Stack 顶层挂载。
- **系统播控**：`MediaSession`（AVSession）推送 meta/state，仅用于系统播控显示与遥控（**不做后台播放**）。
- **surface 换绑铁律**：见 §5.2。
- **换线路**：`switchLine` 保持当前集（同名优先/同序兜底）+ 保持进度（本地 `lineSwitchMs` 优先 seek；投屏 `castEpisodeTo(url, startMs)` 起播 seek 到电视进度）。
- **续播**：key=`siteKey_vodId_集序`，timeUpdate 5s 节流落盘；有观看记录（≥5s）的集显示橙色小圆点（门槛与存储门槛对齐）。

### 3.3 数据存储（`model/AppState.ets`）

- 基于 `@ohos.data.preferences`，统一走 `getString` / `putString`。
- **收藏 / 观看历史按配置源隔离**：每条记录带 `configId`，读写只作用于当前配置源；切换配置源后列表随之切换。读写分离：`getAllItems`（全量，仅存储层）/ `scopedItems`（按当前源过滤，展示层）/ `upsertScoped`（同源内 siteKey+vodId 去重置顶，**每配置源各 30 条**）。`clearFavorites/clearHistory` 只清当前配置源。一次性迁移 `migrateScoped()`（init 时给旧无属主条目补当前源 id，幂等）。
- **解析缓存**：`favorites` / `history` 存 JSON 字符串且读取路径被反复调用，故加内存缓存 `favCache` / `hisCache`；**失效点统一在 `putString`（唯一写入口）**。⚠️ 所有调用方必须"新建数组再返回/再写"，否则污染缓存。
- **刷盘合并**：`putString` 不再每次 `flush()`，1 秒内的连续写入合并为一次；`EntryAbility.onBackground` / `onDestroy` 调 `flushNow()` 兜底。
- **续播进度**例外：按影片存（无源归属），所以"清空观看记录"仍会全局清续播。

### 3.4 去广告（两层）

| 层 | 实现 | 状态 |
|---|---|---|
| 第一层 | `ad/AdProxy.ets`：绑**局域网 IPv4 + 会话 token** 的本机服务，预拼接改写 m3u8 清单（清单按 Range 回 `206 + Content-Range`） | ★**生效**（`Player.AD_PROXY_ENABLED = true`，第五十三批真机跑通）。旧结论"AVPlayer 拒绝回环地址"**是错的**：真因是**代理 URL 没有媒体扩展名**，`suffixFor()` 给 URL 补 `.m3u8`/`.ts` 后 `prepared → playing`。实测 `ad removed 9seg/36994ms`，时长 3230→3199s |
| 第二层 | `AdFilter` 解析清单算出广告区间 → `maybeSkipAd` 在播放到区间时自动前跳 | **生效**（第一层不可用时的兜底；seek 用 `SEEK_CLOSEST`，带补跳与"收益<1s 不回跳"三态） |

**`AdFilter` 判定规则**（`common/AdFilter.ets`，纯逻辑、可单测）：
- R1 明文标记（`# ppvod-ad-injected`）、R2 广告路径关键字、**R3 标准 CUE / SCTE-35 / DATERANGE**（实测 0 次，属未来兼容）、**R5 同素材重复**（同广告素材被插 2–3 次）、R4 **成对 `DISCONTINUITY` 包裹的短块**。
  ★**2026-10-17 订正**：本节此前写作"R3 同素材重复"**有误** —— 代码里 `AdFilter.ets:259` 的 R3 是 CUE/SCTE35/DATERANGE，同素材重复是 **R5**（`AdFilter.ets:229/264`），且原文漏列 R5。（归档的 v2.1 原文写"R1-R6 规则 + 8 条闸门"，编号在演进中变过，以**代码注释**为准。）
- 安全原则：**宁可漏跳过，绝不误删正片**。★闸门已按第五十三批「109 份真实清单普查」收紧：
  分片数 **≤16**（`MAX_AD_SEGS`，原 30）、时长 **≤60s**（`MAX_AD_MS`，原 120s）；
  **封装伪影闸门**：候选 ≥8 块或覆盖 >20% → 判为封装伪影、整份放弃（`abort=packaging`）；
  **禁用尾块规则**（普查发现 16.9s 的正片尾块）；拼接处**保留恰好一条** `#EXT-X-DISCONTINUITY`。
  普查结论：CUE/SCTE 出现 0 次、片头广告 0 次（最早 296s），明文标记 `# ppvod-ad-injected v1`、
  路径 `/video/adjump/time/`、静默成对 DISCONTINUITY 才是真实形态。
- **2026-10-15 修复 R4 bug**：原要求"成对 DISCONTINUITY **+ 目录突变** + 短块"三者同时成立，但存在大量**全哈希命名、分片直躺根目录**的源（目录集合为空）→ `allForeign` 恒 false → 规则被否决 → 明明有广告却报 `clean`。已把"目录突变"从**准入条件**降级为**置信度加分项**。
- **离线验证数字（★存疑，勿引用为准确值）**：归档记录写"309 份真实清单，注入池 83/83=100% 检出、干净池 170 份 0 误报"，但 **83+170=253 ≠ 309**，原记录未说明其余清单归属。引用时请写"注入池 83 全检出、干净池 170 零误报"，**不要引用总数 309**。
- 覆盖开关：设置页「自动跳过广告」（`ad_skip_v1`，默认开）；**只跳中插广告、片头不做**（覆盖旧"自动跳过片头不做"约定——两者不矛盾：仅中插）。
- ⚠️ **不能用分辨率/画幅做过滤依据**（同时受内容与编码/清晰度档影响）。中途的 `AdGuard`（画幅突变识别）方案已**被用户打回并完全删除**。
- 排查方法：`curl -sL -H "Referer: <域名>" "<index.m3u8>"` 拉真实清单 → `grep -n "EXT-X-DISCONTINUITY"` 找成对夹住的短块。

### 3.5 聚合（跨源）

`AggEngine.merge` 把多源同片名合并为一张卡，多季合并为一张。片名归一：`common/TitleKey.ets`（`seriesKey` / `seasonOf`）。**原则：宁可少合并、不可错合并。** 开关：设置 → 首页（**聚合首页 `agg_home_v1` 默认关；多季聚合 `agg_season_v1` 默认开**）。

### 3.6 详情页换源（全量搜索）

只搜"可运行且未判失败"的源（不支持类/置底源跳过并计数），分批并发、逐源上报进度；**面板关开不重置搜索**（结果复用，显式"重新搜索"按钮）。片名匹配做**归一化双向包含**（全角转半角、去标点空白、子串 ≥4 字符）。**有意跳过当前源**，故详情页顶栏显示当前源小胶囊、换源面板顶部常显「当前源」行。

### 3.7 type3 JS 蜘蛛引擎（最重要的一节）

**背景**：TVBox 源分四类，`type 3`= 脚本驱动的"蜘蛛"源。`api` 有两种形态：
- **JS 文件地址**（`https://xxx/6F02.js`、`./dr/lib/drpy2.min.js`）→ ✅ 本端能跑（本节实现）。
- **`csp_XXX` 类名** → ❌ 不能（由 spider JAR 里的 Java 类实现；实测各 JAR 只有 `classes.dex` + `.so` 加固壳，无可复用 JS，属**架构性不支持**）。三套配置 222 个 type3 源中，48 个 JS 可达（22%）、174 个是 `csp_*`。

**架构与线程模型（★改代码前必须理解）**：用 QuickJS 编译进原生 `.so`（不是系统 JSVM-API）。JS 侧 `req()` 是**同步语义**，故 JS 跑独立原生线程、阻塞等待；网络请求由 ArkTS 主线程（net.http）发起，经 threadsafe function 回填唤醒 JS 线程。

| 文件 | 职责 |
|---|---|
| `cpp/napi/js_engine.{h,cpp}` | VM 生命周期、JS 线程、`__native*` 原语、模块加载器、`Settle()`（排空 job + 驱动定时器） |
| `cpp/napi/napi_init.cpp` | NAPI 导出 + 3 个 threadsafe function（onHttp/onLog/onDone） |
| `cpp/napi/js_util.h` | 设备侧与测试台**共用**纯逻辑（URL 拼接、基64、JSON 转义） |
| `cpp/types/libjspider/index.d.ts` | ArkTS 侧类型：`configure/setSinks/evalAsync/resolveHttp/interrupt/reset` |
| `ets/spider/JsBridge.ets` | ArkTS 宿主：内置库落地、网络、**串行任务队列**、超时中断 |
| `ets/spider/JsSpider.ets` | 蜘蛛调度：驱动加载 → init → 入口调用 → 结果映射成 Movie/VideoPage |

**原生侧坑**：① `thirdparty/quickjs/version` 文件必须删（否则 `#include <version>` 命中它 → `expected unqualified-id` 满屏）；② QuickJS 是 C 源码，Mac 测试台若用 `clang++` 编 `.c` 会当成 C++（脚本已分层处理）；③ `JS_IsPromise()` 不存在 → 约定 JS 写 `globalThis.__lastResult`/`__lastError`，C++ 只读；④ hilog domain ≤ 0xFFFF；⑤ `JS_SetInterruptHandler` + condvar 轮询双路检查中断。

**宿主 API**（`rawfile/js/host.js`，每次 eval 前置）：`req(url,opts)`（同步返回 `{content,headers,status,ok,url}`）、`http/post`、`joinUrl`（drpy2 必需）、`local.get/set/del/keys/clear`、`console/print/log`、`setTimeout/setInterval`（原生确定性"泵"）、`atob/btoa`、`TextEncoder/TextDecoder`、`pdfa/pdfh/pd`、`os.*`（抛错）、`getProxyUrl`。**字符编码策略**：合法 UTF-8 直接解码；**非法 UTF-8（GBK 页面）→ 转 `%XX%XX` 形态**（生态约定，`js/lib/gbk.js` 的 `gbkTool().decode()` 消费它）；`opts.buffer===2` 或 `toBase64` → 返回 base64 原文。

**三种驱动契约（全部实测跑通）**：① CDN 型 ESM（`import` 远程 https 模块，`mod.default.init(ext)`）；② drpy2 + 规则对象（心魔 35 源，`init(ext)` 内部拉规则再 eval，自检打印 `drpy2 x.x.x`）；③ TVBox 原生 `__jsEvalReturn()`（Ray 的 `cat/*.js`）。入口参数：`init(ext)` / `home(filter)` / `homeVod(params)` / `category(tid,pg,filter,extend)` / `detail(id)` / `search(wd,quick,pg)` / `play(flag,id,flags)`，除 `play` 外都返回 JSON 字符串。

**模块解析**：支持 `https://` / `assets://js/lib/x.js`（→ `<filesDir>/assets/js/lib/x.js`）/ `./x.js`（相对**导入方 URL**）。★失败按**文件名**回退到内置 `js/lib/`（不少配置写 `./lib/cat.js` 但源站无此路径）。★相对路径基准是"配置源 URL 所在目录"，不是 spider 包。

**★离线测试台**（最高价值工具，务必用起来）：`harmony/tools/jshost_test.cpp` 在开发机上跑**同一份 QuickJS、同一份 host.js、同一套 js_util.h**，只用 `curl` 替换 HTTP 传输 → **JS 侧逻辑在测试台跑通 = 设备上必然跑通**。

```bash
# 在仓库根执行（目录 2026-11-28 收整后为 RRVideo）
./harmony/tools/build_jshost_test.sh                # 构建（首次约 1 分钟；Windows 需 LLVM 或 WSL）
./build/jshost_test harmony/tools/jshost_cases/04_full_flow.js \
    entry/src/main/resources/rawfile /tmp/jshost_work
#                    ↑ 用例脚本          ↑ assets 目录      ↑ 工作目录(含模块磁盘缓存)
```

已有用例（`harmony/tools/jshost_cases/`，**实际 6 个**）：`01_basic`（VM/cat.js/cheerio/CryptoJS/local）、`02_real_spider`（CDN 型）、`03_drpy2_rule`（drpy2）、**`03b_probe`（探测型用例）**、`04_full_flow`（drpy2 全链路）、`05_cat_style`（`__jsEvalReturn`）。**写用例的最快方式**：抄 `04_full_flow.js`。★**2026-10-17 订正**：此前漏列 `03b_probe.js`。

**应用层接入点**：`ConfigParser`（`type===3` → `buildJsSite`）、`Models.Site`（`driver/ext/base/runnable/unsupported`）、`CmsApi`（5 入口最前面 `if (site.type===3)`）、`HomeView`（角标 JS/JS✕，`!runnable` 不发请求）、`Search`（跳过 `!runnable`）、`AppState`（默认源改"第一个 runnable"）、`Player`（`jsSite!==null` 先 `JsSpider.play`）、`EntryAbility`（loadContent 后 `setTimeout(120ms)` 调 `JsBridge.init`）。

**★JsBridge 串行队列别改成并发**：JS 线程只有一个，drpy2 的 `rule` 是模块级共享状态；`JsBridge.eval` 自带 FIFO 队列，超时从任务**真正派发时**才开始计。引擎侧维护 `__drvKey`，同 `(driver, ext)` 只 init 一次。

**现状**：引擎全链路（离线测试台三种驱动族 + 真实数据）+ 应用层接入已完成，构建通过。**待办**见 §7。

### 3.8 type4 = Emby 媒体服务器（2026-10-16 新增，`api/EmbyApi.ets`）

把用户自建/购买的 Emby 服务器作为一种**源类型**接入，复用现有"源 → 列表/搜索 → 详情 → 播放"全链路：Emby 的 JSON 被映射成 `Movie` + `PlayGroup`，因此 `Detail` / `Player` / 聚合 / 收藏 / 历史 / 续播**全部零改动**。

**为什么播放器不用改**：`Player.ets:322` 的 `jsSite` 仅在 `JsSpider.canRun(site)`（要求 `type===3`）时赋值 → type4 天然不进 JS 分支；`Detail.preferDirect` 只过滤含 `/share/`、`/play/` 的分享组 → 无扩展名的直连地址会被保留。

**接口映射（除登录外全是 GET + `?api_key=<token>`）**：
| 用途 | 请求 |
|---|---|
| 登录（唯一一次 POST） | `POST /Users/AuthenticateByName`，头 `X-Emby-Authorization: MediaBrowser Client=…, Device=…, DeviceId=…, Version=…`，体 `{Username,Pw}` → `AccessToken` + `User.Id` |
| 探测 | `GET /System/Info?api_key=` ——★该服务器把 `/System/Info/Public` 关掉了（返回 `{"error":"access denied"}`），必须带鉴权 |
| 分类 | `GET /Users/{uid}/Views` → 媒体库；代码在首位插入虚拟分类「最近添加」 |
| 推荐流 | `GET /Users/{uid}/Items/Latest?Limit=&Fields=` ——★返回**裸数组**（不是 `{Items}`） |
| 分页列表 | `GET /Users/{uid}/Items?ParentId=&Recursive=true&IncludeItemTypes=Movie,Series&Fields=&StartIndex=&Limit=` → `{Items,TotalRecordCount}` |
| 详情 | `GET /Users/{uid}/Items/{id}?Fields=Overview,People,MediaSources…`；剧集再 `GET /Shows/{id}/Episodes?UserId=&Fields=`（一次拿全集 → 按 `ParentIndexNumber` 分季为线路） |
| 搜索 | `GET /Search/Hints?SearchTerm=&UserId=&IncludeItemTypes=Movie,Series` → `{SearchHints,TotalRecordCount}`（无海报 tag，图片走 `/Items/{id}/Images/Primary` 不带 tag 也可用） |
| 播放 | **直接用服务器下发的 `MediaSources[0].DirectStreamUrl`**（`/Videos/{itemId}/stream.mkv?MediaSourceId=…&Static=true&api_key=…`） |

**★★ 四条必须记住的实测结论（血泪）**：
1. **`MediaSourceId` ≠ `itemId`**，且地址带容器扩展名；**绝不可自行拼接**直连地址，必须用 `DirectStreamUrl`（补上 host 即可）。`static=true` = 原文件直出，不转码、不占服务器 CPU —— 这是用户指定的唯一播放方式（第三方共享服务器，避免风控）。
2. **服务器按设备数授权**：新 `DeviceId` 会直接 **403 `{"error":"device limit exceeded"}`**（账号密码完全正确也照样 403）。因此设备 Id 必须**稳定**：`AppState.embyDeviceId(host, account, override)` 由「服务器+账号」哈希派生 UUID 形状，重装/删了再加都不会占用新设备名额；配置面板「高级 · 设备 ID」可手填以复用一台已注册设备。★**不要再把它做成随机值**。
3. **token 是设备绑定的 JWT**（payload 带 `did`=DeviceId，约 90 天有效）→ 换 DeviceId 会让旧 token 立即失效。
4. **错误文案必须如实反映服务器**：401=账号密码错；403 常见两种（设备超限 / 网关拦截）。首版把 403 一律显示成"用户名或密码不正确"，导致排查方向错误 —— 现由 `explainLoginFail()` 分别给出可执行提示，并 `Logger` 记录 `http=` 与服务器 error 正文。

**风控约束（第三方服务器，写进 `EmbyApi` 注释作为硬规则）**：① 只登录一次，token 落库复用，仅 401/403 时**重登一次**；② 所有请求经 `EmbyApi.call()` 串行 + 最小间隔 `MIN_GAP_MS=400`；③ 能缓存就缓存（Views 24h / 列表 10min / 详情 30min / 搜索 5min，键前缀 `emby_v1|`）；④ 不预取、不轮询、不做海报补拉泵，探测结果按会话记忆；⑤ **零写入**（不发 `Sessions/Playing*`、不改 `UserData`，进度只存本机）——统计一次启动应只有 1 次 Views + 1 次列表 + 按需详情/图片。

**播放/分类能力现状**：媒体库分类 = Emby 的 Views（实测 12 个：华语电影/欧美剧/…）+ 「最近添加」；详情页演职人员取 `People`（Director/Actor）；一次拿全集后按季分组为线路。
**★播放已真机定论（2026-10-17，第三十九批 #152）**：该服务器媒体多为 **MKV 容器 + HEVC Main10 + DTS/EAC3、4K≈23Mbps**，实测**两条失败并存且 App 侧无解**——
① **媒体流拉不动**：同一域名 `api(/System/Info)` 663ms 返 200，而 `/Videos/*/stream.mkv` 在「带 Referer / 不带 Referer / 去 `Static=true` / 去 Static 且去 Referer」**四种变体下全部 8.6s 超时** ⇒ 服务器不放行媒体流（限流/风控/权限），与 App、播放器、鉴权均无关；
② **AVPlayer 不认该容器**：偶发能取到数据时报 `CONTAINER_ERR-unsupport container format type`。
⇒ 结论：**该 Emby 源当前无法在本机直连播放**（改走转码同样拉不动，因去 Static 亦超时）。**待与服务器方确认媒体流权限**；`Player.probePlayUrl()` 诊断探针已保留，服务器放开后可直接复验。
**二期候选**：进度回传 Emby（`Sessions/Playing/Progress`，需新增 POST 通道 + PlaySessionId）、外挂字幕（VTT）、码率变体清晰度选择。

**配置面板字段**（`Settings.ets` 的 `EmbyDialog`）：名称 / 协议(HTTPS 开关) / 服务器地址 / 端口号 / 路径(选填，反向代理用) / 用户名 / 密码 / 高级·设备 ID —— 由分项拼成根地址（`EmbyApi.buildHost`），编辑时用 `splitHost` 反向回显。

**「连接并保存」= 先连通、再关窗**（`EmbyDialog.doConfirm` → `Settings.saveEmby` 返回 `''` 才 `close()`）：
- 本地必填校验（地址/用户名）与服务器登录校验**任一失败 → 弹窗不关**，底部一行红字就地显示原因（`errMsg`），输入内容原样保留（分项是 `@Link` 回父级 `@State`），用户改完可原地重试；**绝不再走"先关窗再异步校验"**（旧版失败即关窗，且重开走 `openEmbyDialog(null)` 清空全部分项 = 用户输入白填）。
- 校验中 `connecting=true`：两按钮禁用、主按钮文案变「连接中…」、状态行显示「正在连接服务器，请稍候…」，防重复提交与请求途中被关掉。
- 保存成功后 `activate(entryId)` **不 await**（弹窗立即关闭，加载源进度看 Toast/列表），避免弹窗被"加载配置源"拖住不关。

**★首页隐藏「切换源」入口（2026-10-17 用户定稿）**：Emby 是"一台服务器"而非采集站，其配置里只有它自己一个源，切换源没有意义 → `HomeView` 顶栏的**片源胶囊（源名 + 类型角标 + ▾）在该源为 type4 时整体不渲染**（判据 `HomeView.embyActive()`：当前 `sites[siteIdx].type === 4`）。`showSiteSheet` 只由该胶囊触发，故隐藏后源面板也不会被打开。★`NewHomeView`（聚合首页）**本来就没有片源切换入口**（其顶栏注释即写明"无片源切换入口"），无需处理。注意详情页的「⇄ 换源」（跨源搜同名）**未隐藏**——Emby 单源时它搜不到结果，属可选项、用户未要求。
- 表单弹窗 `autoCancel:false`：点遮罩不再关闭（防误触清空已填内容），退出统一走「取消」。

---

## 4. 交互规范定稿（勿违背）

### 4.1 设置页

- **只允许 4 种行形态**：开关行 / 单选行 / 入口行(›) / 动作行，统一实现在 `components/SettingRows.ets`，**禁止在页面私自定义样式**。
- **多选项一律"入口行 → 二级页纵向选项列表（每项带说明文字）"，禁止横向胶囊展开**（用户明确要求）。
- 分类顺序：内容源 → 播放与投屏 → 首页 → 外观与显示 → 记录与数据 → 其他。低频项（外观选项 / 聚合范围 / 数据管理 / 诊断）收进二级页。

### 4.2 弹窗 / 提示分级（唯一入口）

| 级 | 场景 | 实现 |
|---|---|---|
| L0 | 瞬时轻提示 | `common/Toast.ets`（系统 Toast，**不自绘**；符号 ✓/！/✕ + 时长 1.8/2.6/3.2s） |
| L1 | 仅告知 | `DialogCenter.alert()` |
| L2 | 需要决策 | `DialogCenter.choice()` |
| L3 | 破坏性确认 | `DialogCenter.confirm()`（危险色） |
| L4 | 长表单 | 保留 `@CustomDialog`（键盘避让 + 多字段） |
| P | 播放器专属面板 | 保留自绘（横屏半屏语义） |

- **L4 长表单的「保存 / 连接」类动作：先校验，成功才关窗**。失败时弹窗留在原地、底部一行红字给出原因、输入内容一律保留（详见 3.8 的 `EmbyDialog.doConfirm`）；请求中按钮禁用 + 文案变「…中」。表单弹窗一律 `autoCancel:false`（点遮罩不关，防误触清空已填内容）。

- **决策类一律「屏幕居中」，禁止底部弹层**（用户明确反馈底部升起观感割裂）。
- 宿主 `components/DialogHost.ets` 挂 Index 顶层（Navigation 之上、迷你条之下）；遮罩 `HitTestMode.Default` 吞下层手势。
- ⚠️ 宿主收不到 NavDestination 返回事件 → **各页 `onBackPressed` 首位必须加 `DialogCenter.isOpen() → close()`**（11 个页面已加）。
- ⚠️ **`DialogHost` 卡片必须显式给宽度**（`.width('86%')`），只靠 `constraintSize({maxWidth})` 会让内层 `width('100%')` 解析到 Stack 导致选项行溢出卡片背景。
- ⚠️ 危险按钮 `primary && danger` 同为真时，**文字色只按 primary 判定为白色**（先判 danger 会红字红底全糊）。
- **历史坑**：曾用 `openCustomDialog` 做 Toast，会被页面级对话框干扰导致关闭失效、Toast 滞留 → 这是"必须单一入口"的直接证据。

### 4.3 其它定稿

- **夜间底色 = 纯黑 `#000000`**（dark color.json 的 `tv_bg`/`start_window_background`/`tv_bg_alpha0` + WindowBar + Theme + Player 遮罩，共 8 处）；`tv_bg_card`(#1A1A22) 保留做层次；投屏面板 `#FF121218` 保留。
- 播放控制三键：`Visibility.Hidden` 占位（位置恒定）+ 贴近居中（Row space 2）。
- **全屏控制条右侧（2026-10-16 定稿）**：只保留「倍速」+「设置」；**画幅 / 定时 / 选集** 收进点「设置」展开的**右侧边栏**（`SetPanelBody`，42% 宽、点空白关闭、与投屏面板同款滑入动画）。**不再有「还原」按钮** —— 退出全屏统一走**返回键逐层退出**（面板 → 退全屏 → 退出播放）。竖屏普通态保留「全屏」入口。
- **返回键层级**：面板 → 退全屏 → 直接退出播放。**竖屏返回不再弹选择框**；悬浮播放改为顶栏画中画按钮主动触发、无二次确认。
- **投屏不做电视音量控制；无「切回本机」**；**无亮度/音量手势**；无搜索历史；无后台播放（AVSession 仅用于系统播控显示）。
- 明确不做：后台播放/AVSession 播放、横屏锁屏、"自动跳过片头"（仅中插广告自动跳过）。
- **本机播放与投屏是两套流程**：界面可共用组件，但控制面（哪些控件显示、动作路由到哪）完全独立。
- 交互守则：自适应显隐（有数据才显示）；动态即时归类（失败源即刻隐藏）；状态可见（耗时操作状态机+配色）；提速优先（轻量探测）；文案/控件精简；提示统一走 Toast（分级）。

---

## 5. 踩坑清单（★最有价值的部分，请勿再踩）

### 5.1 ArkUI 通用

| # | 坑 | 正确做法 |
|---|---|---|
| 1 | 纯展示的全屏遮罩/浮层吞掉下层手势 | 必须 `.hitTestBehavior(HitTestMode.None)`（预览气泡/亮度遮罩/加载遮罩/详情页遮罩各踩过一次） |
| 2 | `Image` 的 `src` 热更新不可靠 | 从"旧地址"原地换"新地址"时 **`onComplete` 可能永远不触发**。★★**铁律：绝不要用 `onComplete` 决定图片是否可见**——`PosterImage` 早期用 `opacity(loaded?1:0)`，在 **`@Reusable` 复用路径**（`MovieCard`，旧首页）上导致图永远隐形（症状：切分类/筛选后海报不显示且无加载动画）；非复用路径（`SeriesCard`，聚合首页）正常 → 曾误判"只对聚合生效"。**正解：Image 始终渲染（`opacity(failed?0:1)`），未加载完时其自身透明、占位/扫光自然透出，加载完成即覆盖占位**。辅助：① 换图先写 `imgUrl` 再翻 `imgBranch`；② `onAppear` 不复用，复用/换图须 `armSweep()` 重挂扫光；③ 12s 兜底收敛扫光 |
| 3 | 自定义组件无装饰器成员 = 一次性赋值 | 父组件状态更新不会同步到子组件（`SettingActionRow.sub` 踩过）。需要随父状态变化的传入字段**必须加 `@Prop`**；@Builder 内不要按值传状态（参数表达式在 initialRender 顶层求值，状态变化 UI 永不刷新） |
| 4 | `NavDestination.onShown` 从子页返回会二次触发 | 带初始化逻辑的页面必须在 `onEnter` 开头加防护「当前状态已就地更新 → 保持现状 return」（`Detail` 踩过：换源 B 后返回变回 A 源） |
| 5 | `Curve` 常量必须大写 E | 只有 `Curve.EaseOut` / `EaseIn` / `EaseInOut`，小写报 10505001 |
| 6 | `LazyForEach` 不跟随 `@State` | 数据源必须在**所有**赋值点后显式 `replaceAll`（`Detail` 7 个同步点、`Player` 3 个），漏一个 = 该处"列表不更新" |
| 7 | struct 内自定义 `get` 访问器被编译器整体丢弃 | 运行时 undefined 崩溃 → 一律用普通方法 |
| 8 | `ForEach` key 必须编码条目状态 | 否则节点复用不刷新（搜索页、筛选面板踩过）；批次更新用 `arr.concat()` 新数组赋值 |
| 9 | `Scroll` 内容不足一屏时会垂直居中 | 内容列加 `.constraintSize({ minHeight: '100%' })` + 底部 Blank 撑开；`Stack` 子内容不满屏也会被默认居中（`Detail` 主列缺 width/height 导致顶栏跳位，踩过） |
| 10 | `Column`/`Row` 不收尾 `width('100%')` 会被父容器默认居中 | 症状"某一行整体偏右/居中而同页其它行贴左"（季切换 chip 偏右踩过） |
| 10b | **横向 `Scroll` 会默认"居中"窄于视口的子组件** | chip 行（分类/筛选）窄于屏宽时整排居中。修法：给 Scroll 内的 Row 加 **`.constraintSize({ minWidth: '100%' })`**（撑满视口→左对齐，且内容超宽时仍可滚动；比 `width('100%')` 好——后者会破坏滚动）。症状：聚合首页分类 chip 与筛选面板「排序」行不居左（2026-10-16 修） |
| 11 | 半透明背景组件会挡住下方兄弟的点击 | 播放器点击层挂视频本体 + 控制条间 Blank（Color.Transparent 不挡） |
| 12 | 面板/浮层与控制条并存要显式 `zIndex` | 面板空白关闭区要加 ~500ms 时间戳守卫（同一次点击的抬指会落在新渲染的关闭区导致秒关） |
| 13 | 播放器控制条/顶栏容器加 `.onTouch` | Down 冻结自动隐藏计时器、Up 重新计时（否则拖进度条时 UI 中途消失） |
| 14 | `Image` 的 width/height 是 border-box | `width(18)+padding(8)` 内容只剩 2vp（图标渲染成小点）。顶栏圆形小按钮统一用 `Button(){Image(20).fillColor()}.type(Circle).width(38).height(38)` |
| 15 | **`@Builder` 体内不能在根组件前写 `const`/`let` 语句** | ArkTS 严格模式报 `10905209 Only UI component syntax can be written here`（首页 `HeroSlide` 踩过：写了 `const key/rating/intro` 在 `Stack(...)` 之前）。**正解**：把前置计算改为 **`@Builder` 参数传入**（调用处传表达式），或改用普通方法计算；不要让 @Builder 以语句开头 |
| 16 | **`Swiper` 内容闭包必须紧跟构造器，属性链放其后** | ① `Swiper() { ... }` 的 `{ }` 必须直接跟在 `Swiper()` 后；`.index()`/`.width()` 等属性要写在闭包**之后**（写成 `Swiper().index(n) { ... }` 会让闭包被解析成普通代码块，连带下游全报 10505001/10905209）。② `Swiper` 构造只接受 `SwiperController`，不接受 `{index}` 选项对象 → 初值用 `.index(n)` 属性；`SwiperController.index()` 是控制器 API（需 new 实例）。③ `Indicator.dot()` 是 ArkUI 全局符号（无需 import），`.color()`/`.selectedColor()`/`.bottom()` 链式可用 |
| 17 | **要"撑满首屏"的元素，其高度必须实测滚动视口，且测量层里不能有占布局的其它节点** | 首页首屏 Banner 的高度 = 滚动视口高度：用一个**独立的外层 `Column`（`height('100%')`）承载 `Refresh+Grid`**，在其 `onAreaChange` 里取 `parseFloat(\`${area.height}\`)` 写入 `@State`（旋转/折叠/2in1 缩放自动跟随）。★**不要把测量点放在 Grid 自身**（高度随内容/加载态变化）；★**分页加载指示等浮层必须做成 `Stack` + `hitTestBehavior(None)` 的悬浮层**——一旦它占布局，实测视口高度就会变，Banner 高度跟着抖（本次已踩）。★**窗口尺寸不可靠**：`getWindowProperties().windowRect` 可能在**全屏布局生效前**被读到（实测读到 1952px 而实际 2120px），且之后不一定有 `windowSizeChange` → **首帧估算值会一直被用下去**。故：窗口尺寸要在布局稳定后**再发布一次**（`loadContent` 回调 / `onForeground`），并且要有**兜底实测**（`componentUtils.getRectangleById(<测量层 id>)` 量 px 再除 density 得 vp）。 |
| 18 | **容器上的 `onClick` 会把拖动吞成"点击"** | 实测：`onClick` 挂在轮播根节点/海报上时，**横滑与纵滑都会触发它**（滑完直接跳详情）。要"点击进 X、滑动做 Y"，必须用 **`TapGesture({ count: 1, distanceThreshold: 12 }).onAction(...)`**（`distanceThreshold` 单位 vp，超过即识别失败；API 12+；不设时默认阈值 60vp）。 |
| 19 | **渐变/面纱方向容易写反（`angle` 语义）** | `linearGradient` 的 `angle`：**0° = 自下而上**（stop0 在底部），顺时针增大 → `90` = 左→右、`180` = **自上而下（stop0 在顶部）**。"顶部深、向下渐透"必须写 `angle: 180` 且深色放 **stop 0**（本次前后写反两次：先左右颠倒、后上下颠倒，务必对照本表）。 |
| 20 | **低分辨率图源全屏显示必然发虚；豆瓣图床可取大图但必须带 Referer** | 采集站海报普遍只有 **270×405**，全屏（1320×2120）显示 = 放大近 5 倍。豆瓣图床支持尺寸段替换：`s_ratio_poster`(270) / `m_ratio_poster`(540) / **`l_ratio_poster`(1080×1620)**，`DoubanApi.largerCover()` 即做此替换；★但 `img*.doubanio.com` **必须在请求头带 `Referer: https://movie.douban.com/`**，否则 418（`PosterCache` 已按域名自动加）。 |
| 21 | **`backgroundBlurStyle` 材质"自带底色"，透明度不可控** | 材质 = 模糊 + **自身色调层**，再叠 `backgroundColor` 会明显更不透明（50% 黑底时用户观感"跟纯色按钮一样"）。① 定版：底色/前景色走**主题资源** `tv_glass_bg`/`tv_glass_txt`（浅色=白玻璃+深字、深色=深玻璃+白字，满足"适应日夜间"）+ `BlurStyle.COMPONENT_THICK` + **`scale: 0.45`（模糊半径缩放，0~1）**；② 曾试"`backdropBlur`（只模糊背景、不含材质色）"想让透明度完全自控 → **被用户实测否掉**，不要再用这条路线；③ 别期待 `BACKGROUND_*` 系列材质在这种"浮层盖在图片上"的场景里显影。 |
| 22 | **横屏海报塞进竖屏全屏容器 → Cover 巨幅裁切+发虚** | 判定必须**按实际图片尺寸**（`Image.onComplete` 回调带 `width/height` = 原始像素；**豆瓣封面也可能是横屏图**，不能按来源假设）。适配做法：**同图模糊铺底（Cover + `blur(60)` + opacity≈0.55）+ 原图 `ImageFit.Contain` 居中完整呈现**；★前景层必须让占位底透明（本次给 `PosterImage` 加 `clearBg`），否则 `#14141B` 占位底会盖住模糊衬底 → 只剩一块黑。 |
| 23 | **文字内嵌图标（评分星标等）用 `Span` + 字形，不要用 `Row{Text,Image}`** | `Row` 里"名称 + 评分"在名称超长换行时会把评分挤到行尾或另一行、与名称脱节；`Text{ Span(名称) + Span('  ★ 9.0') }` 是**同一段文本流**，评分自然紧跟末字（★ 用 U+2605 字形，实测渲染正常；`Span` 内不能放 `Image`，条件插 Span 在部分版本受限 → 无评分时给空串保持结构恒定）。 |
| 24 | **半透明"玻璃"在纯黑/纯白页面背景上会完全隐形；但不要用描边去补** | 25% 深玻璃叠纯黑页面（分类列表、聚合首页）= 看不出形状。★**描边方案已被用户否决**（`tv_divider` 在深色下是 `#26262E`，视觉上就是"纯黑轮廓"，用户："我不需要这个轮廓"）→ 顶部按钮一律**不加描边**。若确实需要形状，正解是**该场景改用主题卡片色 `tv_bg_card` 作底**（与其它 UI 表面一致），而不是加轮廓。 |
| 25 | **`Image.onComplete` / `onError` 会在渲染期触发，不得直接写状态**（★2026-10-17 真机抓到） | 磁盘缓存命中时 `onComplete` 在**同一渲染帧内**同步回调，`this.loaded = true` 即报 `FIX THIS APPLICATION ERROR: State variable 'loaded' has changed during render!` + `New UINode objects added to update queue while re-render!`（**会触发系统"如有界面异常，请重新打开应用"**）。复现：`@Reusable` 列表**往返滚动**（一路滚到底不复用！），`MovieCard: reuse:` 后 **5ms 内**必现。**修法：`onComplete`/`onError` 整块 `setTimeout(…, 0)` 延后到宏任务**（若 `loaded` 不控制可见性，延迟一帧无观感影响）。★第三十三批声称"4 个源头全部处置"时**漏了这一路**，导致该报错在真机一直复现 —— 凡修"渲染期改状态"，**务必把 onComplete/onError 一起检查**。 |

**SVG 图标规范**：纯 fill 造型（stroke 会被 fillColor 无视/染成实心块）；镂空用 `fill-rule="evenodd"` 挖孔；颜色交给调用方 `fillColor()`；生成后必须校验所有路径坐标在 viewBox 内（越界会让 ArkUI 按包围盒缩放、图标显示成 1/3 大小）。

### 5.2 XComponent / surface

- **画面尺寸 = AVPlayer 拉伸铺满 surface**，比例不符即变形。任何"适应"都必须让 surface 自身等比，横竖屏逻辑保持一致。
- **surface 换绑铁律**：`XComponent.onLoad` 里 `p.surfaceId = id` **不能只在 `state === 'initialized'` 时做**——播放器已 playing/paused 时 surface 仍指向旧 surface（页面或迷你条销毁后即"黑屏有声音"）。**任何"surface 所属组件会换"的场景都必须双向兜底换绑**：`onLoad` 里对任意已就绪状态绑一次 + 接管/恢复逻辑完成后再绑一次（覆盖两种时序，少任一条都会复现）。

### 5.3 环境 / 工具

- macOS `grep` **不支持 `\|` 交替**，必须用 `grep -E`。
- `hilog` 是流式输出，用管道 `grep` 会**挂住不返回**；须用 `hilog -x` 一次性导出。
- 替换跨越方法结束的大段代码时，**必须连带清掉旧块尾部**，否则出现 `'return' outside of function`（`MyList` 替换 `showAlertDialog` 时多留一个 `}`）。
- **设备 `sed -i` 不可用** → 改设备偏好文件用 `hdc file recv` → 本地 Python 改 → `file send` 推回（必须先 force-stop，否则运行中的 App 会把内存缓存写回覆盖）。
- 构建锁：并发构建冲突时可用 `mkdir` 原子锁（`/tmp/tvbox_build.lock`）；代理中断后可能残留，需 `find -mmin +20 -exec rmdir` 清理。
- **幽灵编译错误**：hvigor 增量缓存损坏时会报与代码无关的错误。先 Build > Clean Project；顽固时删 `entry/build/`、`.hvigor/` 再编。
- 部分 SDK 枚举命名与网络资料不一致（`RouteType`、`SlideEffect.Right` 等）——以本机 DevEco SDK 的 `.d.ts` 为准。

### 5.4 方法论（最重要的一条）

> **涉及"播放行为 / 内容识别 / 播放器干预"的功能，必须先真机跑探针取日志，再谈方案。**

反面案例（2026-10-15 被用户直接打回）：仅凭用户口述"广告画幅与正片不同"就推导出完整方案并实现（画幅突变识别 + 压音量 + 学习后跳过），既未验证画幅是否真突变、也未验证播放器音量能否干预，还凭空假设"这不是 HLS 流"。
**正确顺序**：① 埋**纯观测探针**（只打日志、零处置）→ ② 真机跑到问题场景 → ③ 抓日志确认事实 → ④ 再出方案。
推论：**遇到"规则不生效"要直接拉真实数据验证规则命中情况，不要假设规则本身正确**（AdFilter R4 就是这么查出 bug 的）。

---

## 6. 规划结论（原四份规划文档已归档，结论并入此处）

### 6.1 原生组件复用与弹窗统一

- **现状实测**：`Scroll` 21 处；`List` 4 处（**并非零虚拟化**——`ArrayDataSource` 早已存在，HomeView/MyList/NewHomeView/Search 四个长列表页已用 List + LazyForEach；真正漏网的是**三处剧集网格**，已改 Grid + LazyForEach）。弹窗曾有 **5 套实现并存**，已统一（见 §4.2）。
- **红线（不换）**：播放器 `XComponent + AVPlayer`（投屏/多线路/画幅必需直接控制）；`PosterImage`/`MovieCard`/`SeriesCard`/`QuickStrip` 等业务定制组件。
- **P0 性能**（**2026-10-17 订正**）：✅ `List + LazyForEach` 四个长列表页 + 三处剧集网格懒加载**已完成**；⬜ 仅剩 `ImageKit` 解码降采样（按显示尺寸重采样后落盘，海报墙掉帧根因级优化，需先做基准测试）。
- **P1 交互**（**2026-10-17 订正**）：✅ `bindSheet`（`Detail` 换源面板已用）、✅ `Progress`（迷你条已替换）、✅ `Checkbox`（已有 `TinyCheckbox` 类用法）；⬜ 余项待做：`Menu`（播放器"更多"）、`SegmentButton`（画幅切换）、`Badge`、`SymbolGlyph`（替自绘 SVG）、`Marquee`。★`NewHomeView` 筛选面板**明确不迁** `bindSheet`（内联展开非模态，见 §7.3）。
- **P2 能力**（**2026-10-17 订正**）：⬜ 待做：`Gauge`/`DataPanel`（换线路延迟可视化）、`RichText`（简介外链）、`GridRow`/`SideBarContainer`（折叠屏，需真机）、`FormKit`（服务卡片，需真机）；⚠️ **TV 焦点链基础已实现**（`MovieCard`/`SeriesCard` 可聚焦 + 焦点视觉 + 确认键），剩余为焦点顺序与全流程走查（见 §7.2）。

### 6.2 投屏功能规划

- 已实现：进度统一（3 个真 bug 已修）、断线自动重连、轮询自适应、seek 校验、换集失败干净重投、切后台/回前台兜底、投屏自动连播下一集。
- **作废**：电视音量控制、切回本机、音量滑条、静音快捷键（用户定稿移除）。
- **P0**：选集直接投 ✅、一键重连 ✅、seek 反馈 ✅（2026-10-16，`CastSession.onSeekDone` + 控制条「跳转中…」）。**P1**：WiFi 切换感知 ✅（2026-10-16，`NetConnection` 监听 netLost/netAvailable，断网暂停轮询避免误判）、息屏位置校正 ✅（2026-10-16，`resumeTick()` 回前台按时间差强制重拉）、换设备不中断 ✅（`doConnectCast` 已在投屏时先 `stopCast()` 取回电视进度、再带 `this.curMs` 续投）。**P2**：睡眠定时器 ✅（2026-10-16，控制条「定时」按钮循环 关/15/30/60 分钟，本机与投屏通用）、多集连播队列 ❌（**已否决**，见 §7.3）、音频模式投音箱 ❌（**用户明确要求不做**，见 §7.3）。
- **明确不可行**：电视端倍速（国产电视基本不实现 DLNA Play@Speed）、毫秒级进度一致（SOAP 轮询有天然节流）、HDR 原码流。

### 6.3 搜索功能规划

- **已全部实现（2026-10-13，`pages/Search.ets`）**：当前源优先（`collectSites` 把当前源排最前）+ 并发 10（`SEARCH_CONCURRENCY`）、失败源可见（`MissedBar` 分类展示，不静默消失）、会话级结果缓存（`common/SearchCache.ets`，TTL 5min，空结果不缓存）、跨源去重「按片聚合」视图（默认视图，走 `AggEngine`）、排序（相关度/源数/豆瓣）、分页加载更多、源状态细化（`errLabel`）、本地联想（收藏/历史/结果）、边打边搜（`autoSearch`，600ms debounce，与显式搜索同范围）。
- **不做**：搜索历史（用户定稿）、跳过置底源（P2-3）、D-pad 焦点（P2-4）、拼音容错（P2-5）。

### 6.4 构建与性能优化

- **构建**：daemon 模式（40~55s → 26s / 增量 8.5s）；QuickJS 非瓶颈（ninja 增量 302ms，不需 ccache）。
- **已实施**：存储层解析缓存 + 刷盘合并；三处剧集网格虚拟化。
- **刻意未做**（避免回归，收益需先做基准测试）：海报解码降采样、`Image.interpolation` Medium→Low（画质肉眼变差）、搜索/详情并发度调优。
- **稳定性**：全项目 5 处 `setInterval` 均有配对 `clearInterval`（审计通过）。

### 6.5 首页（推荐页）重构（2026-10-16 定稿：**单屏沉浸式横幅**，已真机验证）

> 演进：① 海报墙 + 首屏 Banner → ② Banner 随列表滚动并撑满首屏 → ③ 用户逐轮反馈（圆角卡片拖动露方角、海报越过屏幕边界、「为你推荐」多余、菜单/信息的上下关系）→ ④ **定稿为单屏沉浸式：不再有列表，整页就是一张可横滑的横幅**。
> **当前状态**：✅ 编译通过；✅ **真机验证通过**（横滑切换节目不误触、纵滑无反应=不可上下滑动、单击进详情、菜单在上/信息在下、遮罩可读）。

**定稿结构**
```
build() = Stack(alignContent: Top)                    ← ★必须显式 Top：自动高度的悬浮层默认会被居中
  ├─ Column                                           ← 内容层（沉浸时 padding-top = 0，海报顶到屏幕最上缘）
  │   └─ HeroCarousel()                               ← 有精选海报时：整页唯一的"最底层"
  ├─ if (immersiveHead()) Column { HeaderStack() }     ← 悬浮层：菜单（顶栏 + 分类条）在**上方**
  └─ if (showSiteSheet) Column { ... }                 ← 片源面板（最上层）
```

**HeroCarousel（最底层：铺满整屏、左右横滑）**
- `Swiper`：`autoPlay(true)` / `interval(5000)` / `loop(true)` / **不用内置 indicator** / `onChange → heroIndex`；根 Stack 承载 TV 焦点环 + Enter 键 + 无障碍朗读（`accessibilityGroup`）。
- **三处按需遮罩**（①②为固定层，不随海报滑动；③在每张海报内）：
  ① 状态栏渐隐（`tv_bg` → 透明，高 `safeTop+10`，与详情页同款，保证系统状态栏图标可读）；
  ② 底部渐变（`透明 → #B3000000@0.5 → #E6000000`，随本张海报滑动，给信息层白字衬底）。
  **顶部不再有全宽面纱**（用户 2026-10-16 反馈"遮罩太重"已删）：悬浮菜单的可读性改由**元素自身局部托底**承担——片源选择器 / 搜索 / 我的用 `#59000000` 半透明深色胶囊与圆底（与分类 chip 同款），「TV Box」标题用极淡 `textShadow`。
- **HeroSlide（每张海报）**：`PosterImage` 铺满整屏 + `linearGradientBlur(44, { fractionStops: [[1,0],[1,0.18],[0,0.36]], direction: GradientDirection.Bottom })`（**上方虚化、下方原样清晰**）；底部信息层 = 评分/类型/年份 + 片名 + 双行简介 + **自绘圆点行**（选中为主色条），`hitTestBehavior(None)` 让点击/滑动穿透给海报本体；**无圆角、无 clip、无 clickEffect**；**无「立即观看」按钮——整张即详情入口**。
- 手势：`TapGesture({ count: 1, distanceThreshold: 12 })` 单击进详情；横滑交给 Swiper 的 pan；**没有任何纵向滚动容器 → 页面不可上下滑动**。

> **首屏海报来源**：优先**豆瓣大封面**（`heroCover` 快照 → `DoubanApi.largerCover()`，仅高置信匹配采用），`PosterImage.alts=[源站海报]` 兜底；豆瓣封面比采集站高清 4 倍（1080×1620 vs 270×405）。

**数据与刷新**：`loadHome → loadHomeWithFailover → setMovies → refreshHero`；分类 chip → `pickTopClass`（**再次点击同一 chip = `loadHome(true)` 取消筛选**）；`enrichHero` 仍按"会话尝试集 + 代次号"补全豆瓣评分/简介。★**2026-10-17 订正（原文已过时）**：原文写"**列表相关 UI/逻辑已移除**（Grid / 分页预取 / 筛选面板 / SkeletonGrid）"—— 那是**第四批**的单屏状态，**已被第十二批推翻**。现状：**横幅只属「首页」**；**分类页恢复海报墙 Grid + 下拉刷新 + 翻页预取 + 筛选面板**（`ds` / `fetchList` 不是"备用"，是分类页在用的主路径）。

**已废弃（勿恢复）**：「为你推荐」chip、「立即观看」按钮、卡片圆角、首屏高度实测链路（单屏布局下横幅直接 `height('100%')`）、**首页**的列表与分页 UI、翻页预取的 `heroOffset`。
★★**切勿误删（2026-10-17 加注）**：本条废弃的是**首页**的列表；**分类页的海报墙 Grid（`HomeView.ets` L2567 起）、`onScrollIndex` 翻页预取（L2592–2598）、`FilterPanel()` 筛选面板（L2299）是第十二批定稿的现行功能**——按本节旧文字去"清理"它们会直接砍掉分类浏览。

**信息层的"立即刷新"约束（2026-10-16 第十一批）**
- 滑动切换时信息必须**就地立刻**完整显示：豆瓣数据靠 (a) 载入时**并发 3 槽位预取** + (b) `onChange` 里 `ensureHeroInfo(idx)` 划到即补；
- 信息层各文本**高度固定**（简介固定 4 行 `.height(76)`），信息块高度恒定 → 零回流、无跳动。改动信息层结构时请保持这一点。

**加载与占位（2026-10-16 第九批）**
- 首屏数据未到位时显示 `HeroSkeleton()`：与真实首屏同布局（菜单悬浮 + 底部信息占位条 + 居中指示器占位），深色媒体渐变 + 占位条呼吸；加载完成由骨架淡出 / 首屏淡入+轻微缩放衔接。
- 全屏海报的图片占位走 `PosterImage(fullscreen: true)`：深色底 + 极淡慢呼吸，**不用扫光条**（网格小卡片仍用原占位）。

**代码地图（`pages/HomeView.ets`，★行号为 2026-10-17 实测；旧表标注的"第四批后"已整体失效）**
| 位置 | 内容 |
|---|---|
| L302 | `buildHeroPicks()`：推荐位候选过滤 + `scoreOf` 打分 + 类型轮转（取 12 条） |
| L347 / L424 / L451 | `refreshHero()` / `startHeroCoverRetry()`（8s×8 轮高清补拉泵） / `retryHeroCovers()` |
| L492 / L511 / L573 / L635 | `sameHeroPicks()` / `enrichHero(seq)` / `ensureHeroInfo(idx)` / `applyHeroInfo(...)` |
| L674 | `loadingHero()`：首屏加载中（决定是否渲染骨架屏） |
| L1499 | `@Builder HeroCarousel()`：Swiper + 状态栏渐隐 + TV 焦点环（★顶部虚化已删，见第十八批 #67） |
| L1619 | `@Builder HeroSlide(m, hkey)`：**纯海报** + `TapGesture` 进详情 —— **信息层已移出**（第八批 #44） |
| L1598 / L1872 / L1889 | `prefillHeroSize()` / `isHeroFill()` / `noteHeroSize()`：四档比例适配 + 图片尺寸缓存 |
| L1918 | `@Builder HeroInfo()`：**固定信息层**（类型/年份/片名/评分/简介/指示条）；`heroCur*()` 直读 @State |
| L2012 | `@Builder HeroSkeleton()`：首屏骨架屏（第九批 #46） |
| L2075 | `@Builder HeaderStack()`：顶栏 + 分类条 |
| L2262 / L2268 | `chipTextColor()` / `chipBgColor()`（★**`onVeil()` 已删除** —— 第十四批把沉浸式/流内两套配色统一了，旧表还在列它） |
| L2299 | `@Builder FilterPanel()`：**分类页**筛选面板（第七十一批 #71 重做） |
| L2356–L2428 | `heroCur*()` 系列（L2356 起）/ `openCurHero()`（L2421）/ `heroAnnounceCur()`（L2428） |
| L2507 | `build()`：Stack(内容层 / 悬浮菜单 / 片源面板)；内含**分类页 Grid 分支**（L2567 起） |

**待办（2026-10-17 订正，详见 §7）**
1. ⏳ **旋转 / 折叠屏 / 平板观感**：海报**四档比例适配已实现**（A 近屏 / B 竖版 / C 细长 / D 方宽 + 动态遮罩 + 模糊铺底），**未逐项真机走查**；C 档（细长竖图）左右渐隐观感亦待多转几轮确认。
2. 待定 **首页「如何浏览更多」入口**：首页为单屏横幅（无纵向列表），浏览其它内容靠**分类 chip**（分类页是海报墙 Grid）、搜索、切聚合首页；是否在首页再补一个列表入口——**待产品拍板**。
3. ✅ **推荐条数与排序（已实现，本条作废）**：`buildHeroPicks()` —— 候选过滤（有海报 / 排除花絮 / 同名去重）→ `scoreOf` 打分降序（更新新鲜度 / 释出新鲜度 / 豆瓣热度 / 豆瓣评分 / 在更）→ 同类型限额 → **类型轮转**，取 **12 条**；分类 chip 即横幅的筛选器。

---

## 7. ★ 后续待办清单（统一汇总，去重排序）

> 状态标记：✅ 已完成 / 🔨 进行中 / ⬜ 待做 / ❌ 已否决或不可行 / ⏳ 已实现待真机验收
>
> **★2026-10-17 订正（第三十六批）**：本节此前把**大量已实现**的项当作待办留在表里（根源是 §7.1 那张 2026-10-15 的旧清单没有随后续批次更新），且 §7.2/§7.3 与 §7.7 之间存在自相矛盾的重复条目（例如"NewHomeView 筛选面板待迁"与"评估后不迁"同时存在）。本次**逐条对照代码实况**重排：
> - 能在代码里确认已实现的 → 移入 **§7.0**（只保留真机验收动作，不再是"功能欠账"）；
> - 已经验证闭环、无需再跟进的 → 移入 **§7.1** 并写明依据；
> - 真正**没有实现**的才留在 **§7.2**；
> - §7.3 与 §7.7 合并为 **§7.3 已否决 / 明确不做**（消除矛盾）。

### 7.0 已实现 · 仅待真机验收（设备插回即可闭环）

> 这些**不是功能欠账**——代码均已落地并编译通过，只差插上设备点一遍确认观感/时序。

| 项 | 代码依据 | 真机验收要点 |
|---|---|---|
| ✅ **复用错位（2026-10-17 真机定论，并顺手修掉一个真 bug）** | 真机 56V0225828001061「华语电影」往返滚动：**96 次复用**下 `reuse:` 日志左右**完全一致**（如 `给阿嬷的情书\|nBn2Ds… -> 给阿嬷的情书\|nBn2Ds…`）⇒ 框架在 `aboutToReuse` **之前**已更新 @Prop ⇒ 回填是**空操作**；`PosterImage reuse url backfill` **0 条** ⇒ 框架**会**更新子组件 `@Prop` | **结论**：① 旧结论"左右同名即回填有害、应删掉"**被真机证伪** —— `MovieCard` 的 `this.movie = m` **必须保留**；② 海报不会因复用而错位（PosterImage 的幂等回填保留作防御，无害）；③ 本轮**真正抓到的问题**是 `PosterImage` 的 `onComplete/onError` 在渲染期写状态（见第三十八批），**已修复并复测：报错 6 条 → 0 条** ✔ |
| ⏳ AdFilter R4 跳过 | `common/AdFilter.ets`：目录突变已从**准入条件降级为置信度加分**（L277–298） | 播《人生切割术》S1E2 到 5:58 附近应跳过广告；日志出现 `ad fallback armed: 2 段` |
| ⏳ 悬浮播放新交互 | `Player.handoffToMini()`（L529）+ 顶栏 `ic_pip` 按钮（L3576/3589）+ `MiniPlayerHost` | 返回键直退不弹窗；点迷你条恢复竖屏画面正常 |
| ⏳ 存储层优化 | `AppState`：`favCache`/`hisCache` 解析缓存 + `flushTimer`/`flushNow` 合并刷盘（L504–537）+ `migrateScoped()`（L78） | 收藏/历史增删；切后台再回来数据不丢 |
| ⏳ DialogHost 危险按钮白字 | `components/DialogHost.ets`：填充按钮文字色**先判 primary**（L100–121） | 破坏性确认弹窗：文字为白色而非红底红字 |
| ⏳ 选集网格懒加载 | `Detail.ets:1678`、`Player.ets:3428 / 4452 / 4656` 均为 `LazyForEach` + `ArrayDataSource` | 长剧（100+ 集）滑动顺滑、集数显示完整 |
| ⏳ 睡眠定时角标 + 停止后锁屏浮层 | `Player`：`sleepLeftMs`（L166）、视频区左上角标（L4366，`#33000000` + `HitTestMode.None`）、`SleepLockOverlay()`、`sleep_lock_v1` 开关 | 横屏 → 齿轮 → 「15 分钟」→ 点空白关面板 → 看左上角「定时 14:5x」淡底角标；锁屏浮层需等定时到点（全屏黑 + 大时钟 + 点击解锁） |
| ⏳ 投屏专项（P0/P1 全部） | `CastSession`：`onSeekDone`（L81）/ `reconnect()` 一键重连（L275）/ `resumeTick()` 回前台校正（L299）/ `NetConnection` 断网感知（L316） | 投屏中切集电视正常起播；seek 显示「跳转中…」；WiFi 抖动/回前台不再误报"连接中断" |
| ⏳ 片源列表宽度对齐 | `HomeView.SiteSheetBuilder()`：搜索行与列表行内边距统一 16（L1388+） | 首页换源弹层中行底色与搜索框对齐 |
| ⏳ Emby 播放解码能力 | `api/EmbyApi.ets`（直连走 `MediaSources[0].DirectStreamUrl`） | 该库媒体多为 MKV + HEVC Main10 + DTS/EAC3、4K≈23Mbps，AVPlayer 能否直接解码待实测（二期"本地编解码增强"，不依赖服务端转码） |
| ⏳ 首屏 C 档左右渐隐观感 | `HomeView`：`heroFillBand`（`'sides'` 档）+ 三层嵌套 `linearGradientBlur` | C 档（r<0.58 细长竖图）属轮播偶然项，需多转几轮观察 |
| ⏳ 旋转 / 折叠屏 / 平板观感 | 四档比例适配（A 近屏 / B 竖版 / C 细长 / D 方宽）已实现 | 单屏 Banner 随比例自适应未逐项走查 |
| ⏳ 角标重叠修复目视确认 | 第二十八批 `.align()` 误用修复 | 真机截图确认 |
| ⏳ 第五十五批两处补验 | `NewHomeView` 顶栏左右对称、`Settings`「网络」分组消失 | 代码已同步改，需切到聚合模式 / 打开设置页各看一眼（本批装机后截图只覆盖了首页） |
| ⏳ **第四十六批（影视仓移植第一期）** | §3.1 CMS 缓存 / §3.2 站点 HTTP+代理 / §3.3 LinkCheck / §3.4 失败三分类 / §2.1 自动换源 / §3.5 加密配置 / §3.6 type0 嗅探（见本文件头部批次记录） | ① 二次进同一分类 0 网络请求、下拉刷新仍出新数据；② 死站探测 5s 内沉底（连续 3 次才置底）；③ 人为断流源播放失败后 ≤10s 自动换源、集数与进度保持、最多试 3 源、设置开关可关；④ 片源列表「疑似改版」标签可一键重检；⑤ ~~设置→网络→全局代理~~（2026-11-07 功能已整体移除，不再验收）；⑥ 带 type0 解析器的配置播放时嗅探出直链（全部超时则按批次记录⑦的后备方案排查） |

### 7.1 已确认闭环 · 从待办中移除（附依据）

> 以下项此前被判为"未做/待办"，实测代码已实现，**不要再当欠账**。

| 项 | 依据 |
|---|---|
| ✅ type3 首启探测慢（原拟改"点击才加载"） | **已经是"点击才加载"**：`HomeView.probeSites()` 由片源胶囊点击触发（L2114–2116「展开即开始检测」），且有 **5 分钟会话缓存**（`PROBE_TTL_MS`）+ 滑动窗口并发。**"首启探测 46 源"的旧描述已不成立** |
| ✅ 首页（推荐页）重构 | 定稿为**单屏沉浸式横幅**（第 34 批），已真机验证通过；后续批次继续打磨（四档比例适配、动态遮罩、骨架屏） |
| ✅ 推荐条数与排序 | `buildHeroPicks()`：候选过滤（有海报/排除花絮/同名去重）→ `scoreOf` 打分降序 → 同类型限额 → 类型轮转，取 **12 条**。原 §6.5「待办 3」作废 |
| ✅ TV 遥控器焦点链（基础） | `MovieCard:89` / `SeriesCard:109` / `HomeView:1559` 均 `.focusable(true)` + 焦点视觉 + 确认键。**不是"方向键完全不可用"** |
| ✅ 搜索 P0/P1 与 P2-1/2 | 当前源优先 + 并发 10、失败源可见、会话缓存、跨源按片聚合、排序、加载更多、本地联想、边打边搜 —— 全部实现（§6.3） |
| ✅ 投屏 P0/P1 + 睡眠定时器 + 换设备不中断 | §6.2 已列全（含 `reconnect`/`seek 反馈`/`NetConnection`/`resumeTick`） |
| ✅ 迷你条原生 `Progress` | 已替换 |
| ✅ 配置源切换返回首页自动重载 | `AppStorage['configEpoch']` + `@StorageProp` 订阅 |
| ✅ type3 `parse:1` 解析器 | `ConfigParser` 解析 `parses` → `Player.resolveParseUrl`（L1442） |
| ✅ 豆瓣否定缓存误写根治 / 百科兜底 / 高清海报补拉泵 / 四档比例适配 | 第 27–34 批实现，且多数已真机验证（§149–155） |
| ✅ 搜索联想改独立浮层 | 已真机复验通过（§149–155），无需再验 |
| ✅ **第五十五批：页头去阴影 / 轮播跟手 / 分类栏回弹与渐隐 / 顶栏左右对称 / 去除全局代理** | 2026-11-07 编译通过并装机（`install bundle successfully`）；真机截图确认首页正常启动、标题与 chip 无阴影、分类栏右端渐隐、顶栏左右各约 45–50px；轮播跟手由用户真机确认可用；全库 `ProxyConf` / `setProxy` / `netProxy` / `usingProxy` **0 命中** |

### 7.2 真实待办（**确实未完成**）

> 口径：本节=「还没有做到位的事」。**没有实现的功能**（XBPQ / ImageKit / 原生组件替换等）+ **已实现但必须真机才能定论或调优的收尾**。纯"代码已实现、只差看一眼"的项在 §7.0，不要混进本节。
> ★**2026-10-17 更新**：原本节首行「复用错位定论」**已真机闭环并移入 §7.0**（结论：回填必须保留、海报不会错位；顺手修掉 `PosterImage` 渲染期报错）。

| 优先级 | 项 | 阻塞条件 / 说明 |
|---|---|---|
| 中 | **TV 遥控器焦点链收尾** | 基础已在（§7.1）；剩余**各列表/面板/设置页的焦点顺序、`reuseId` 配合、遥控器全流程走查**——需真机调优 |
| 中 | **Emby 播放解码实测** | 代码已就绪、**卡在真机**（见 §7.0） |
| 中 | **XBPQ 蜘蛛专项** | **未实现**：96 个 `csp_*` 源抽样 94 个属同一族（JSON 规则 + JS 片段），可在现有 QuickJS 宿主上加一层解释器批量点亮——**待产品拍板**（收益大、工作量中） |
| 中 | **海报解码降采样（ImageKit）** | **未实现**：需先做**基准测试**确认掉帧根因；重采样+重编码链路改动大，误用会导致海报全挂 |
| 低 | `SeriesCard.altPics()` 渲染期新建数组 | `components/SeriesCard.ets:32` 传入、`:140` 定义 → 与第三十三批 ①~④ 同类（`@Prop` 数组拷贝语义使每次重渲染被判变化）。按 §121(3)「渲染外预建」修。仅聚合首页启用（`agg_home_v1`）时触发 |
| 低 | 原生组件 P1 替换（余项） | `Menu`（播放器"更多"）/ `SegmentButton`（画幅）/ `Badge` / `SymbolGlyph` / `Marquee` |
| 低 | 播放器二级面板视觉规格统一 | 设置侧栏已统一（第 24/25 批）；投屏面板与其它自绘可再对齐 |
| 低 | Player 硬编码颜色收敛（约 87 处） | 多数是浮层固定色（规范要求浮层不跟主题），**建议随手改、不集中改** |
| 低 | 非路由 deprecation 清理 | `showToast` / `showActionMenu` / `measureTextSize` / `getRectangleById` / 音量 / `setBackgroundColor` / `Splash.replaceUrl` / `onScroll` / `on·off`——同上，随手改 |
| 低 | 无障碍字号适配 | 固定 vp 高度 vs fp 字体，未做 |
| 低 | 搜索 P2 剩余 | P2-3 跳过置底源 / P2-4 D-pad 焦点 / P2-5 拼音容错 |
| 低 | 兼容转发开关默认关 | 若发现某些源电视直连必失败，可按 `probeKind` 自动启用（`cast_compat_v1`） |
| 待定 | **AirPlay 1 视频推送** | 探测脚本 `harmony/tools/airplay_probe.py` 已产出，**待用户在自己终端跑**（本机环境拦单播 TCP） |
| 待定 | 横屏视频「转回竖屏是否跟随」 | `AUTO_ROTATION_LANDSCAPE` 的代价，二选一，**用户未最终拍板** |
| 待定 | 首页「如何浏览更多」入口 | 首页为单屏横幅，浏览其它内容靠分类 chip（分类页是海报墙 Grid）/ 搜索 / 切聚合首页；**是否在首页再补列表入口待拍板** |

### 7.3 已否决 / 明确不做（§7.4 与 §7.7 合并，勿再提）

| 项 | 理由 |
|---|---|
| ❌ 搜索历史 | 用户定稿不做 |
| ❌ 投屏电视音量控制 / 切回本机 / 音量滑条 / 静音快捷键 | 用户定稿移除 |
| ❌ 亮度/音量手势；后台播放/AVSession 播放；横屏锁屏 | 明确不做 |
| ❌ 自动跳过片头 | 仅中插广告自动跳过 |
| ❌ 电视端倍速 / 毫秒级进度一致 / HDR 原码流 | 平台不可行 |
| ❌ 画幅突变识别广告（`AdGuard`） | 方案已被用户打回并删除 |
| ❌ 车机 mDNS 嗅探工具 | 已结项（目标车机走 DLNA 即可直投） |
| ❌ 合规上架方向 | 见 §0.2 |
| ❌ `NewHomeView` 筛选面板迁 `bindSheet` | 现状是**内联展开**（非模态弹层），迁 `bindSheet` 会遮挡内容、属 UX 回退，非"统一弹窗"范畴。★**此前 §7.3 把它列为"待做"、§7.7 列为"不做"，自相矛盾，现统一为不做** |
| ⚠️ 折叠屏 / 2in1 适配（`GridRow`/`SideBarContainer`） | **非否决**，属"无设备不盲改"：需折叠屏真机走查 |
| ⚠️ 服务卡片（`FormKit` 桌面"继续观看"） | **非否决**，属"无设备不盲改"：需新增 FormExtensionAbility + form_config + 模块声明 + 卡片 UI，独立子系统 |
| ⚠️ type3 GBK 自动解码 | **非否决**，属"需先观察"：`req` 返回 `%XX%XX` 是**生态约定**（`gbkTool().decode()` 消费它）；自动解码会与主动 decode 的规则**双重解码**，须真机观察是否真有"不 decode 的源"再定 |
| ❌ 投屏「多集连播队列」 | 「自动连播下一集」已覆盖主要场景；队列需新增状态 + 面板编排，场景少、收益低 |
| ❌ 投屏「音频模式投音箱」 | **用户明确要求不做** |
| ⚠️ 源探测「分类→列表→详情」三段校验 | **非否决**，属"无设备不盲改"：会使探测更严，历史上有过**过严误杀有效源**；须真机按真实源调阈值 |
| — EPG | 价值有限，搁置中 |

### 7.4 广告类问题复现命令

```bash
# 1. 拿到 m3u8（需 Referer）
curl -sL -H "Referer: <站点域名>" "<index.m3u8>" -o ep.m3u8
# 2. 看 master 是否有多个清晰度档（多档才可能有 ABR 切换）
# 3. 看媒体清单的 DISCONTINUITY 位置 —— 成对夹住的短块就是广告
grep -n "EXT-X-DISCONTINUITY" ep.m3u8
```

### 7.5 早期会话遗留（已订正：完成项移除）

| 优先级 | 项 | 说明 |
|---|---|---|
| 低 | 固定 vp 高度 vs fp 字体 | 未做无障碍字号适配（与 §7.2 同项） |
| 低 | 2in1 窗口装饰 / 折叠屏 | 见 §7.3 |
| 待定 | AirPlay 1 视频推送 | 见 §7.2 |
| 待定 | 横屏视频「转回竖屏不跟随」的取舍 | 见 §7.2 |
| 低 | 角标重叠修复的真机确认 | 见 §7.0 末行 |
| — | 已失效的引用文档 | `交互路径核对.md`、原生合规与性能审计文档、`.workbuddy-ai/plans/` 计划文件均已不在磁盘（早前会话删除）；其结论已并入本文 §5 规范 |

> **本次从"早期遗留"中移除（已闭环）**：配置源切换后返回首页自动重载（`configEpoch`，✅ 2026-10-16）、非路由 deprecation 清理与 Player 硬编码色收敛（改归 §7.2 低优先，建议随手改）。另有 **配置源切换重载**、**`type3 parse:1`**、**迷你条 Progress** 等已闭环项统一见 §7.1。

---

## 8. 内置仓 / 源维护 / 接口管线

### 8.0 归档（2026-12-12）

用户决定：**鸿蒙版本暂不更新，整体归档**，仓库只维护 iOS。执行要点：
- `entry/`、`AppScope/`、`hvigor/`、`hvigorfile.ts`、`oh-package.json5`、`build-profile.json5`、
  `.clangd`、`.clang-tidy` 全部移入仓库根下的 `harmony-archive/`；本文档从 `harmony/HANDOFF.md`
  移到 `harmony-archive/docs/HANDOFF.md`，`harmony/docs/` 移到 `harmony-archive/docs/HarmonyDocs/`。
- **版本号停在 1.0.0 / versionCode 1000000**（用户明确鸿蒙不随 iOS 的 2.0.0 更新）。
- 归档后在**新路径**下再跑一次 `hvigor assembleHap` 才叫验证；本次只搬目录，未重装
  （DevEco Studio 不在本机 `/Applications`，环境里也没有 `DEVECO_SDK_HOME`）。
- 脚本的 root 推导已随目录调整（`docs/scripts/build.sh` 与 `docs/tools/*` 都多上提一层）。

### 8.1 内置仓与源维护（**2026-12-12 已从仓库移除**）

- **结项时删除了** `rawfile/config.json`（R18 内置 11 源）、`rawfile/merged.json`（多仓合并 18 源）、
  `rawfile/repo.json`（storeHouse 清单）。仓库定位改为「不带内容的客户端」，片源由用户自备。
- `AppState.DEFAULT_CONFIG` 已改为空串；`getBuiltinRepo()` 读不到 `repo.json` 时**返回空列表**
  （设置页据此隐藏「从内置源选择」入口，不弹错）；`loadConfig` 遇到 `builtin://` 文件缺失时
  给出「安装包里没有内置源，请改用订阅地址」的可读错误。
- 想在本机恢复内置清单：跑 `harmony/tools/test_and_merge_sources.py`（产物写到 `harmony/tools/out/`），
  再把 `merged.json` / `repo.json` 手工拷进 `rawfile/`。**不要提交进仓库。**
- **复跑脚本**：`harmony/tools/test_and_merge_sources.py`（python3 标准库）。流程：抓 3 个上游仓（心魔在线/小马线路/Ray）→ 剔除 `csp_*` → type3 相对路径绝对化 → 去重 → 并发实测（3 次重试）→ 重写 `merged.json` + `repo.json`。临时目录 `仓库根/.zcode_tmp/repos`。
- **取舍原则（用户定稿）**：内置源必须是**手机网络实测存活**的，宁可少不要死源。
- ⚠️ `R18.json:67` 的 `sdszyapi.com`（色屌丝）不是闪电的 `sdzyapi.com`，清理时勿误伤。

### 8.2 豆瓣与翻译接口管线

**标题归一化（2026-10-16 第十三批，匹配与聚合共用一套）**：`TitleKey.seriesKey()` = 主标题（去括号内容（**括号内的季标记会先取出再补回**）/ 去语种版本标记（`LANG_TAG_RE`，任意位置）/ 去季标记 / 去首尾噪词与结尾年份 / 去标点空白）；`TitleKey.seasonOf()` = 季号（0=无季）。豆瓣匹配（`DoubanMatcher`）与聚合（`AggEngine`）、首页推荐去重都走这一套，**季冲突一律否决**。改语种/版本词表就改 `TitleKey.LANG_TAG_RE` 与 `NOISE/HEAD_NOISE`。

**豆瓣（`api/DoubanApi.ets`）**：搜索用**网页版联想接口**（suggest，无严格配额）；详情用 **rexxar 接口**。★rexxar 的 match 命中后**必须二次拉取详情**（match 只给条目 id）。★**frodo api（apikey 签名版）已全量拉黑**；**rexxar 的 `/search` 有按 IP 的匿名配额且惩罚期长，已弃用**。★**否定缓存（`none:true`）写入前必须过金丝雀校验**（`CANARY_Q=庆余年`）：软限流时接口返回 200+空数组，与"确实没有"无法区分，金丝雀也空即判限流（进静默期、不写缓存）；历史误判条目由一次性迁移 `douban_negpurge_v1` 自动清理（详见第三十四批）。

**翻译（`api/TranslateApi.ets`）**：AI 通道 = pollinations 免费 GET（`text.pollinations.ai/<prompt>`，**无密钥**；约 1 请求/15s 限频，超频 402/429）→ 失败回退 MyMemory 机翻 → 双通道都失败返回空串；结果缓存 30 天。应用场景：简介翻译（豆瓣中文优先）+ 非中文标题翻译（小字显示在原名下方，不改原名）。★`gen.pollinations.ai` 需付费 key，勿用。

### 8.3 网络类排障

- 部分源站域名在开发机 DNS 解析不了 ≠ 手机上也解析不了——判断源死活要区分"引擎问题"和"网络问题"。
- 下载 GitHub 原始文件走 `https://gh-proxy.com/raw.githubusercontent.com/...` 或 jsdelivr 镜像（直连常年不通）。
- 投屏联调要求手机与开发机同网段；用户手机开 VPN 时部分源响应被改写；开发机代理（Clash TUN 等）会阻断组播/局域网 ICMP——联调投屏时注意关闭。
- 2023 年的 R18 老源大半已死，内置源必须手机网络实测存活。

---

## 9. git 与多会话注意事项

- **本工程自 2026-11-02 起为独立 git 仓库**（工程根含 `.git`，远端 **`github.com/Rodgervvv/rrvideo`** 私有仓）；旧仓库 `tvbox` 的 `feat/carlink-cast` 分支历史（type3 引擎、投屏优化等）留在旧仓库，不在本仓。
- ★**push/pull/fetch 必须走代理**，已写进**仓库级 git config**（`http.proxy`/`https.proxy` = `http://127.0.0.1:7890` + `http.version=HTTP/1.1`），直接 `git push` 即可。★**端口会变**：旧文档写的 `7897` 于 2026-11-25 实测已关闭，现在 `7890` 才通；连不上先用 `nc -z` 试两个端口。
- 提交前先看 `git status`：`.gitignore` 已覆盖构建产物 / IDE / `oh_modules`（根目录与 `entry/` 下的）。★**`build-profile.json5` 的本机签名配置改动不入库**（含本机材料路径与 DevEco 加密口令；仓库 HEAD 版是干净的）——固定做法 `git add -A && git restore --staged build-profile.json5`。★`hdc install` 失败时 exit code 仍为 0，判成功要看输出里的 `install bundle successfully`。
- **记忆位置**：Agent 侧记忆只维护 `.workbuddy/memory/` 一处（`.workbuddy-ai/` 已于 2026-10-16 去重删除，勿再双写）；人类交接看本文档即可。

---

*（本文档由 v2《交接文档.md》+《项目交接说明.md》+ 四份规划文档合并整理，原文件存于 `docs/archive/`（2026-11-28 目录收整后）。**2026-11-08 起本文件更名为 `HANDOFF.md`**；文中及历史记录里出现的「交接文档」一律指本文件。）*
