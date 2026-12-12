import { Haptic } from '../common/Haptic';
import { window, display, componentUtils } from '@kit.ArkUI';
import { taskpool } from '@kit.ArkTS';
import { filterAdConcurrent } from '../common/AdFilterTask';
import { CastKeepAlive } from '../common/CastKeepAlive';
import { media } from '@kit.MediaKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import audio from '@ohos.multimedia.audio';
import { Episode, PlayerParams, PlayGroup, Site } from '../model/Models';
import { ParseRule } from '../api/ConfigParser';
import { AppState } from '../model/AppState';
import { JsSpider } from '../spider/JsSpider';
import { Theme } from '../common/Theme';
import { Logger } from '../common/Logger';
import { QualityProbe } from '../common/QualityProbe';
import { Safe } from '../common/Safe';
import { Http, HttpReply } from '../api/Http';
import { WindowBar } from '../common/WindowBar';
import { DoubanApi, DoubanInfo } from '../api/DoubanApi';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { Want, wantAgent } from '@kit.AbilityKit';
import { SsdpDiscovery } from '../cast/SsdpDiscovery';
import { DlnaDevice } from '../cast/DlnaDevice';
import { CastDevice } from '../cast/CastTypes';
import { DlnaControl } from '../cast/DlnaControl';
import { CastSession } from '../cast/CastSession';
import { CastProxy } from '../cast/CastProxy';
import pasteboard from '@ohos.pasteboard';
import { Toast } from '../common/Toast';
import { NavStack } from '../common/NavStack';
import { SafeArea } from '../common/SafeArea';
import { AdProxy } from '../ad/AdProxy';
import { AdFilter, AdFilterResult, AdRange } from '../common/AdFilter';
import { LineProbe, LineProbeResult } from '../common/LineProbe';
import { MediaSession } from '../common/MediaSession';
import { MiniHost, MiniHostData } from '../common/MiniPlayerHost';
import { DialogCenter } from '../common/DialogCenter';
import { ArrayDataSource } from '../common/ArrayDataSource';
import { AutoSource, AutoSourceCtx } from '../common/AutoSource';
import { SnifferView } from '../parse/Sniffer';

const TAG: string = 'Player';

/** 超过该长度的清单才值得下沉（经验阈值：约 64KB，对应 500+ 分片） */
const AD_TASK_MIN_CHARS: number = 64 * 1024;
// ---- 自动跳过广告的时间常量 ----
/** 提前量：距离广告开始这么多就起跳，避免广告首帧闪一下 */
const AD_SKIP_AHEAD_MS: number = 500;
/** 落点余量：跳过用 SEEK_CLOSEST 精确落点，多给 200ms 防止停在广告末帧 */
const AD_SEEK_TAIL_MS: number = 200;
/** 单调守卫：前跳收益不足这么多就当"已经播过去了"，只标已处理、绝不回跳 */
const AD_MIN_GAIN_MS: number = 1000;
/** 跳过胶囊的显示时长（可点，必须明显长于 Toast 的 1.8s） */
const AD_TIP_MS: number = 4000;

function fmtTime(ms: number): string {
  const totalSec = Math.floor(ms / 1000);
  const s = totalSec % 60;
  const m = Math.floor(totalSec / 60) % 60;
  const h = Math.floor(totalSec / 3600);
  const mm = m < 10 ? `0${m}` : `${m}`;
  const ss = s < 10 ? `0${s}` : `${s}`;
  if (h > 0) {
    return `${h}:${mm}:${ss}`;
  }
  return `${mm}:${ss}`;
}

/** 睡眠定时预设（分钟，0 = 关闭） */
const SLEEP_PRESETS: number[] = [0, 15, 30, 60];
const SLEEP_LABELS: string[] = ['关闭', '15 分钟', '30 分钟', '60 分钟'];
/** 画幅档位标签（与 ratioMode 0..3 一一对应） */
const RATIO_LABELS: string[] = ['适应', '16:9', '4:3', '拉伸'];

@Component
export struct Player {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;
  private navParam: PlayerParams | undefined = undefined; // 由 NavDestination.onReady 写入
  @State title: string = '';
  @State playing: boolean = false;
  @State curMs: number = 0;
  @State durMs: number = 0;
  @State statusText: string = '准备中...';
  @State hasError: string = '';
  @State landscape: boolean = false;
  @State controlsVisible: boolean = true;
  @State epIndex: number = 0;
  @State episodes: Episode[] = [];
  /**
   * 选集网格懒加载数据源（竖屏选集 + 横屏选集面板共用）。
   * ★两处原本都是 Grid + ForEach：会一次性构建全部 GridItem，长剧（100~400 集）
   *   打开选集面板时明显卡顿且内存高；改 LazyForEach 后只构建可视区 + cachedCount。
   */
  private epDs: ArrayDataSource<Episode> = new ArrayDataSource<Episode>();
  @State buffering: boolean = false;
  @State vol: number = 0; // 系统媒体音量百分比 0-1（只读显示，不可在此调整）
  private volumeMgr: audio.AudioVolumeManager | null = null;
  private pSiteKey: string = '';
  private pVodId: string = '';
  private pVodName: string = '';
  private pPlayFlag: string = '';
  private poster: string = '';       // 影片海报（系统播控媒体卡元数据）
  private mediaMetaKey: string = ''; // 已推送元数据的键（片+集+标题），避免重复推送
  private mediaPushAt: number = 0;   // 系统播控状态推送节流时间戳（播放中每 10s 兜底一次）
  // type3 JS 源：非空时表示播放地址要经蜘蛛 play() 解析
  private jsSite: Site | null = null;
  /** §2.1 自动换源状态：同一地址只自动换一次；会话尝试上限在 AutoSource 内 */
  private autoSrcBusy: boolean = false;
  private autoSrcTriedUrl: string = '';
  /** §2.1 起播看门狗：8s 无帧触发自动换源（自动连播/慢网误伤由 AutoSource 护栏兜底） */
  private startWatchdog: number = -1;
  /** §3.6 网页嗅探（type 0 解析器）：sniffTarget 非空时挂载屏幕外 SnifferView */
  @State sniffTarget: string = '';
  private sniffSeq: number = 0;
  private sniffResolve: ((url: string) => void) | null = null;
  private jsHeaders: Record<string, string> | null = null;
  @State ratioMode: number = 0; // 0适应(真实比例) 1=16:9 2=4:3 3=拉伸
  @State videoW: number = 0;
  @State videoH: number = 0;
  @State landW: number = 0;
  @State landH: number = 0;
  @State portW: number = 0;
  @State barsShown: boolean = false; // 横屏下系统条是否可见（与控制层同步）
  @State statusBarH: number = 0; // 避让补偿（vp）
  @State navH: number = 0;
  @State speedIdx: number = 0; // 倍速档位（见 SPEEDS，0 = 1.0x 常速）
  @State showEpPanel: boolean = false; // 横屏选集/换线路面板
  @State groupIdx: number = 0; // 当前播放组
  private allGroups: PlayGroup[] = [];
  // 换线路（播放组切换）：保持当前集与进度
  @State showLinePanel: boolean = false; // 竖屏「换线路」底部弹层
  @State lineStatMs: number[] = [];      // 各线路探测耗时（-2=未测 / -1=不可用 / ≥0=ms）
  @State lineStatRes: string[] = [];     // 各线路探测清晰度（''=未识别）
  private lineProbeSeq: number = 0;      // 探测代次（关闭/重开面板作废旧回调）
  private lineSwitchMs: number = -1;     // 换线路待续播位置（prepared 后跳转；-1=无）
  @State resumeHint: string = ''; // 续播提示
  private resumeAfterForeground: boolean = false; // 切后台前在播 → 回前台自动续播
  private doubanTotal: number = 0; // 豆瓣总集数（只读缓存；0 = 无数据）
  @State videoCodec: string = ''; // 视频编码（轨道信息）
  @State audioCodec: string = ''; // 音频编码
  @State subtitleCount: number = 0; // 内嵌字幕轨数量
  @State fps: number = 0; // 视频帧率
  @State audioTracks: number[] = []; // 音轨 track_index 列表（>1 时显示切换）
  @State subTracks: number[] = []; // 字幕轨 track_index 列表（>0 时显示开关）
  @State audioSel: number = 0; // 当前音轨序号（audioTracks 下标）
  @State subSel: number = -1; // 当前字幕序号（-1=关闭）
  private gestureMode: string = ''; // '' | 'seek'
  private seekBaseMs: number = 0;
  private seekTargetMs: number = 0;
  private speedBoost: boolean = false; // 长按临时倍速
  private srcSeq: number = 0; // startSource 竞态防护
  private errRetried: boolean = false; // 当前源已自动重连过一次
  private seekBuffering: boolean = false; // seek 后的加载期（部分源不发缓冲事件，靠 timeUpdate/看门狗兜底）
  private seekWatchdog: number = -1;
  private resumeKey: string = '';
  private lastSaveMs: number = 0;

  // 投屏
  @State showCastPanel: boolean = false;  @State casting: boolean = false; // 已建立投屏会话
  @State castScanning: boolean = false;
  @State castDevices: CastDevice[] = [];
  @State castError: string = '';
  @State castDeviceName: string = ''; // 当前投屏设备名
  @State castState: string = ''; // 电视端传输状态
  @State castPosMs: number = 0; // 电视端进度（插值）
  @State castDurMs: number = -1; // 电视端时长
  private ssdp: SsdpDiscovery = new SsdpDiscovery();
  private castSession: CastSession = new CastSession();
  private castProxy: CastProxy = new CastProxy();

  // 自动跳过广告（两层）：
  //   第一层 adProxy —— 本机回环代理改写 m3u8、直接剔除广告分片（无缝，看不到广告）
  //   第二层 兜底 seek —— 代理不可用时，抓清单算广告区间，播放到区间自动前跳
  private adProxy: AdProxy = new AdProxy();
  private adSkipOn: boolean = true;      // 开关（onEnter 从 AppState 读）
  private proxyActive: boolean = false;  // 本次播放是否真的走了广告过滤代理
  private adIntervals: AdRange[] = [];   // 兜底 seek 用的广告区间（原始时间轴）
  private adCache: Map<string, AdRange[]> = new Map<string, AdRange[]>(); // 会话内清单缓存（url → 区间，空数组=干净）
  private adHandled: boolean[] = [];     // 各区间是否已跳过（去重，防 seek 风暴）
  private adCooldown: number = 0;        // seek 冷却截止时刻（防抖）
  private adSeekCount: number = 0;       // 本次播放已跳次数（上限保护）
  private adDisabled: boolean = false;   // 本集兜底 seek 失败后禁用，防循环
  private adToastShown: boolean = false; // 代理路径的提示只弹一次
  private adSuppressed: boolean[] = [];  // 用户点了「撤销」的区间：本集内不再自动跳
  private adRetried: boolean = false;    // 代理失败后已用上游直连重试过（每集一次）
  private upstreamUrlResolved: string = ''; // 当前源的上游真实地址（代理失败降级重试用）
  // 广告跳过胶囊（自绘，取代原来的 Toast）
  @State adTipVisible: boolean = false;
  @State adTipSec: number = 0;
  private adTipIdx: number = -1;         // 胶囊对应的区间下标（撤销用）
  private adTipTimer: number = -1;       // 自动隐藏定时器
  private adHitIdx: number = -1;         // 起播前定位命中的下标（没有则 -1）
  private adSkipAt: number = 0;          // 上次读开关的时刻（1s 节流）
  @State castCompat: boolean = false; // 兼容转发（防盗链源）
  private castPanelAt: number = 0; // 面板打开时刻（防点击穿透立即关闭）
  @State castDragging: boolean = false; // 拖投屏进度条时暂停刷新
  @State castSeekPending: boolean = false; // 投屏 seek 校验中（控制条显示"跳转中…"）
  private castStopping: boolean = false; // 退出投屏进行中（防连点；stopCast 现在是"立即返回 + 后台收尾"）
  @State castPanelDragY: number = 0; // 投屏面板拖拽下移量（拖拽柄下拖关闭用）
  @State sleepLeftMs: number = 0; // 睡眠定时剩余毫秒（0 = 关闭）
  @State showSetPanel: boolean = false; // 全屏右侧「设置」侧边栏（画幅/定时/选集）
  private setPanelOpenAt: number = 0; // 面板打开时刻：短时点击守卫（见 setPanelTappable）
  private sleepTimer: number = -1;
  private lockTimer: number = -1; // 应用内锁屏的时钟刷新
  @State sleepPresetIdx: number = 0; // ★必须是 @State（用户报障："点了定时按钮选中态不切换"——普通字段不驱动 UI）
  @State sleepLock: boolean = false; // 停止后自动锁屏（持久化；见 initSleepLock）
  @State epGridOpen: boolean = false; // 选集：是否展开全部集数（收起时只显示"当前集所在行"）
  @State lockedBySleep: boolean = false; // 应用内锁屏浮层显示中
  @State lockClock: string = ''; // 锁屏浮层上的大时钟文本
  private castUiTimer: number = -1; // 投屏中 1s 刷新进度显示
  private lastScanAt: number = 0; // 上次设备扫描时刻（面板列表新鲜度）
  private prescanTried: boolean = false; // 进播放页后的后台预扫描只做一次
  @State castConnecting: string = ''; // 正在连接的设备 udn（卡片显示 spinner、防重复点击）
  private castAutoRetried: boolean = false; // 本次会话是否已自动重连过一次（只重连一次，避免死循环）

  // 拖动进度预览（B站式）：拖动时气泡显示目标时间/总时长；本机播放用第二个
  // 解码器渲染目标帧（片源无服务端雪碧图，只能客户端 seek 出帧），失败降级为纯时间
  @State previewShow: boolean = false; // 气泡显示中
  @State previewMs: number = 0; // 拖动目标时间点
  @State previewX: number = 0; // 气泡中心 x（相对视频盒，vp）
  @State previewUp: number = 100; // 气泡底边距"视频盒底边"的上浮量（vp；实测滑块后回填）
  @State previewHasFrame: boolean = false; // 预览帧已渲染
  @State previewFromGesture: boolean = false; // true=画面横滑触发（气泡居中）；false=进度条（贴进度条上方）
  @State seekDragging: boolean = false; // 进度条拖动中（冻结 Slider 的 value 绑定）
  @State dragMs: number = 0; // 拖动期间的滑块值
  /**
   * 已发起、尚未被播放器确认的 seek 目标（-1 = 无）。
   * 拖动放手后滑块应**立即去到目标位**并进入加载，而不是先弹回旧进度再跳
   * （用户实测反馈）。播放器恢复推帧（timeUpdate）即清除；seek 失败时清除以回弹。
   */
  @State pendingSeekMs: number = -1;
  private seekFromMs: number = 0; // 本次 seek 前的位置：失败回滚用
  @State portraitFull: boolean = false; // 竖屏视频的全屏态：方向不变、视频撑满整屏
  private controlBarH: number = 92; // 控制条总高（vp，onAreaChange 实测回填）
  private previewPlayer: media.AVPlayer | null = null;
  private previewXcController: XComponentController = new XComponentController();
  private previewSurfaceId: string = '';
  private previewSeq: number = 0; // 会话代号（结束/换源后作废在途流程）
  private previewDebounce: number = -1; // 拖动中的 seek 防抖
  private previewReleaseTimer: number = -1; // 拖完延迟释放解码器（连续拖动可复用）
  private playUrlResolved: string = ''; // applySource 后的真实播放地址
  private playHeadersResolved: Record<string, string> | null = null; // 对应请求头

  // 倍速档位：1.0 / 1.25 / 1.5 / 1.75 / 2.0（此前漏了 1.5x）
  private static readonly SPEEDS: media.PlaybackSpeed[] = [
    media.PlaybackSpeed.SPEED_FORWARD_1_00_X,
    media.PlaybackSpeed.SPEED_FORWARD_1_25_X,
    media.PlaybackSpeed.SPEED_FORWARD_1_50_X,
    media.PlaybackSpeed.SPEED_FORWARD_1_75_X,
    media.PlaybackSpeed.SPEED_FORWARD_2_00_X
  ];
  private static readonly SPEED_LABELS: string[] = ['1.0x', '1.25x', '1.5x', '1.75x', '2.0x'];
  private url: string = '';
  private player: media.AVPlayer | null = null;
  private xcController: XComponentController = new XComponentController();
  private surfaceId: string = '';
  private wantPlay: boolean = false;
  /** 投屏解析结果：投屏中本机只解析不加载，这个地址直接投给电视（见 startSource 投屏早退分支） */
  private castResolvedUrl: string = '';
  private handedOff: boolean = false; // 已移交迷你悬浮：aboutToDisappear 走轻清理（不释放播放器/会话）
  /** 页面级转场：1=正常，0=完全隐去。迷你条↔播放页互切时做淡入淡出，制造连续感 */
  @State pageFade: number = 1;
  private hideTimer: number = -1;
  private win: window.Window | null = null;
  // 播放页是否处于活动状态：windowSizeChange 监听挂在共享窗口上，
  // 退出播放页后必须靠这个守卫让它失效，否则会继续动全局系统条
  private playerActive: boolean = false;
  private sizeListenerOn: boolean = false; // windowSizeChange 只注册一次，避免重复累积

  // 由 NavDestination.onShown 调用（参数已在 onReady 写入 navParam）
  private onEnter(): void {
    this.playerActive = true;
    this.initSleepLock(); // 读持久化的"停止后自动锁屏"开关
    this.castCompat = AppState.castCompat();
    this.adSkipOn = AppState.adSkip();
    this.adSkipAt = Date.now();
    if (!this.adSkipOn) {
      this.adIntervals = [];
      this.adHandled = [];
      this.adSuppressed = [];
    }
    // 系统播控接入：每次显示都重申（幂等：会话已存在则复用、回调重指向本页）
    this.setupMediaSession();
    // 投屏中回前台：恢复因切后台停掉的 UI 刷新；并做一次位置校正
    // （息屏较久被系统冻结时轮询停止、baseAt 陈旧 → 亮屏后位置会跳）
    if (this.casting) {
      this.startCastUiTimer();
      if (this.castSession !== null) {
        this.castSession.resumeTick();
      }
    }
    // 回前台重申：代理需随播放存活（切后台可能被系统回收），异常时兜底重启。
    // 不能无条件 start——非 HLS / 开关关闭时本就不该有代理在跑。
    if (this.adSkipOn && this.proxyActive && this.player !== null && !this.adProxy.isRunning()) {
      this.adProxy.start().catch(() => {});
    }
    // 重新显示时按当前状态重申。**不能无条件 restoreSystemBars()**：
    // 全屏播放切后台再回来会因此闪出并留下系统状态栏（用户报障）。
    if (this.landscape) {
      this.reassertLandscape();
    } else if (this.portraitFull) {
      const w = this.win;
      if (w !== null) {
        w.setWindowSystemBarEnable(this.controlsVisible ? ['status', 'navigation'] : []).catch(() => {});
      }
    } else {
      // 非沉浸态才兜底恢复（异常退出可能遗留隐藏状态）
      this.restoreSystemBars();
    }
    // ★控制层仍可见时必须重新计时：否则重申出来的系统条不会自动隐藏，会一直留着
    if (this.controlsVisible && this.fullScreenUi()) {
      this.scheduleHide();
    }
    // 切后台前正在本机播放：回前台自动续播（onPageHide 已暂停）
    if (this.resumeAfterForeground && this.player !== null && !this.casting) {
      this.resumeAfterForeground = false;
      this.player.play().catch(() => {});
    }
    // 后台预扫描投屏设备：等页面安定后悄悄扫一轮，面板打开即可秒出列表
    if (!this.prescanTried) {
      this.prescanTried = true;
      setTimeout(() => {
        if (!this.casting && !this.showCastPanel && this.castDevices.length === 0 && !this.ssdp.isActive()) {
          this.startCastScan(true);
        }
      }, 3000);
    }
    // 已在播放（后台切回/页面重显）：保持状态，不重复初始化
    if (this.player !== null) {
      return;
    }
    const p = this.navParam;
    if (p === null || p === undefined) {
      this.hasError = '参数错误';
      return;
    }
    // ★从迷你悬浮条恢复：接管全局播放器/投屏会话（不重新创建、不重新起播）
    if (p.fromMini && MiniHost.active && this.adoptMiniSession()) {
      // 转场：页面从"迷你条收起"的反向淡入 + 微放大，两个状态视觉上连成一次动作
      this.pageFade = 0;
      setTimeout(() => {
        this.pageFade = 1;
      }, 20);
      return;
    }
    // ★新视频挤占：释放旧悬浮实例（进度已自动保存，随后走正常新建流程）
    if (MiniHost.active) {
      MiniHost.dispose();
    }
    if (Safe.str(p.url).length === 0) {
      this.hasError = '没有可播放的地址';
      return;
    }
    this.initVolumeWatcher();
    // 记忆续播 key：源_影片_集序号
    this.pSiteKey = Safe.str(p.siteKey);
    this.pVodId = Safe.str(p.vodId);
    this.pVodName = Safe.str(p.vodName);
    this.pPlayFlag = Safe.str(p.playFlag);
    this.poster = Safe.str(p.poster);
    const site = AppState.findSite(this.pSiteKey);
    this.jsSite = site !== null && JsSpider.canRun(site) ? site : null;
    this.resumeKey = `${this.pSiteKey}_${this.pVodId}_${Safe.num(p.episodeIndex, 0)}`;
    const dinfo = DoubanApi.cachedOnly(this.pSiteKey, this.pVodId);
    this.doubanTotal = dinfo !== null && dinfo.isTv ? dinfo.episodesCount : 0;
    this.lastSaveMs = 0;
    this.title = Safe.str(p.title);
    this.url = Safe.str(p.url);
    this.episodes = Player.toEpisodes(p.episodes);
    this.syncEpDs();
    this.epIndex = Safe.num(p.episodeIndex, 0);
    this.allGroups = p.groups !== undefined && p.groups !== null ? p.groups : [];
    this.groupIdx = Safe.num(p.groupIndex, 0);
    this.setupWindow();
    this.createPlayer();
  }

  // ===== 系统播控（媒体控制中心）接入：元数据/状态推送 + 系统侧控制转发 =====

  /** 进入页面初始化（幂等）：注册控制回调 + 创建会话 + 首次推送 */
  private setupMediaSession(): void {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      MediaSession.onPlay = () => {
        this.mediaPlay();
      };
      MediaSession.onPause = () => {
        this.mediaPause();
      };
      MediaSession.onStop = () => {
        this.mediaPause(); // 系统"停止"按暂停处理：不退出播放页（退出由用户显式操作）
      };
      MediaSession.onSeek = (ms: number) => {
        this.mediaSeekTo(ms);
      };
      MediaSession.onNext = () => {
        if (this.canNext()) {
          this.switchEpisode(this.epIndex + 1);
        }
      };
      MediaSession.onPrev = () => {
        if (this.canPrev()) {
          this.switchEpisode(this.epIndex - 1);
        }
      };
      MediaSession.start(ctx);
      this.pushMediaMeta(true);
    } catch (e) {
      Logger.error(TAG, `setupMediaSession: ${(e as Error).message}`);
    }
  }

  // 系统播控"播放"（投屏中作用于电视）
  private mediaPlay(): void {
    if (this.casting) {
      this.castSession.play().catch(() => {});
      return;
    }
    const p = this.player;
    if (p !== null && p.state !== 'playing') {
      p.play().catch(() => {});
    }
  }

  // 系统播控"暂停"（投屏中作用于电视）
  private mediaPause(): void {
    if (this.casting) {
      this.castSession.pause().catch(() => {});
      return;
    }
    const p = this.player;
    if (p !== null && p.state === 'playing') {
      p.pause().catch(() => {});
    }
  }

  // 系统播控"拖进度"（投屏中作用于电视）
  private mediaSeekTo(ms: number): void {
    const target = Math.max(0, Math.round(ms));
    if (this.casting) {
      this.castPosMs = target;
      this.castSession.seek(target).catch(() => {});
      return;
    }
    const p = this.player;
    if (p !== null && this.durMs > 0) {
      const t = Math.min(target, this.durMs);
      try {
        p.seek(t, media.SeekMode.SEEK_PREV_SYNC);
        this.curMs = t;
        this.lastSaveMs = t;
      } catch (e) {
        Logger.error(TAG, `mediaSeekTo: ${(e as Error).message}`);
      }
    }
  }

  /** 元数据推送（标题/海报/时长/集变化时；键去重，重复调用无害） */
  private pushMediaMeta(force: boolean = false): void {
    if (!MediaSession.isOn()) {
      return;
    }
    const key = `${this.pSiteKey}_${this.pVodId}_${this.epIndex}_${this.title}`;
    if (!force && key === this.mediaMetaKey) {
      return;
    }
    this.mediaMetaKey = key;
    const dur = this.casting && this.castDurMs > 0 ? this.castDurMs : this.durMs;
    MediaSession.setMeta(this.title, this.poster, dur, `${this.pSiteKey}_${this.pVodId}_${this.epIndex}`);
  }

  /** 播放状态/进度推送（10s 节流兜底；关键状态变化 force）。投屏时以电视端为准 */
  private pushMediaState(force: boolean = false): void {
    if (!MediaSession.isOn()) {
      return;
    }
    const now = Date.now();
    if (!force && now - this.mediaPushAt < 10000) {
      return;
    }
    this.mediaPushAt = now;
    let playing = this.playing;
    let pos = this.curMs;
    let dur = this.durMs;
    if (this.casting) {
      playing = this.castSession.isPlaying();
      pos = this.castSession.positionMs();
      dur = this.castDurMs > 0 ? this.castDurMs : this.durMs;
    }
    MediaSession.setState(playing, pos, dur);
  }

  // 后台切回时重申全屏状态（横屏方向/系统条随控制层显隐；竖屏全屏不转方向）
  reassertLandscape(): void {
    const w = this.win;
    if (w === null) {
      return;
    }
    if (this.landscape) {
      // 横屏全屏：重申「横屏跟随」，而不是锁死单一横屏方向
      w.setPreferredOrientation(window.Orientation.AUTO_ROTATION_LANDSCAPE).catch(() => {});
    } else if (this.portraitFull) {
      // 竖屏全屏：方向不变
      w.setPreferredOrientation(window.Orientation.PORTRAIT).catch(() => {});
    }
    w.setWindowSystemBarEnable(this.controlsVisible ? ['status', 'navigation'] : []).catch(() => {});
    if (this.controlsVisible) {
      this.applyBarColorsForOrientation();
    }
  }

  // 路由参数跨边界后剧集字段可能缺失，归一化为完整 Episode
  private static toEpisodes(src: Episode[] | undefined | null): Episode[] {
    const out: Episode[] = [];
    if (src === undefined || src === null) {
      return out;
    }
    for (let i = 0; i < src.length; i++) {
      const e = src[i];
      if (e === null || e === undefined) {
        continue;
      }
      out.push(new Episode(Safe.str(e.name), Safe.str(e.url)));
    }
    return out;
  }

  /** 选集网格数据源同步：episodes 变化后必须调用（竖屏/横屏两处网格共用同一数据源） */
  private syncEpDs(): void {
    this.epDs.replaceAll(this.episodes);
  }

  // 原生返回键接管（由 NavDestination.onBackPressed 调用）：按"逐层退出"处理——
  // 先收面板 → 再退全屏 → 竖屏下弹"悬浮/退出"选择（用户定稿 2026-10-15）
  private handleBack(): boolean {
    // 全局对话框打开时，返回键只关对话框（对话框宿主在 Index 顶层，收不到 NavDestination 的返回）
    if (DialogCenter.isOpen()) {
      DialogCenter.close();
      return true;
    }
    if (this.showCastPanel) {
      this.showCastPanel = false;
      return true;
    }
    if (this.showSetPanel) {
      this.showSetPanel = false;
      return true;
    }
    if (this.showEpPanel) {
      this.showEpPanel = false;
      return true;
    }
    // ★沉浸态（横屏 / 竖屏全屏）下先退出全屏回竖屏播放（全屏返回不弹选择——用户定稿）
    if (this.landscape || this.portraitFull) {
      this.showSetPanel = false;
      this.setLandscape(false);
      return true;
    }
    // ★竖屏（非全屏）：直接退出播放（2026-10-15 用户定稿）。
    //   悬浮播放改为顶栏常驻按钮主动触发（一点即走，无二次确认）。
    this.exitPlayer();
    return true;
  }

  // ===== 应用内悬浮（迷你播放条）：移交 / 恢复接管 =====

  // 悬浮播放：把播放器/投屏会话交给全局宿主，缩小到底部（播放不中断）
  private handoffToMini(): void {
    const cs = this.casting ? this.castSession : null;
    const p = this.player;
    if (p === null && cs === null) {
      this.exitPlayer(); // 无活跃播放（异常态）：直接退出
      return;
    }
    if (cs !== null) {
      // 投屏移交：进度落盘；页面 UI 定时器/保活停掉（宿主轮询显示，前台无需保活）
      this.castPosMs = this.castSession.positionMs();
      if (this.resumeKey.length > 0) {
        const dur = this.castSession.durationMs > 0 ? this.castSession.durationMs : this.durMs;
        if (dur > 0) {
          AppState.setResume(this.resumeKey, this.castPosMs, dur);
        }
      }
      this.stopCastUiTimer();
      // ★不释放长时任务：投屏会话仍在（交给 MiniHost 悬浮），任务由 CastKeepAlive 单例延续
    } else if (p !== null) {
      // 本机移交：以播放器真实进度落盘
      this.curMs = Math.max(0, p.currentTime > 0 ? p.currentTime : this.curMs);
      this.durMs = p.duration > 0 ? p.duration : this.durMs;
      if (this.resumeKey.length > 0 && this.durMs > 0) {
        AppState.setResume(this.resumeKey, this.curMs, this.durMs);
      }
    }
    MiniHost.handoff(p, cs, this.buildMiniData());
    // 页面实例保活：换集后画面继续从迷你条输出（surface 同步通道）
    MiniHost.pageRef = this;
    MiniHost.surfaceSink = (id: string) => {
      this.surfaceId = id;
    };
    this.handedOff = true;
    // 转场：页面先淡出收缩，迷你条同时上移淡入 → 读作同一画面"收进横条"再"展开"
    this.pageFade = 0;
    setTimeout(() => {
      NavStack.pop();
    }, 260);
  }

  private buildMiniData(): MiniHostData {
    const d = new MiniHostData();
    d.title = this.title;
    d.poster = this.poster;
    d.url = this.url;
    d.playing = this.playing;
    d.curMs = this.curMs;
    d.durMs = this.durMs;
    d.epIndex = this.epIndex;
    d.resumeKey = this.resumeKey;
    d.pSiteKey = this.pSiteKey;
    d.pVodId = this.pVodId;
    d.pVodName = this.pVodName;
    d.pPlayFlag = this.pPlayFlag;
    d.groupIdx = this.groupIdx;
    d.episodes = this.episodes;
    d.groups = this.allGroups;
    d.castDeviceName = this.castDeviceName;
    d.castPosMs = this.castPosMs;
    d.castDurMs = this.castDurMs;
    d.ratioMode = this.ratioMode;
    d.videoW = this.videoW;
    d.videoH = this.videoH;
    return d;
  }

  // 从迷你条恢复：接管全局播放器与会话（不重新创建/不重新起播）
  private adoptMiniSession(): boolean {
    const p = MiniHost.player;
    const cs = MiniHost.castSession;
    if (p === null && cs === null) {
      return false;
    }
    const d = MiniHost.data;
    // 播放上下文恢复（与 onEnter 正常路径同构）
    this.pSiteKey = d.pSiteKey;
    this.pVodId = d.pVodId;
    this.pVodName = d.pVodName;
    this.pPlayFlag = d.pPlayFlag;
    this.poster = d.poster;
    this.title = d.title;
    this.url = d.url;
    this.episodes = d.episodes;
    this.syncEpDs();
    this.epIndex = d.epIndex;
    this.allGroups = d.groups;
    this.groupIdx = d.groupIdx;
    this.resumeKey = d.resumeKey;
    this.curMs = Math.max(0, d.curMs);
    this.durMs = d.durMs;
    // ★画幅状态恢复：videoW/H 只由 videoSizeChange 事件填充，恢复时事件不会重发；
    //   不还原就会归零 → videoAspect() 回退 16:9 → 非 16:9 视频被拉伸
    //   （而 ratioMode 仍是"适应"，表现为"选项没变但画面变拉伸"）。
    this.ratioMode = d.ratioMode;
    this.videoW = d.videoW;
    this.videoH = d.videoH;
    const site = AppState.findSite(this.pSiteKey);
    this.jsSite = site !== null && JsSpider.canRun(site) ? site : null;
    const dinfo = DoubanApi.cachedOnly(this.pSiteKey, this.pVodId);
    this.doubanTotal = dinfo !== null && dinfo.isTv ? dinfo.episodesCount : 0;
    this.lastSaveMs = this.curMs;
    this.initVolumeWatcher();
    this.setupWindow();
    if (cs !== null) {
      // 投屏恢复：接管会话（轮询在会话内部持续），重建回调/UI 定时器/保活
      this.castSession = cs;
      this.casting = true;
      this.castDeviceName = d.castDeviceName;
      this.castState = cs.state;
      this.castPosMs = cs.positionMs();
      this.castDurMs = d.castDurMs;
      this.playing = cs.isPlaying();
      this.bindCastSessionCallbacks();
      this.startCastUiTimer();
      // 从悬浮恢复：长时任务由 CastKeepAlive 单例持有，acquire 幂等（已持有则无操作）
      this.startKeepAlive();
      if (p !== null) {
        this.player = p;
        this.bindPlayerEvents(p);
      }
    } else if (p !== null) {
      // 本机恢复：接管播放器（事件回调以本页实例覆盖旧实例，旧实例从此静默）
      this.player = p;
      this.curMs = Math.max(0, p.currentTime > 0 ? p.currentTime : d.curMs);
      this.durMs = p.duration > 0 ? p.duration : d.durMs;
      this.playing = p.state === 'playing';
      this.statusText = '';
      this.bindPlayerEvents(p);
    }
    // ★重绑 surface 到本页大窗（与 XComponent.onLoad 互为兜底，覆盖两种时序）：
    //   ① onLoad 先于接管（本页 surface 已就绪，播放器还在迷你条小窗上）→ 这里换绑；
    //   ② 接管先于 onLoad → onLoad 里换绑。
    // 少了任一条都会出现"页面黑屏但有声音"（surface 仍指向已销毁的小窗）。
    const bp = this.player;
    if (bp !== null && this.surfaceId.length > 0 && bp.state !== 'idle' && bp.state !== 'released') {
      bp.surfaceId = this.surfaceId;
      Logger.info(TAG, `rebind surface on adopt (state=${bp.state})`);
    }
    // 宿主让位（不释放实例、不停系统播控）
    MiniHost.clearAfterRestore();
    this.pushMediaMeta(true);
    this.pushMediaState(true);
    return true;
  }


  // 由 NavDestination.onHidden 调用（切后台、被覆盖、退出页面都会触发）
  private onLeave(): void {
    // 应用内锁屏浮层：离开播放页即收起（其时钟定时器一并清掉）
    if (this.lockedBySleep) {
      this.unlockByTap();
    }
    // ★已移交迷你悬浮：播放由宿主接管，此处不得暂停（防误停悬浮播放）
    if (this.handedOff) {
      return;
    }
    // 切后台/被覆盖时不重置方向与系统条：回前台由 EntryAbility.onForeground 按
    // AppState.playerImmersive 显式重申（★onShown→onEnter 也会跑，但
    // NavDestination.onShown 在前后台切换时并不触发，真正兜底的是 onForeground）；
    // 页面真正退出由 aboutToDisappear 统一还原
    if (this.player !== null) {
      // 记住"后台前正在播"：回前台自动续播（用户主动暂停的不续）
      this.resumeAfterForeground = this.playing;
      const p = this.player;
      p.pause().catch(() => {});
    }
    // 投屏中切后台：停掉 UI 刷新定时器（后台看不到界面，且系统会对后台定时器限频）。
    // 轮询由 CastSession 自己维持、进度照常累计；回前台由 onEnter 恢复 UI 显示。
    if (this.casting) {
      this.stopCastUiTimer();
    }
  }

  aboutToDisappear(): void {
    this.clearHideTimer();
    AutoSource.cancel(); // 退出播放页：作废在途自动换源流水线（回调不再触碰本页状态）
    this.cancelStartWatch();
    if (this.sniffResolve !== null) {
      this.sniffResolve(''); // 挂起的网页嗅探立即结案，防止 Promise 泄漏
      this.sniffResolve = null;
      this.sniffSeq++;
      this.sniffTarget = '';
    }
    if (this.lockTimer >= 0) {
      clearInterval(this.lockTimer);
      this.lockTimer = -1;
    }
    this.applyKeepScreenOn(false); // 兜底释放常亮（正常路径已在 paused/completed 释放）
    this.releasePreviewPlayer();
    // 停止设备发现（移交/退出都做）
    this.ssdp.stop().catch(() => {});
    // 退出前保存进度（移交时已在 handoffToMini 落盘，避免用冻结值覆盖）
    if (!this.handedOff && this.resumeKey.length > 0 && this.durMs > 0) {
      AppState.setResume(this.resumeKey, this.curMs, this.durMs);
    }
    // 还原屏幕方向（横屏锁定只作用于播放页；系统手势返回也走这里）
    const w = this.win;
    if (w !== null) {
      this.restoreOrientation();
    }
    this.restoreSystemBars();
    // ★退出播放页必须复位沉浸态标志：否则 fullScreenUi() 仍为真，
    // 窗口尺寸变化 / 自动隐藏逻辑会在首页、设置页继续隐藏全局系统条
    //（用户报障：非全屏使用时状态栏与导航条消失）
    this.playerActive = false;
    this.landscape = false;
    this.portraitFull = false;
    AppState.playerImmersive = false;
    this.clearHideTimer();
    this.clearSleep(); // 睡眠定时：退出播放页即取消（避免定时器泄漏）
    // 退出播放页：系统条内容色恢复为主题配色（进入时被强制为白色）
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      WindowBar.apply(ctx, WindowBar.isDarkConfig(ctx));
    } catch (e) {
      Logger.error(TAG, `restore bar colors: ${(e as Error).message}`);
    }
    if (this.volumeMgr !== null) {
      try {
        this.volumeMgr.off('volumeChange');
      } catch (e) {
        Logger.error(TAG, `off volumeChange: ${(e as Error).message}`);
      }
      this.volumeMgr = null;
    }
    // ★移交迷你悬浮：播放器/投屏会话/媒体播控交由全局宿主保持，跳过全部"释放"清理
    //   （恢复进页面时由 adoptMiniSession 重新接管；音量监听在恢复时会重挂）
    if (this.handedOff) {
      return;
    }
    // ——以下为退出路径的资源清理——
    if (this.casting) {
      this.casting = false;
      const rk = this.resumeKey;
      this.castSession.stop().then((finalMs: number) => {
        if (rk.length > 0 && finalMs >= 0) {
          const dur = this.castSession.durationMs > 0 ? this.castSession.durationMs : this.durMs;
          if (dur > 0) {
            AppState.setResume(rk, finalMs, dur);
          }
        }
      }).catch(() => {});
    }
    // 彻底释放投屏会话（设备/连接信息一并清；stop() 故意保留以便断线重连）
    this.castSession.release();
    this.castAutoRetried = false;
    this.stopCastUiTimer();
    this.stopKeepAlive();
    this.castProxy.stop();
    // 退出播放页必须停掉广告过滤代理并复位其状态（遵守「交互路径核对」第 1/2/6 条）
    this.adProxy.stop();
    this.resetAdState();
    MediaSession.stop(); // 退出播放页：注销并销毁系统播控会话
    this.releasePlayer();
  }

  // 退出播放器时恢复系统状态栏/导航条（布局的全屏由 EntryAbility 全局管理，此处不动；
  // 严禁调用 setFullScreen——它会重置窗口避让，让所有页面的手动避让变成双重偏移）
  restoreSystemBars(): void {
    const w = this.win;
    if (w === null) {
      return;
    }
    w.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {});
    // ★系统条恢复后必须重算全局避让高度：应用是沉浸布局（窗口铺满、各页按 SafeArea 自行避让），
    // 显隐系统条**不改变窗口尺寸** → windowSizeChange 不触发 → safeTop 会一直停留在
    // 全屏时的 0，导致返回详情页时标题栏与状态栏重合。
    // 立即刷一次 + 延迟再刷一次：避免系统条属性尚未生效就测量（读到旧值）。
    SafeArea.refresh(w);
    setTimeout(() => {
      if (this.win !== null) {
        SafeArea.refresh(this.win);
      }
    }, 160);
  }

  /**
   * 唯一的显隐入口：控制层（顶栏+控制条）与系统条（状态栏+导航条）作为整体同显同隐。
   * 竖屏不干预系统条。
   */
  // 全屏 UI 态：横屏全屏与竖屏视频的竖屏全屏——系统条显隐/避让/顶格逻辑共用
  fullScreenUi(): boolean {
    return this.landscape || this.portraitFull;
  }

  setOverlay(visible: boolean): void {
    this.controlsVisible = visible;
    this.barsShown = visible;
    const w = this.win;
    if (w !== null && this.fullScreenUi()) {
      w.setWindowSystemBarEnable(visible ? ['status', 'navigation'] : []).catch(() => {});
      if (visible) {
        // 重新启用系统条会把内容色重置回主题默认，必须重申横屏白字
        this.applyBarColorsForOrientation();
      }
    }
    if (visible) {
      this.scheduleHide();
    } else {
      this.clearHideTimer();
    }
  }

  async setupWindow(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.win = await window.getLastWindow(ctx);
      // 沉浸态下跟随物理旋转：窗口尺寸变化即切换横/竖屏布局。
      // 只注册一次；是否生效由 playerActive + 沉浸态共同决定（见 applyOrientationFromWindow）
      if (!this.sizeListenerOn) {
        this.sizeListenerOn = true;
        this.win.on('windowSizeChange', () => {
          this.applyOrientationFromWindow();
        });
      }
    } catch (e) {
      Logger.error(TAG, `getLastWindow: ${(e as Error).message}`);
    }
    this.applyBarColorsForOrientation();
    this.queryAvoidAreas();
    // 兜底：拿到窗口后恢复系统条（异常退出遗留的隐藏状态）
    this.restoreSystemBars();
    // 窗口晚于播放状态就绪时（异步竞态），补挂已记录的常亮意图
    this.pushKeepScreenOn();
  }

  // 系统条内容色按朝向区分：横屏栏下是视频黑底（恒白字）；竖屏栏下是页面底色（随主题）。
  // 每次 setWindowSystemBarEnable 重新启用系统条都会把颜色重置回主题默认，必须在
  // 显隐切换/朝向切换之后重申（见 setOverlay / setLandscape / reassertLandscape）
  private applyBarColorsForOrientation(): void {
    const w = this.win;
    if (w === null) {
      return;
    }
    if (this.landscape) {
      try {
        w.setWindowSystemBarProperties({
          statusBarContentColor: '#FFFFFF',
          navigationBarContentColor: '#FFFFFF'
        });
      } catch (e) {
        Logger.error(TAG, `barColors landscape: ${(e as Error).message}`);
      }
    } else {
      try {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        WindowBar.apply(ctx, WindowBar.isDarkConfig(ctx));
      } catch (e) {
        Logger.error(TAG, `barColors portrait: ${(e as Error).message}`);
      }
    }
  }

  // 读取状态栏/手势条高度（vp），用于控制层避让补偿。
  // 系统条刚被隐藏/布局未就绪时接口可能返回 0——0 不能覆盖已知的正确值
  queryAvoidAreas(): void {
    const w = this.win;
    if (w === null) {
      return;
    }
    try {
      const sys = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const h = px2vp(sys.topRect.height);
      if (h > 0) {
        this.statusBarH = h;
      }
    } catch (e) {
      Logger.error(TAG, `avoidArea system: ${(e as Error).message}`);
    }
    try {
      const nav = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const h = px2vp(nav.bottomRect.height);
      if (h > 0) {
        this.navH = h;
      }
    } catch (e) {
      Logger.error(TAG, `avoidArea nav: ${(e as Error).message}`);
    }
  }

  /** 当前窗口是否横向（用于沉浸态初始化与旋转跟随） */
  private winIsLandscape(): boolean {
    const w = this.win;
    if (w === null) {
      return false;
    }
    try {
      const r = w.getWindowProperties().windowRect;
      return r.width > r.height;
    } catch (e) {
      return false;
    }
  }

  /**
   * 沉浸态下跟随物理旋转：按窗口宽高比切换「横屏布局 / 竖屏全屏布局」。
   * 非沉浸态（普通竖屏页）不跟随——页面锁竖屏。
   */
  private applyOrientationFromWindow(): void {
    // 播放页不在活动状态时绝不干预窗口（监听挂在共享窗口上，会跨页触发）
    if (!this.playerActive) {
      return;
    }
    if (!this.landscape && !this.portraitFull) {
      return;
    }
    const isLand = this.winIsLandscape();
    if (isLand === this.landscape) {
      return;
    }
    Logger.info(TAG, `orientation follow -> ${isLand ? 'landscape' : 'portrait'}`);
    this.landscape = isLand;
    this.portraitFull = !isLand;
    this.queryAvoidAreas();
    this.applyBarColorsForOrientation();
    if (this.landscape) {
      this.setOverlay(true);
    } else {
      this.scheduleHide();
    }
  }

  async setLandscape(on: boolean): Promise<void> {
    const w = this.win;
    if (w === null) {
      return;
    }
    if (on) {
      AppState.playerImmersive = true;
      // 进入沉浸态。**初始方向由「视频本身的比例」决定**（原实现的正确之处）：
      //   竖屏视频（短剧等）→ 竖屏全屏，方向不变
      //   横屏视频 → 直接横屏全屏（竖着拿手机点全屏也必须转横，
      //             否则横屏视频被塞进竖屏里 —— 上一版用窗口姿态判断就踩了这个坑）
      // 方向值用 AUTO_ROTATION_LANDSCAPE：在横屏两个方向间跟随传感器，
      // 但不会因为手机竖着就把横屏视频变成竖屏。
      const portraitVideo = this.isPortraitVideo();
      this.landscape = !portraitVideo;
      this.portraitFull = portraitVideo;
      try {
        await w.setWindowSystemBarEnable([]);
      } catch (e) {
        Logger.error(TAG, `systemBar: ${(e as Error).message}`);
      }
      try {
        await w.setPreferredOrientation(portraitVideo
          ? window.Orientation.PORTRAIT
          : window.Orientation.AUTO_ROTATION_LANDSCAPE);
      } catch (e) {
        Logger.error(TAG, `orientation: ${(e as Error).message}`);
      }
      this.queryAvoidAreas();
      this.setOverlay(true);
      // 系统条已隐藏 → 同步把全局避让高度刷成 0，避免残留旧值
      SafeArea.refresh(w);
      return;
    }
    // 退出沉浸态：锁回竖屏
    AppState.playerImmersive = false;
    this.landscape = false;
    this.portraitFull = false;
    try {
      await w.setWindowSystemBarEnable(['status', 'navigation']);
    } catch (e) {
      Logger.error(TAG, `systemBar: ${(e as Error).message}`);
    }
    try {
      await w.setPreferredOrientation(window.Orientation.PORTRAIT);
    } catch (e) {
      Logger.error(TAG, `orientation: ${(e as Error).message}`);
    }
    this.clearHideTimer();
    this.controlsVisible = true;
    this.barsShown = false;
    // 退出横屏：系统条重新常驻且栏下回到页面底色，恢复主题配色
    this.applyBarColorsForOrientation();
    // 系统条回来了 → 重算避让高度，否则本页（非沉浸态）顶部会顶到状态栏
    SafeArea.refresh(w);
    setTimeout(() => {
      if (this.win !== null) {
        SafeArea.refresh(this.win);
      }
    }, 160);
  }

  restoreOrientation(): void {
    if (this.win !== null) {
      this.win.setPreferredOrientation(window.Orientation.UNSPECIFIED).catch(() => {});
    }
  }

  // 屏幕常亮状态机：仅本机播放时保持，暂停/播完/出错释放；
  // ★投屏场景刻意不常亮（手机此时是遥控器，允许休眠省电——用户定稿 2026-10-04）。
  // AVPlayer 不会自动常亮，不设置的话系统按锁屏超时熄屏
  private keepScreenOnWant: boolean = false;

  private applyKeepScreenOn(on: boolean): void {
    this.keepScreenOnWant = on;
    this.pushKeepScreenOn();
  }

  private pushKeepScreenOn(): void {
    const w = this.win;
    if (w === null) {
      return; // 窗口未就绪：意图已记录，setupWindow 拿到窗口后会补挂
    }
    w.setWindowKeepScreenOn(this.keepScreenOnWant).catch((e: Error) => {
      Logger.error(TAG, `keepScreenOn(${this.keepScreenOnWant}): ${(e as Error).message}`);
    });
  }

  async createPlayer(): Promise<void> {
    try {
      this.player = await media.createAVPlayer();
      this.bindPlayerEvents(this.player);
      this.startSource(this.url);
    } catch (e) {
      this.hasError = `播放器初始化失败: ${Safe.errMsg(e)}`;
    }
  }

  // 绑定播放器事件回调（首次创建 与 迷你悬浮接管 共用；重复调用=新回调覆盖旧回调）
  private bindPlayerEvents(p: media.AVPlayer): void {
      // ★先全部注销再重挂（2026-10-16 稳定性修复）：
      //   本方法在「首次创建」与「迷你悬浮接管 / 恢复」等多处被重复调用（共 3 个调用点），
      //   而 ArkUI 的 .on() 是**叠加**而非覆盖 —— 不清会累积回调，
      //   导致同一 error / stateChange / timeUpdate 被重复触发（错误提示弹多次、进度重复写盘）。
      p.off('stateChange');
      p.off('error');
      p.off('timeUpdate');
      p.off('bufferingUpdate');
      p.off('durationUpdate');
      p.off('videoSizeChange');
      p.on('stateChange', (state: string) => {
        this.onState(state);
      });
      p.on('error', (err: BusinessError) => {
        const msg = Safe.errMsg(err, '播放失败');
        Logger.error(TAG, `player error: ${msg}`);
        this.probePlayUrl(); // ★纯观测探针（仅打日志，零处置）
        this.hasError = msg;
        this.playing = false;
        this.buffering = false;
        if (this.adProxyFallback()) {
          this.startSource(this.upstreamUrlResolved, true).catch(() => {});
        }
      });
      p.on('timeUpdate', (ms: number) => {
        this.curMs = ms;
        // seek 已确认：播放器恢复推帧且落点在目标附近 → 撤掉乐观目标，滑块跟随真实进度。
        // 不要求严格相等（SEEK_PREV_SYNC 会吸附到关键帧，可能差 1~3 秒）；
        // 差太远说明还没跳到位（或已失败），继续等——看门狗/错误路径负责撤销。
        if (this.pendingSeekMs >= 0 && Math.abs(ms - this.pendingSeekMs) < 3000) {
          this.pendingSeekMs = -1;
        }
        // seek 后的加载期结束的兜底信号：播放真正恢复推帧就不再转圈
        if (this.seekBuffering) {
          this.seekBuffering = false;
          this.buffering = false;
        }
        // 广告：代理路径下清单已被改写，这里只负责弹一次提示（让用户知道它在工作）；
        // 兜底路径下按区间自动前跳
        if (this.proxyActive) {
          if (!this.adToastShown) {
            const n = this.adProxy.adsSkippedCount();
            if (n > 0) {
              this.adToastShown = true;
              Toast.info(`已自动跳过 ${n} 处广告`);
            }
          }
        } else {
          this.maybeSkipAd(ms);
        }
        // 记忆续播：每 5 秒落盘一次
        if (this.resumeKey.length > 0 && this.durMs > 0 && Math.abs(ms - this.lastSaveMs) > 5000) {
          this.lastSaveMs = ms;
          AppState.setResume(this.resumeKey, ms, this.durMs);
        }
        // 系统播控：进度低频兜底同步（内部 10s 节流；系统按 updateTime 自行插值推进）
        this.pushMediaState();
      });
      // 缓冲事件：seek/网络抖动时系统会暂停播放拉数据（state 仍是 playing，UI 无感知）
      // ——START 显示缓冲中，END 恢复
      p.on('bufferingUpdate', (infoType: media.BufferingInfoType) => {
        if (infoType === media.BufferingInfoType.BUFFERING_START) {
          this.seekBuffering = false;
          this.buffering = true;
        } else if (infoType === media.BufferingInfoType.BUFFERING_END) {
          this.seekBuffering = false;
          this.buffering = false;
        }
      });
      p.on('durationUpdate', (ms: number) => {
        this.durMs = ms;
      });
      p.on('videoSizeChange', (w: number, h: number) => {
        // [临时探针] 观测画幅变化：用于确认"广告段画幅是否真的与正片不同"。
        // 仅打日志，不做任何自动处置（跳广告/压音量方案被用户打回，先取实测数据再定）。
        Logger.info(TAG, `probe:size cur=${Math.round(this.curMs / 1000)}s ${w}x${h} r=${(w / h).toFixed(3)}`);
        this.videoW = w;
        this.videoH = h;
        // 回填换源分辨率：单码率 m3u8 没有 RESOLUTION，只有真解码后才知道宽高
        QualityProbe.remember(this.pSiteKey, this.pVodId, w, h);
        // 竖屏全屏中比例变为横屏（换集/换源残留）：自动退出竖屏全屏
        if (this.portraitFull && w > 0 && h > 0 && w / h >= 0.95) {
          this.portraitFull = false;
          const win = this.win;
          if (win !== null) {
            win.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {});
          }
        }
      });
  }

  // ===== §2.1 自动换源：触发判定与就地切换 =====

  /** 起播看门狗：startSource 后 8s 仍无帧（未进入 playing）→ 触发自动换源 */
  private scheduleStartWatch(seq: number): void {
    if (this.startWatchdog >= 0) {
      clearTimeout(this.startWatchdog);
    }
    this.startWatchdog = setTimeout(() => {
      this.startWatchdog = -1;
      if (seq !== this.srcSeq) {
        return; // 已被更新的播放尝试取代
      }
      if (this.playing || this.casting || this.hasError.length > 0) {
        return;
      }
      Logger.info(TAG, 'start watchdog: 8s no frame -> try auto source');
      this.maybeAutoSource('start-timeout');
    }, 8000);
  }

  private cancelStartWatch(): void {
    if (this.startWatchdog >= 0) {
      clearTimeout(this.startWatchdog);
      this.startWatchdog = -1;
    }
  }

  /**
   * 自动换源入口：本地播放 + 开关开启 + 该地址未试过才发起。
   * 触发点：error 事件重连仍失败 / prepare 失败 / 蜘蛛解析不出地址 / 起播 8s 无帧。
   */
  private maybeAutoSource(reason: string): void {
    if (!AppState.playAutoSource() || this.casting || this.autoSrcBusy) {
      return;
    }
    if (this.pVodName.length === 0 || this.url.length === 0 || this.autoSrcTriedUrl === this.url) {
      return;
    }
    this.autoSrcTriedUrl = this.url;
    this.autoSrcBusy = true;
    this.statusText = '本源播放失败，正在自动换源...';
    Logger.info(TAG, `auto source trigger: ${reason}`);
    const ctx = new AutoSourceCtx();
    ctx.siteKey = this.pSiteKey;
    ctx.vodName = this.pVodName;
    ctx.episodeIndex = this.epIndex;
    ctx.positionMs = this.curMs > 5000 ? this.curMs : AppState.getResume(this.resumeKey);
    ctx.onProgress = (text: string) => {
      this.statusText = text.length > 0 ? text : '';
    };
    ctx.onSwitched = (site: Site, vodId: string, name: string, groups: PlayGroup[],
      groupIndex: number, episodeIndex: number, positionMs: number) => {
      this.autoSrcBusy = false;
      this.applyAutoSource(site, vodId, name, groups, groupIndex, episodeIndex, positionMs);
    };
    AutoSource.tryAutoSwitch(ctx)
      .then((ok: boolean) => {
        this.autoSrcBusy = false;
        if (!ok && this.statusText.indexOf('源') >= 0) {
          this.statusText = ''; // 让位给错误 UI（hasError 已在触发前设置）
        }
      })
      .catch(() => {
        this.autoSrcBusy = false;
        if (this.statusText.indexOf('源') >= 0) {
          this.statusText = '';
        }
      });
  }

  /**
   * 应用自动换源结果：跨源就地重载（沿用 switchEpisode 的进度落盘 + 换线路续播通道）。
   * 类型3 新源由 startSource → resolveJsPlay 走正常蜘蛛解析；请求头随之重置。
   */
  private applyAutoSource(site: Site, vodId: string, name: string, groups: PlayGroup[],
    groupIndex: number, episodeIndex: number, positionMs: number): void {
    Logger.info(TAG, `auto source applied: ${this.pSiteKey} -> ${site.key} ep${episodeIndex} pos=${positionMs}`);
    // 旧源旧集进度落盘（与 switchEpisode 同语义；投屏场景不经过此方法）
    if (this.resumeKey.length > 0 && this.durMs > 0) {
      AppState.setResume(this.resumeKey, this.curMs, this.durMs);
    }
    Toast.info(`已自动切换到「${site.name}」`);
    this.pSiteKey = site.key;
    this.pVodId = vodId;
    this.pVodName = name;
    this.pPlayFlag = groups[groupIndex].from;
    const found = AppState.findSite(site.key);
    this.jsSite = found !== null && JsSpider.canRun(found) ? found : null;
    this.jsHeaders = null; // 新源的防盗链头由解析链路重新填充
    this.episodes = Player.toEpisodes(groups[groupIndex].episodes);
    this.syncEpDs();
    this.epIndex = episodeIndex;
    this.allGroups = groups;
    this.groupIdx = groupIndex;
    this.resumeKey = `${site.key}_${vodId}_${episodeIndex}`;
    this.curMs = 0;
    this.durMs = 0;
    this.lastSaveMs = 0;
    this.errRetried = false;
    this.autoSrcTriedUrl = ''; // 新地址重新获得自动换源资格（受 AutoSource 会话尝试数约束）
    this.title = `${name} · ${this.episodes[episodeIndex].name}`;
    this.hasError = '';
    // 续播走「换线路」通道：prepared 后跳转到原位置
    this.lineSwitchMs = positionMs > 0 ? positionMs : -1;
    this.pushMediaMeta();
    this.pushMediaState(true);
    this.startSource(this.episodes[episodeIndex].url);
  }

  async startSource(url: string, forceDirect: boolean = false): Promise<void> {
    const p = this.player;
    if (p === null) {
      return;
    }
    if (url.indexOf('http://') !== 0 && url.indexOf('https://') !== 0) {
      this.hasError = '不支持该播放地址（需要 http/https 直链）';
      return;
    }
    const seq = ++this.srcSeq; // 快速切集时的竞态防护：旧流程作废
    this.hasError = '';
    this.statusText = '连接中...';
    this.buffering = true;
    this.wantPlay = true;
    this.scheduleStartWatch(seq); // §2.1 起播看门狗：8s 无帧 → 自动换源
    this.seekBuffering = false; // 新源流程自己管缓冲态
    if (this.portraitFull) {
      this.portraitFull = false; // 换源后视频比例未知：退出竖屏全屏
      const w = this.win;
      if (w !== null) {
        w.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {});
      }
    }
    this.releasePreviewPlayer(); // 新源生效前旧预览器作废（地址/头将随 applySource 更新）
    let playUrl = url;
    // forceDirect：url 已是解析后的上游直链（安全网降级路径）。跳过蜘蛛解析与分享页
    // 解析——否则会二次解析，type3 源会因此拿到错误地址。
    if (!forceDirect) {
    // type3 JS 源：先问蜘蛛要真实地址（可能带回防盗链请求头，也可能给出需二次解析的网页地址）
    if (this.jsSite !== null) {
      this.statusText = '解析中...';
      const jsUrl = await this.resolveJsPlay(url);
      if (seq !== this.srcSeq) {
        return;
      }
      if (jsUrl === null) {
        this.buffering = false;
        this.wantPlay = false;
        this.hasError = '该剧集未能解析出播放地址，请换线路或换源';
        this.maybeAutoSource('js-resolve');
        return;
      }
      playUrl = jsUrl;
    }
    // 分享页（网页）→ 尝试解析出内嵌的真实媒体直链。
    // HEAD 探测常被服务器拒绝（unknown），故 unknown 且地址无媒体扩展名时也尝试解析一次。
    const kind = await Http.probeKind(url);
    if (seq !== this.srcSeq) {
      return;
    }
    const looksMedia = url.indexOf('.m3u8') > 0 || url.indexOf('.mp4') > 0 || url.indexOf('.flv') > 0;
    const tryShare = kind === 'html' || (kind === 'unknown' && !looksMedia);
    if (tryShare) {
      const real = await Http.resolveShare(url);
      if (seq !== this.srcSeq) {
        return;
      }
      if (real.length > 0) {
        Logger.info(TAG, `share resolved: ${url} -> ${real}`);
        playUrl = real;
      } else if (kind === 'html') {
        Logger.info(TAG, `share page unresolvable: ${url}`);
        this.buffering = false;
        this.wantPlay = false;
        this.hasError = '该剧集是网页地址且未能解析出视频直链，请换个采集源';
        this.maybeAutoSource('share-dead');
        return;
      }
    }
    }
    // ★投屏中：本机**只解析地址，不加载视频流**。
    //   电视自己拉流；若本机也把同一路流加载起来（取清单 + 缓冲分片），
    //   两边在同一 WiFi 下抢带宽，高码率下电视会明显卡顿——这违背"电视以最快网速播放"。
    //   因此这里把解析结果交给 castEpisodeTo 投给电视，本机到此为止（保留实例以便退出投屏续播）。
    if (this.casting) {
      this.wantPlay = false;
      this.buffering = false;
      this.statusText = '';
      this.resetAdState();
      this.castResolvedUrl = playUrl;
      Logger.info(TAG, `cast resolve-only: ${playUrl.substring(0, 120)}`);
      return;
    }
    // [临时探针] 记录解析后的真实地址：用于确认该集是 HLS 还是直链 MP4
    Logger.info(TAG, `probe:url ${playUrl.substring(0, 140)}`);
    // ---- 自动跳过广告 ----
    // upstreamUrl 是上游真实地址：请求头要按它构造（代理地址拼不出有意义的 Referer）
    const upstreamUrl = playUrl;
    this.upstreamUrlResolved = upstreamUrl; // 安全网降级重试要用
    if (forceDirect) {
      // 安全网降级路径：代理已证明不可用，直接连上游。不再走 prepareAdPlay
      //（否则又会启用代理再失败一次）；仍抓广告区间，降级到第二层兜底 seek。
      this.resetAdState();
    } else {
      this.adRetried = false; // 新的正常尝试：重新获得一次代理降级额度
      playUrl = await this.prepareAdPlay(playUrl);
    }
    if (seq !== this.srcSeq) {
      return;
    }
    // ★起播零等待（2026-11-06 定稿）：清单预取改为 fire-and-forget。
    //   实测 109 份真实清单里广告最早出现在 296s，且 §7.3 明确「只跳中插、不跳片头」，
    //   所以没必要为它在起播前阻塞 1.2s（清单抓取中位 915ms / p90 1.1s）。
    //   迟到无妨：maybeSkipAd 的「人已在区间内 → 前跳」分支会立即补跳。
    if (!this.proxyActive) {
      this.fetchAdIntervals(upstreamUrl, seq).catch(() => {
      });
    }
    if (p.state === 'initialized') {
      await this.applySource(p, playUrl, upstreamUrl);
      return;
    }
    let resetTask: Promise<void>;
    try {
      resetTask = p.reset().catch((e: Error) => {
        Logger.error(TAG, `reset: ${e.message}`);
      });
    } catch (e) {
      Logger.error(TAG, `reset: ${(e as Error).message}`);
      resetTask = new Promise<void>((resolve: () => void) => {
        resolve();
      });
    }
    await resetTask;
    if (seq !== this.srcSeq) {
      return;
    }
    await this.applySource(p, playUrl, upstreamUrl);
  }

  // =====================================================================
  // 自动跳过广告
  // =====================================================================

  /** 复位本次播放的广告状态（换集/换源/退出都走这里，避免上一集的状态残留） */
  private resetAdState(): void {
    this.proxyActive = false;
    this.adIntervals = [];
    this.adHandled = [];
    this.adSuppressed = [];
    this.adSeekCount = 0;
    this.adCooldown = 0;
    this.adDisabled = false;
    this.adToastShown = false;
    this.adHitIdx = -1;
    this.hideAdTip();
    this.pendingSeekMs = -1; // 换集不能残留上一集的 seek 目标
  }

  /**
   * 第一层（清单过滤代理）—— **当前停用**，广告跳过由第二层（运行时 seek 兜底）承担。
   *
   * 停用原因（真机实测，非凡资源多部片复现）：
   *   代理开启时 AVPlayer 一律报 `CONTAINER_ERR-unsupport interface, unsupport container
   *   format type`，同一地址关掉代理立刻正常播。播放器能解析出轨道（H.264/AAC/分辨率）
   *   却判"容器不支持"，且三种模式（302 fail-open / 分片直连 / 分片走代理）全部复现 ——
   *   问题不在改写内容，而在 **AVPlayer 对 `http://127.0.0.1` 回环媒体源的本机兼容性**，
   *   没有 hilog 无法继续定位。
   *
   * 重新启用的条件：拿到 AVPlayer 侧日志，确认回环媒体源可用的前提下再开。
   * 代理代码（ad/AdProxy.ets）与安全网（adProxyFallback）全部保留，不删。
   */
  private static readonly AD_PROXY_ENABLED: boolean = true; // ★临时探针：验证局域网 IP 代理能否被 AVPlayer 接受

  private async prepareAdPlay(playUrl: string): Promise<string> {
    this.resetAdState();
    if (!Player.AD_PROXY_ENABLED) {
      return playUrl; // 走第二层兜底（fetchAdIntervals + maybeSkipAd），不碰播放器数据流
    }
    if (!this.adSkipOn || !AdFilter.looksHls(playUrl)) {
      return playUrl;
    }
    const proxied = await this.adProxy.urlFor(playUrl, this.buildPlayHeaders(playUrl));
    if (!this.adProxy.isRunning() || proxied === playUrl) {
      Logger.info(TAG, 'ad proxy unavailable -> direct');
      return playUrl;
    }
    this.adProxy.resetAdsSkipped();
    this.proxyActive = true;
    Logger.info(TAG, `ad proxy: ${proxied} <- ${playUrl.substring(0, 80)}`);
    Logger.info(TAG, `ad-probe bind=${this.adProxy.portOf()} proxy=${proxied.substring(0, 90)} upstream=${playUrl.substring(0, 90)}`);
    return proxied;
  }

  /**
   * 第二层：代理未生效时，自行抓一份 media 清单算广告区间，供播放中自动前跳。
   * 区间坐标就是**未过滤播放器**的时间轴坐标，可直接与 curMs 比较。
   */
  private async fetchAdIntervals(playUrl: string, seq: number): Promise<void> {
    if (!this.adSkipOn || !AdFilter.looksHls(playUrl)) {
      return;
    }
    // 会话内缓存：同集重播 / 换线路回切 / 暂停恢复都不必重抓清单（空数组也缓存，表示"干净"）
    const cached = this.adCache.get(playUrl);
    if (cached !== undefined) {
      if (cached.length > 0) {
        this.armAdIntervals(cached, this.curMs);
      }
      Logger.info(TAG, `ad-plan cached ads=${cached.length}`);
      return;
    }
    try {
      // 超时 4s/6s：清单抓取中位 915ms，慢源不该把重试额度耗在这上面。
      let media = await Http.getText(playUrl, 4000, 6000, this.buildPlayHeaders(playUrl));
      if (seq !== this.srcSeq) {
        return;
      }
      let mediaUrl = playUrl;
      if (media.indexOf('#EXT-X-STREAM-INF') >= 0 && media.indexOf('#EXTINF') < 0) {
        const variant = AdFilter.firstVariant(media);
        if (variant.length === 0) {
          return;
        }
        mediaUrl = AdFilter.resolveUri(variant, playUrl);
        media = await Http.getText(mediaUrl, 4000, 6000, this.buildPlayHeaders(mediaUrl));
        if (seq !== this.srcSeq) {
          return;
        }
      }
      const r: AdFilterResult = await Player.filterAd(media, mediaUrl);
      // ★TaskPool 那一段是 await 空窗，回来必须再判一次序号（否则会把上一集的区间布到本集）
      if (seq !== this.srcSeq) {
        return;
      }
      // ★一行 ad-plan：源 / 分片数 / 广告段数 / 总时长 / 规则 / 闸门。真机排查只看这一行。
      let reasons = '';
      for (let i = 0; i < r.ads.length; i++) {
        reasons += (i > 0 ? ',' : '') + r.ads[i].reason + ':' + Math.round((r.ads[i].endMs - r.ads[i].startMs) / 1000);
      }
      Logger.info(TAG, `ad-plan host=${Http.originOf(mediaUrl)} segs=${r.totalSegments} ads=${r.ads.length}`
        + ` total=${Math.round(r.totalMs / 1000)}s removed=${Math.round(r.removedMs / 1000)}s`
        + ` abort=${r.aborted ? r.abortReason : 'none'} reasons=[${reasons}]`);
      if (r.aborted || r.ads.length === 0) {
        this.putAdCache(playUrl, []);
        return;
      }
      this.putAdCache(playUrl, r.ads);
      // nowMs = 布防时的播放位置：已经把整段甩在身后的区间会被预标为已处理，
      // 这是"绝不往回跳"的第一道保险（第二道是 maybeSkipAd 里的收益守卫）。
      this.armAdIntervals(r.ads, this.curMs);
      Logger.info(TAG, `ad fallback armed: ${r.ads.length} 段 / ${r.removedMs}ms @${Math.round(this.curMs)}`);
    } catch (e) {
      Logger.error(TAG, `ad fallback fetch: ${(e as Error).message}`);
    }
  }

  /** 会话内清单缓存（≤8 集，超出整体清空：长剧来回切集足够用） */
  private putAdCache(url: string, ads: AdRange[]): void {
    if (this.adCache.size >= 8) {
      this.adCache.clear();
    }
    this.adCache.set(url, ads);
  }

  /** 布防广告区间；nowMs 之前已经整段播完的区间直接标记为已处理 */
  private armAdIntervals(ads: AdRange[], nowMs: number): void {
    this.adIntervals = ads;
    const handled: boolean[] = [];
    const sup: boolean[] = [];
    for (let i = 0; i < ads.length; i++) {
      const behind: boolean = ads[i].endMs + AD_SEEK_TAIL_MS <= nowMs;
      handled.push(behind);
      sup.push(false);
    }
    this.adHandled = handled;
    this.adSuppressed = sup;
  }

  /**
   * 广告清单解析：大清单下沉 TaskPool，小清单同步。
   * 任何 TaskPool 失败（序列化/线程异常）都回退同步，保证广告跳过语义不变。
   */
  private static async filterAd(media: string, mediaUrl: string): Promise<AdFilterResult> {
    if (media.length < AD_TASK_MIN_CHARS) {
      return AdFilter.filter(media, mediaUrl);
    }
    try {
      const t0 = Date.now();
      const json = await taskpool.execute(new taskpool.Task(filterAdConcurrent, media, mediaUrl)) as string;
      const r = JSON.parse(json) as AdFilterResult;
      Logger.info(TAG, `ad filter offloaded: ${media.length} chars in ${Date.now() - t0}ms`);
      return r;
    } catch (e) {
      Logger.error(TAG, `ad filter taskpool failed, fallback sync: ${(e as Error).message}`);
      return AdFilter.filter(media, mediaUrl);
    }
  }

  /**
   * 广告代理降级：代理把播放打死时，用上游原始地址直连重试一次。
   * 返回 true = 已接管，调用方应立即用 `upstreamUrlResolved` + `forceDirect` 重跑。
   *
   * ★必须覆盖**全部三条**错误路径，少一条就会出现「安全网写了却不生效」：
   *   ① `p.on('error')` 回调
   *   ② `await p.prepare()` 抛异常（★本项目实测的报错正是走这条，`on('error')` 不触发）
   *   ③ `state === 'error'`
   */
  private adProxyFallback(): boolean {
    if (!this.proxyActive || this.adRetried || this.upstreamUrlResolved.length === 0) {
      return false;
    }
    this.adRetried = true;
    this.errRetried = true; // 与「断流自动重连」共用额度，不多打一轮
    this.proxyActive = false;
    this.adIntervals = [];
    this.adHandled = [];
    this.hasError = '';
    this.statusText = '广告代理异常，切换直连';
    // seek 乐观目标一并撤销：滑块回到真实进度，别停在去不到的位置
    this.pendingSeekMs = -1;
    Toast.info('广告代理异常，已切换直连重试');
    Logger.error(TAG, `ad proxy down -> direct: ${this.upstreamUrlResolved.substring(0, 80)}`);
    return true;
  }

  /**
   * 播放到广告区间时自动前跳（由 timeUpdate 驱动）。
   *
   * 三种情况必须分清：
   *   ① 还没到 → 不动（留 AD_SKIP_AHEAD_MS 预备量，避免广告首帧闪一下）
   *   ② 落在区间内 → 前跳（**也包括"区间迟到，人已经在广告中间"的补跳**）
   *   ③ 已经整段越过，或前跳收益不足 1s → 只标已处理，**绝不回跳**
   */
  private maybeSkipAd(ms: number): void {
    if (this.adIntervals.length === 0 || this.adDisabled) {
      return;
    }
    if (!this.adSkipActive()) {
      return;
    }
    // 用户正在拖动进度：绝不打断
    if (this.previewShow || this.seekDragging || this.gestureMode === 'seek') {
      return;
    }
    const now = Date.now();
    if (now < this.adCooldown) {
      return;
    }
    for (let i = 0; i < this.adIntervals.length; i++) {
      if (this.adHandled[i] || this.adSuppressed[i]) {
        continue;
      }
      const a = this.adIntervals[i];
      if (ms < a.startMs - AD_SKIP_AHEAD_MS) {
        continue;
      }
      // 目标取 end+200ms：SEEK_PREV_SYNC 会落到广告最后一帧的关键帧上，
      // 多走 200ms 才能确保落进正片
      const target = a.endMs + AD_SEEK_TAIL_MS;
      if (target <= ms + AD_MIN_GAIN_MS) {
        // ③ 已经播过去了：只记账，不回跳。少了这一条，慢网补跳会把画面往回拽。
        this.adHandled[i] = true;
        Logger.info(TAG, `ad-skip giveup at ${Math.round(ms)} (${a.startMs}-${a.endMs})`);
        continue;
      }
      this.adHandled[i] = true;
      if (this.adSeekCount >= 30) {
        this.adDisabled = true;
        Logger.info(TAG, 'ad-seek disabled: too many skips');
        return;
      }
      this.adSeekCount++;
      this.adCooldown = now + 1500;
      const sec = Math.max(1, Math.round((a.endMs - a.startMs) / 1000));
      Logger.info(TAG, `ad-seek ${Math.round(ms)}/${a.startMs} -> ${target} (${sec}s) reason=${a.reason}`);
      this.showAdTip(i);
      // ★SEEK_CLOSEST：默认的 PREV_SYNC 会回退到广告最后一段的关键帧，
      //   导致跳完之后广告尾巴又播 1~4s（片段 2~6s 时尤其明显）。
      this.seekTo(target, media.SeekMode.SEEK_CLOSEST).catch(() => {
      });
      return;
    }
  }

  /** 运行时读开关：1s 节流。读到关闭就立即撤防（播放中途关开关真的会生效） */
  private adSkipActive(): boolean {
    const now = Date.now();
    if (now - this.adSkipAt < 1000) {
      return this.adSkipOn;
    }
    this.adSkipAt = now;
    const on: boolean = AppState.adSkip();
    if (on !== this.adSkipOn) {
      this.adSkipOn = on;
      Logger.info(TAG, `ad-skip switch -> ${on ? 'on' : 'off'} (runtime)`);
      if (!on) {
        this.adIntervals = [];
        this.adHandled = [];
        this.adSuppressed = [];
        this.hideAdTip();
      }
    }
    return on;
  }

  /**
   * 起播前定位：若起播点落在某广告区间内，返回区间尾（不回退、不为负）。
   * 副作用：把命中区间标记已处理，并记下 adHitIdx 供胶囊文案使用。
   */
  private adStartPosition(ms: number): number {
    this.adHitIdx = -1;
    for (let i = 0; i < this.adIntervals.length; i++) {
      if (this.adHandled[i] || this.adSuppressed[i]) {
        continue;
      }
      const a = this.adIntervals[i];
      if (ms >= a.startMs - AD_SKIP_AHEAD_MS && ms < a.endMs) {
        this.adHandled[i] = true;
        this.adHitIdx = i;
        return a.endMs + AD_SEEK_TAIL_MS;
      }
    }
    return ms;
  }

  // ---- 跳过胶囊（自绘，取代原来的 Toast）----

  private showAdTip(idx: number): void {
    if (idx < 0 || idx >= this.adIntervals.length) {
      return;
    }
    if (this.adTipTimer >= 0) {
      clearTimeout(this.adTipTimer);
      this.adTipTimer = -1;
    }
    const a = this.adIntervals[idx];
    const sec: number = Math.max(1, Math.round((a.endMs - a.startMs) / 1000));
    // ★延迟到宏任务：timeUpdate / prepared 可能落在渲染帧内，同步写 @State 会报
    //   "State variable has changed during render"
    setTimeout(() => {
      this.adTipIdx = idx;
      this.adTipSec = sec;
      this.adTipVisible = true;
    }, 0);
    this.adTipTimer = setTimeout(() => {
      this.adTipTimer = -1;
      this.adTipVisible = false;
    }, AD_TIP_MS);
  }

  private showAdTipByHit(): void {
    if (this.adHitIdx >= 0 && this.adHitIdx < this.adIntervals.length) {
      this.showAdTip(this.adHitIdx);
    }
  }

  private hideAdTip(): void {
    if (this.adTipTimer >= 0) {
      clearTimeout(this.adTipTimer);
      this.adTipTimer = -1;
    }
    setTimeout(() => {
      this.adTipVisible = false;
    }, 0);
  }

  /** 撤销：退回被跳过的那一段，并把该区间设为"本集不再自动跳" */
  private undoAdSkip(): void {
    const i: number = this.adTipIdx;
    this.hideAdTip();
    if (i < 0 || i >= this.adIntervals.length) {
      return;
    }
    this.adSuppressed[i] = true;
    this.adHandled[i] = true;
    const a = this.adIntervals[i];
    Logger.info(TAG, `ad-undo -> back ${a.startMs} (#${i} suppressed)`);
    Toast.info('本段不再自动跳过');
    this.seekTo(Math.max(0, a.startMs + 200)).catch(() => {
    });
  }

  /** 胶囊的纵向锚点：与睡眠定时角标同一基线，两者同时出现时自动错开 */
  private adTipY(): number {
    const base: number = (this.landscape || this.portraitFull ? this.statusBarH : 0) + 42;
    return this.sleepLeftMs > 0 ? base + 28 : base;
  }

  /**
   * 广告跳过胶囊：纯展示 + 一个可点的「撤销」。
   * ★容器用 Row 且**只占自身尺寸**，所以不需要 hitTestBehavior(None)；
   *   千万不要改成「全屏 Column 居中」——那样必须加 None，而 None 会让「撤销」一起点不动。
   * ★定位只用 position，不用 padding（padding 会把命中盒撑开）。
   */
  @Builder
  AdSkipTip() {
    Row({ space: 8 }) {
      Text(`已跳过广告 ${this.adTipSec}s`)
        .fontSize(11)
        .fontColor('#E6FFFFFF')
        .maxLines(1)
      Text('撤销')
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FF8A3D')
        .padding({ left: 7, right: 7, top: 2, bottom: 2 })
        .backgroundColor('#1FFFFFFF')
        .borderRadius(7)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
        .onClick(() => {
          this.undoAdSkip();
        })
    }
    .padding({ left: 9, right: 5, top: 3, bottom: 3 })
    .backgroundColor('#CC000000')
    .borderRadius(11)
    .position({ x: 14, y: this.adTipY() })
    .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))
    .accessibilityText(`已跳过 ${this.adTipSec} 秒广告，可撤销`)
  }

  /**
   * type3 源播放解析：调用 JS 的 play(flag, id) 拿真实地址与请求头。
   * 返回可直接播放的地址；解析不出去返回 null（由调用方提示换线路）。
   */
  private async resolveJsPlay(episodeId: string): Promise<string | null> {
    const site = this.jsSite;
    if (site === null) {
      return episodeId;
    }
    try {
      const r = await JsSpider.play(site, this.pPlayFlag, episodeId);
      this.jsHeaders = Object.keys(r.headers).length > 0 ? r.headers : null;
      if (r.url.length === 0) {
        return null;
      }
      Logger.info(TAG, `js play parse=${r.parse} url=${r.url.substring(0, 96)}`);
      if (r.parse === 1) {
        // parse:1 = 需要解析器：用配置里的 parses 规则（优先 jx 同名，否则第一个 type:1）
        const real = await this.resolveParseUrl(r.jx, r.url);
        if (real.length > 0) {
          return real;
        }
      }
      return r.url;
    } catch (e) {
      Logger.error(TAG, `js play failed: ${(e as Error).message}`);
      return null;
    }
  }

  /**
   * type3 `parse:1` 解析：用配置里的 `parses` 规则（type 1 = JSON 接口 `url + vodId` → `{parse,url}`）。
   * 规则优先取 `jx` 同名，否则取第一个 type:1；都无则返回空串（调用方退回原地址 + 分享页解析）。
   */
  private async resolveParseUrl(jx: string, rawUrl: string): Promise<string> {
    const rules: ParseRule[] = AppState.parses();
    if (rules.length === 0) {
      return '';
    }
    let rule: ParseRule | null = null;
    if (jx.length > 0) {
      for (let i = 0; i < rules.length; i++) {
        if (rules[i].name === jx) {
          rule = rules[i];
          break;
        }
      }
    }
    if (rule === null) {
      for (let i = 0; i < rules.length; i++) {
        if (rules[i].type === 1) {
          rule = rules[i];
          break;
        }
      }
      // §3.6：没有 JSON 解析器时回退网页解析器（type 0，走 ArkWeb 嗅探）
      if (rule === null) {
        for (let i = 0; i < rules.length; i++) {
          if (rules[i].type === 0) {
            rule = rules[i];
            break;
          }
        }
      }
    }
    if (rule === null) {
      return '';
    }
    if (rule.type === 0) {
      // §3.6 网页解析器：真实浏览器加载 `url + 播放页`，从页面请求里嗅探视频直链
      return await this.sniffParse(`${rule.url}${rawUrl}`);
    }
    if (rule.type !== 1) {
      return '';
    }
    try {
      const api = `${rule.url}${encodeURIComponent(rawUrl)}`;
      const text = await Http.getText(api, 5000, 8000);
      const obj = JSON.parse(text) as Record<string, Object>;
      const u = obj['url'];
      if (typeof u === 'string' && u.length > 0) {
        Logger.info(TAG, `parse ok: ${u.substring(0, 96)}`);
        return u;
      }
    } catch (e) {
      Logger.error(TAG, `resolveParseUrl: ${(e as Error).message}`);
    }
    return '';
  }

  /**
   * §3.6 网页嗅探：挂载屏幕外 SnifferView 加载解析页，命中视频特征即返回。
   * 15s 超时兜底；返回空串 = 失败（调用方回退原地址 + 分享页解析/换源）。
   */
  private sniffParse(pageUrl: string): Promise<string> {
    return new Promise<string>((resolve: (v: string) => void) => {
      const seq = ++this.sniffSeq;
      Logger.info(TAG, `sniff start: ${pageUrl.substring(0, 120)}`);
      this.sniffResolve = (u: string) => {
        this.sniffResolve = null;
        this.sniffTarget = '';
        if (seq === this.sniffSeq) {
          resolve(u);
        }
      };
      this.sniffTarget = pageUrl;
      setTimeout(() => {
        if (seq === this.sniffSeq && this.sniffResolve !== null) {
          Logger.info(TAG, 'sniff timeout(15s)');
          this.sniffResolve('');
        }
      }, 15000);
    });
  }

  /** SnifferView 嗅探命中回调 */
  private onSniffHit(url: string): void {
    Logger.info(TAG, `sniff hit: ${url.substring(0, 120)}`);
    const r = this.sniffResolve;
    if (r !== null) {
      r(url);
    }
  }

  // 播放请求头：UA + Referer（防盗链），蜘蛛给出的额外头优先——本机/预览解码器共用
  private buildPlayHeaders(playUrl: string): Record<string, string> {
    const headers: Record<string, string> = {
      'User-Agent': Http.ua()
    };
    const origin = Http.originOf(playUrl);
    if (origin.length > 0) {
      headers['Referer'] = `${origin}/`;
    }
    const extra = this.jsHeaders;
    if (extra !== null) {
      for (const k of Object.keys(extra)) {
        headers[k] = extra[k];
      }
    }
    return headers;
  }

  // 带请求头播放：部分源有防盗链（校验 Referer/UA），AVPlayer 裸 url 会 403/格式错。
  // 用 createMediaSourceWithUrl 附带请求头；失败回退裸 url。
  // ★ headerBaseUrl：走广告过滤代理时 playUrl 是 127.0.0.1 的代理地址，
  //   而 Referer 必须按**上游原始地址**构造 —— 否则会拼出 http://127.0.0.1:<port>/
  //   这种毫无意义的 Referer，防盗链源会直接 403。
  async applySource(p: media.AVPlayer, playUrl: string, headerBaseUrl: string): Promise<void> {
    const base = headerBaseUrl.length > 0 ? headerBaseUrl : playUrl;
    const headers = this.buildPlayHeaders(base);
    this.playUrlResolved = playUrl; // 拖动预览解码器要用同一地址+头
    this.playHeadersResolved = headers;
    try {
      const src = media.createMediaSourceWithUrl(playUrl, headers);
      await p.setMediaSource(src);
      Logger.info(TAG, `setMediaSource ok, referer=${Http.originOf(base)}, extraHeaders=${this.jsHeaders === null ? 0 : Object.keys(this.jsHeaders).length}`);
    } catch (e) {
      Logger.error(TAG, `setMediaSource failed, fallback url: ${(e as Error).message}`);
      p.url = playUrl;
    }
  }

  /**
   * ★纯观测探针（2026-10-17，排查「Emby 节目全部播放失败」）：**只打日志、零处置**。
   *   播放失败时补发一组对照请求，用来把原因一次切开：
   *     · 视频地址原样（带 Referer/UA + Range 1 字节）
   *     · 视频地址去掉 Referer
   *     · 视频地址用 HEAD
   *     · 同一站点的普通 API（对照：验证 token 与整条网络链路是否正常）
   *   解读：API 通而视频全超时 ⇒ 服务器侧对**媒体流**限流/风控；
   *         全部通但 AVPlayer 仍失败 ⇒ 播放器侧（容器/编码）。
   *   ★必须带 Range: bytes=0-0 —— 该库是 4K 高码率原盘，裸 GET 会拉整个文件。
   */
  private probePlayUrl(): void {
    // ★只对 Emby（type4）生效（2026-10-18 审计修）：该探针是为「Emby 媒体流是否放行」写的，
    //   对普通 CMS 源没有诊断意义，反而会在每次播放失败时多打 3–5 个对照请求
    //   （含一个同站 /System/Info）。非 Emby 源直接不探针。
    const cur = AppState.findSite(this.pSiteKey);
    if (cur === null || cur.type !== 4) {
      return;
    }
    const u = this.playUrlResolved;
    if (u.length === 0) {
      return;
    }
    const src = this.playHeadersResolved;
    const base: Record<string, string> = {};
    if (src !== null) {
      const ks = Object.keys(src);
      for (let i = 0; i < ks.length; i++) {
        base[ks[i]] = src[ks[i]];
      }
    }
    // ① 原样 + Range 1 字节
    const h1: Record<string, string> = {};
    const k1 = Object.keys(base);
    for (let i = 0; i < k1.length; i++) {
      h1[k1[i]] = base[k1[i]];
    }
    h1['Range'] = 'bytes=0-0';
    this.probeStep('media+referer+range', u, 'GET', h1);
    // ② 去掉 Referer（部分服务器对 Referer 敏感会被拒/挂住）
    const h2: Record<string, string> = {};
    const k2 = Object.keys(base);
    for (let i = 0; i < k2.length; i++) {
      if (k2[i].toLowerCase() !== 'referer') {
        h2[k2[i]] = base[k2[i]];
      }
    }
    h2['Range'] = 'bytes=0-0';
    this.probeStep('media+noRe referer', u, 'GET', h2);
    // ③ 同一站点的 API 对照（Emby /System/Info，只读、极轻）
    const apiBase = Http.originOf(u);
    if (apiBase.length > 0) {
      this.probeStep('api(/System/Info)', `${apiBase}/System/Info?api_key=${Player.apiKeyOf(u)}`, 'GET', null);
    }
    // ④ 去掉 Static=true（= 让服务器做重封装/转码，而不是原盘直出）
    //    该库多为 MKV + HEVC，第三方共享服务器常只放行"服务器自己吐出的流"
    const noStatic = u.replace('&Static=true', '').replace('&Static=True', '');
    if (noStatic !== u) {
      this.probeStep('同地址去Static', noStatic, 'GET', h1);
      this.probeStep('同地址去Static+无Referer', noStatic, 'GET', h2);
    }
  }

  /** 探针单步：发一次极轻请求，只记录状态码/耗时/字节数 */
  private probeStep(tag: string, url: string, method: string,
    headers: Record<string, string> | null): void {
    const t0 = Date.now();
    Http.requestText(method, url, '', headers, 6000, 8000).then((r: HttpReply) => {
      Logger.info(TAG, `probe[${tag}]: http=${r.code} bytes=${r.text.length} ms=${Date.now() - t0} err=${r.err}`);
    }).catch((e: Error) => {
      Logger.info(TAG, `probe[${tag}]: throw ${e.message} ms=${Date.now() - t0}`);
    });
  }

  /** 从播放地址里取出 api_key（仅探针对照用） */
  private static apiKeyOf(u: string): string {
    const i = u.indexOf('api_key=');
    if (i < 0) {
      return '';
    }
    let v = u.substring(i + 8);
    const amp = v.indexOf('&');
    if (amp >= 0) {
      v = v.substring(0, amp);
    }
    return v;
  }

  async onState(state: string): Promise<void> {
    const p = this.player;
    if (p === null) {
      return;
    }
    Logger.info(TAG, `state -> ${state}`);
    if (state === 'initialized') {
      try {
        if (this.surfaceId.length > 0) {
          p.surfaceId = this.surfaceId;
        }
        await p.prepare();
      } catch (e) {
        // ★prepare() 抛异常【不会】触发 on('error') —— 本项目实测的报错正是走这条，
        // 安全网必须在这里也查一次，否则就是「写了安全网却不生效」。
        Logger.error(TAG, `prepare fail: ${Safe.errMsg(e)}`);
        Logger.error(TAG, `prepare fail detail: code=${(e as BusinessError).code} name=${(e as BusinessError).name} url=${this.playUrlResolved.substring(0, 90)}`);
        if (this.adProxyFallback()) {
          this.startSource(this.upstreamUrlResolved, true).catch(() => {});
          return;
        }
        this.hasError = `prepare 失败: ${Safe.errMsg(e)}`;
        this.maybeAutoSource('prepare'); // §2.1：安全网不接管的 prepare 失败 → 自动换源
      }
    } else if (state === 'prepared') {
      this.buffering = false;
      this.errRetried = false; // 成功后恢复自动重连资格（换集/重开各享一次）
      this.loadTrackInfo();
      // 换线路续播：优先于记忆续播（切换前的位置最准；同集同进度无缝续播）
      const lineMs = this.lineSwitchMs;
      this.lineSwitchMs = -1;
      let startPos: number = 0;
      let needSeek: boolean = false;
      let startHint: string = '';
      if (lineMs >= 0) {
        startPos = lineMs;
        needSeek = true;
      } else if (AppState.autoResume() && this.resumeKey.length > 0) {
        // 记忆续播：上次播放超过 30 秒且不在片尾，自动跳转（设置中可关）
        const saved = AppState.getResume(this.resumeKey);
        if (saved > 30000 && (this.durMs <= 0 || saved < this.durMs - 15000)) {
          startPos = saved;
          needSeek = true;
          startHint = `已从 ${fmtTime(saved)} 续播`;
        }
      }
      // ★起播前定位（从影视仓借的那条经验）：起播点若落在广告区间内，
      //   直接在 play() 之前落到广告之后 —— 否则等 timeUpdate 反应过来，片头广告已经播了一半。
      const adjPos: number = this.adStartPosition(startPos);
      if (adjPos !== startPos) {
        startPos = adjPos;
        needSeek = true;
        this.showAdTipByHit();
        Logger.info(TAG, `ad-start seek 0 -> ${Math.round(startPos)}`);
      }
      if (needSeek) {
        try {
          p.seek(startPos, media.SeekMode.SEEK_PREV_SYNC);
          this.pendingSeekMs = startPos;
          this.curMs = startPos;
          this.lastSaveMs = startPos;
          if (startHint.length > 0) {
            this.resumeHint = startHint;
            this.scheduleResumeHintHide();
          }
        } catch (e) {
          Logger.error(TAG, `start seek: ${(e as Error).message}`);
        }
      }
      if (this.speedIdx !== 0) {
        this.applySpeed(this.speedIdx);
      }
      if (this.wantPlay) {
        this.wantPlay = false;
        // ★投屏中一律不自动播放：投屏期间本机绝不能出声（播放进度以电视为准）。
        //   切集/换线路路径已靠 wantPlay=false 防住，这里是兜底（防未来新增路径遗漏）。
        if (!this.casting) {
          p.play().catch(() => {});
        }
      }
      // 系统播控：起播信息就绪（标题/时长/状态）
      this.pushMediaMeta();
      this.pushMediaState(true);
    } else if (state === 'playing') {
      this.cancelStartWatch(); // 起播成功：撤销自动换源看门狗
      if (this.casting) {
        // ★投屏中本机绝不出声（终极兜底）：任何路径把本机拉起播放都立即暂停回来。
        //   投屏期间 this.playing 由电视状态驱动（castSession.onState），本机状态不参与。
        p.pause().catch(() => {});
        return;
      }
      this.playing = true;
      this.statusText = '';
      this.buffering = false;
      this.applyKeepScreenOn(true); // 本机播放常亮（投屏不经过此分支）
      this.scheduleHide();
      this.pushMediaState(true); // 系统播控跟随
    } else if (state === 'paused') {
      if (!this.casting) {
        // 投屏中不抢 this.playing（该字段此时由电视状态驱动）
        this.playing = false;
      }
      this.applyKeepScreenOn(false);
      // 投屏中本机暂停是常态（静默待命）：pushMediaState 内部以电视端状态为准，不会误报
      this.pushMediaState(true);
    } else if (state === 'completed') {
      this.playing = false;
      this.buffering = false;
      this.applyKeepScreenOn(false);
      this.pushMediaState(true);
      // 自动连播：本机播完自动切下一集（开关在设置页；投屏播完由 castSession.onEnded 走同一开关）
      if (AppState.autoPlayNext() && !this.casting && this.canNext()) {
        this.switchEpisode(this.epIndex + 1);
        return;
      }
      this.statusText = '播放完成';
    } else if (state === 'error') {
      this.playing = false;
      this.buffering = false;
      this.applyKeepScreenOn(false);
      // 出错即撤销 seek 乐观目标：滑块/时间回到播放器真实位置（失败回弹）
      this.pendingSeekMs = -1;
      // ★代理降级要优先于断流重连：否则会用 this.url 再走一遍代理，白重试一次
      if (this.adProxyFallback()) {
        this.startSource(this.upstreamUrlResolved, true).catch(() => {});
        return;
      }
      // 断流自动重连一次（网络抖动/瞬时 5xx）；再失败才亮错误 UI
      if (!this.errRetried && this.url.length > 0) {
        this.errRetried = true;
        this.statusText = '连接中断，自动重连...';
        Logger.error(TAG, 'player error -> auto retry once');
        this.startSource(this.url);
        return;
      }
      // §2.1：重连也失败（或已是重试后的地址）→ 尝试备用源（受设置开关与会话护栏约束）
      this.maybeAutoSource('state-error');
    }
  }

  async togglePlay(): Promise<void> {
    Haptic.light();
    if (this.casting) {
      // 投屏中：播放/暂停作用于电视
      await this.castSession.toggle();
      this.playing = this.castSession.isPlaying();
      return;
    }
    const p = this.player;
    if (p === null) {
      return;
    }
    if (p.state === 'playing') {
      p.pause().catch(() => {});
    } else if (p.state === 'paused' || p.state === 'prepared') {
      p.play().catch(() => {});
    } else if (p.state === 'completed') {
      await this.startSource(this.url);
    } else if (p.state === 'stopped' || p.state === 'idle') {
      await this.startSource(this.url);
    }
  }

  async seekTo(ms: number, mode?: media.SeekMode): Promise<void> {
    if (this.casting) {
      // 投屏中：拖动进度 = 电视 Seek；置"跳转中"直到 CastSession.onSeekDone 回报
      this.castPosMs = ms;
      this.castSeekPending = true;
      await this.castSession.seek(ms);
      return;
    }
    const p = this.player;
    if (p === null) {
      return;
    }
    Logger.info(TAG, `seekTo ${Math.round(ms)} state=${p.state}`);
    // ★不再"用户一拖动就重新武装全部广告区间"：那会导致用户想回看广告时被立刻弹走。
    //   需要重看走胶囊的「撤销」（显式、可发现），或换集后重新布防。
    if (p.state === 'playing' || p.state === 'paused' || p.state === 'completed' || p.state === 'prepared') {
      this.seekFromMs = this.curMs;
      try {
        p.seek(ms, mode === undefined ? media.SeekMode.SEEK_PREV_SYNC : mode);
        if (p.state === 'completed') {
          p.play().catch(() => {});
        }
        // (b) 滑块/时间立即去到目标位并进入加载，不再弹回旧进度等播放器确认
        this.pendingSeekMs = ms;
        this.curMs = ms;
        // (a) 用户主动拖动：立刻落盘续播点——不等 5s 节流，也不被 setResume 的
        // 「开头 5 秒不记」守卫拦掉（否则从 9:30 拖回 0:00 存不下，下次仍从 9:30 播）
        this.lastSaveMs = ms;
        if (this.resumeKey.length > 0) {
          AppState.setResume(this.resumeKey, ms, this.durMs, true);
        }
        // seek 后拉新分片有加载期：立即进入缓冲态（状态机仍 playing，UI 需要显式反馈）。
        // 结束信号：bufferingUpdate END / timeUpdate 恢复推帧 / 6s 看门狗兜底
        this.seekBuffering = true;
        this.buffering = true;
        if (this.seekWatchdog >= 0) {
          clearTimeout(this.seekWatchdog);
        }
        this.seekWatchdog = setTimeout(() => {
          this.seekWatchdog = -1;
          this.seekBuffering = false;
          this.buffering = false;
          // seek 迟迟没有回包：播放器没到位，撤掉乐观目标让滑块回到真实进度
          this.pendingSeekMs = -1;
        }, 6000);
      } catch (e) {
        Logger.error(TAG, `seek: ${(e as Error).message}`);
        // (b) seek 失败：滑块与时间回滚到拖动前的位置
        this.pendingSeekMs = -1;
        this.curMs = this.seekFromMs;
      }
    }
  }

  switchEpisode(idx: number): void {
    if (idx < 0 || idx >= this.episodes.length) {
      return;
    }
    AutoSource.cancel(); // 用户手动换集：作废在途自动换源流水线（手动优先）
    // 切集前保存当前集进度，并切到新集的续播 key
    // 投屏中本地 curMs 冻结在起播位置，要存的是电视端实际位置
    if (this.resumeKey.length > 0) {
      const savePos = this.casting ? this.castSession.positionMs() : this.curMs;
      const saveDur = this.casting && this.castSession.durationMs > 0
        ? this.castSession.durationMs : this.durMs;
      if (saveDur > 0) {
        AppState.setResume(this.resumeKey, savePos, saveDur);
      }
    }
    this.epIndex = idx;
    this.resumeKey = `${this.pSiteKey}_${this.pVodId}_${idx}`;
    this.curMs = 0;
    this.durMs = 0;
    this.lastSaveMs = 0;
    this.errRetried = false; // 新的剧集地址，恢复自动重连资格
    this.url = this.episodes[idx].url;
    this.title = `${this.episodes[idx].name}`;
    // 系统播控：切集后标题/集号变化（时长待新集 prepared 后推送）
    this.pushMediaMeta();
    this.pushMediaState(true);
    if (this.casting) {
      // 投屏中切集：startSource 走「只解析不加载」分支（省本机带宽给电视），
      // 拿到解析后的地址再投给电视；解析失败则退回原始地址（castEpisodeTo 内还有分享页解析兜底）
      this.wantPlay = false;
      this.castResolvedUrl = '';
      this.startSource(this.url).then(() => {
        const real: string = this.castResolvedUrl;
        this.castResolvedUrl = '';
        this.castEpisodeTo(real.length > 0 ? real : this.url);
      }).catch(() => {
        this.castEpisodeTo(this.url);
      });
    } else {
      this.startSource(this.url);
    }
  }

  // 把指定地址投到电视（分享页先解析出直链）；startMs = 起播位置（换线路时续播用）
  private async castEpisodeTo(rawUrl: string, startMs: number = 0): Promise<void> {
    try {
      let resolved = await this.resolveCastUrl(rawUrl);
      const mime = DlnaControl.guessMime(resolved); // 原始地址判断类型
      if (this.castCompat) {
        const origin = Http.originOf(resolved);
        resolved = await this.castProxy.urlFor(resolved, origin.length > 0 ? `${origin}/` : '', Http.ua());
      }
      Logger.info(TAG, `cast url: ${resolved.substring(0, 160)} mime=${mime} start=${startMs}`);
      const title = this.title.length > 0 ? this.title : 'RR影视 投屏';
      this.castPosMs = startMs > 0 ? startMs : 0;
      const ok = await this.castSession.startPlayback(resolved, title, mime, startMs);
      if (!ok) {
        // 换集失败兜底：先干净重投一次（部分电视下发新 URI 后必须 Stop 才能恢复）；
        // 仍失败才提示，且**保留原集继续投屏**——不让用户停在"中途没画面"的状态
        Logger.info(TAG, 'cast episode failed -> retry from 0');
        await this.castSession.retryFromZero();
        if (!this.castSession.isPlaying()) {
          this.castError = '电视未能播放该集（可能不支持该格式）';
          Toast.error('投屏该集失败，可尝试更换线路或设备');
        }
      }
    } catch (e) {
      Logger.error(TAG, `castEpisodeTo: ${(e as Error).message}`);
    }
  }

  // 投屏地址解析：网页分享页 → 直链（与本地播放同策略）
  private async resolveCastUrl(url: string): Promise<string> {
    const kind = await Http.probeKind(url);
    const looksMedia = url.indexOf('.m3u8') > 0 || url.indexOf('.mp4') > 0 || url.indexOf('.flv') > 0;
    const tryShare = kind === 'html' || (kind === 'unknown' && !looksMedia);
    if (tryShare) {
      const real = await Http.resolveShare(url);
      if (real.length > 0) {
        return real;
      }
    }
    return url;
  }

  clearHideTimer(): void {
    if (this.hideTimer >= 0) {
      clearTimeout(this.hideTimer);
      this.hideTimer = -1;
    }
  }

  scheduleHide(): void {
    this.clearHideTimer();
    if (this.showEpPanel || this.showCastPanel) {
      return; // 面板打开时不自动隐藏
    }
    this.hideTimer = setTimeout(() => {
      this.controlsVisible = false;
      this.barsShown = false;
      const w = this.win;
      if (w !== null && this.fullScreenUi()) {
        w.setWindowSystemBarEnable([]).catch(() => {});
      }
    }, 3500);
  }

  // ===== 投屏 =====

  toggleCastPanel(): void {
    Logger.info(TAG, `cast panel toggle: cur=${this.showCastPanel}`);
    if (this.showCastPanel) {
      this.showCastPanel = false;
      this.scheduleHide();
      this.ssdp.stop().catch(() => {});
      this.castScanning = false;
      return;
    }
    this.showCastPanel = true;
    this.castPanelAt = Date.now(); // 防"打开点击穿透立刻关闭"
    this.castError = '';
    this.clearHideTimer();
    this.controlsVisible = true;
    this.setOverlay(true);
    // 列表为空或已超 1 分钟（电视可能是刚打开的）就重扫；预扫描的新鲜列表直接用
    if (!this.casting && (this.castDevices.length === 0 || Date.now() - this.lastScanAt > 60000)) {
      this.startCastScan();
    }
  }

  // 面板空白区点击关闭（打开后 500ms 内的点击忽略——同一次点击的抬指会落在新出现的关闭区）
  closeCastPanelByBlank(): void {
    if (Date.now() - this.castPanelAt < 500) {
      return;
    }
    this.toggleCastPanel();
  }

  // quiet=true 供后台预扫描：失败不打扰（面板打开时看不到莫名报错）
  startCastScan(quiet: boolean = false): void {
    this.castDevices = [];
    if (!quiet) {
      this.castError = '';
    }
    this.castScanning = true;
    this.lastScanAt = Date.now();
    Logger.info(TAG, `cast scan start quiet=${quiet}`);
    this.ssdp.start((d: CastDevice) => {
      Logger.info(TAG, `cast candidate ${d.ip}`);
      this.resolveCastDevice(d);
    }, 6000).catch((e: Error) => {
      this.castScanning = false;
      if (!quiet) {
        this.castError = `搜索失败：${e.message}`;
      }
      Logger.error(TAG, `ssdp: ${e.message}`);
    });
    // 搜索窗口结束后收尾
    setTimeout(() => {
      this.castScanning = false;
      Logger.info(TAG, `cast scan end, devices=${this.castDevices.length}`);
    }, 6400);
  }

  private async resolveCastDevice(d: CastDevice): Promise<void> {
    const ok = await DlnaDevice.resolve(d);
    if (!ok) {
      return;
    }
    // 上次投屏过的设备排最前
    const last = AppState.lastCastDevice();
    const lastIp = last.indexOf('\t') > 0 ? last.split('\t')[1] : '';
    if (lastIp.length > 0 && d.ip === lastIp) {
      this.castDevices = [d].concat(this.castDevices);
    } else {
      this.castDevices = this.castDevices.concat([d]);
    }
  }

  // 连接并投屏当前媒体
  async connectCast(d: CastDevice): Promise<void> {
    if (this.castConnecting.length > 0) {
      return; // 已有连接在途，防重复点击
    }
    this.castConnecting = d.udn;
    this.castAutoRetried = false; // 新会话：重连机会重置
    try {
      await this.doConnectCast(d);
    } finally {
      this.castConnecting = '';
    }
  }

  // 注册投屏会话回调（首次连接 与 迷你悬浮接管 共用；重复调用=新回调覆盖旧回调）
  private bindCastSessionCallbacks(): void {
    this.castSession.onState = (s: string) => {
      this.castState = s;
      // 投屏中主控制条的播放/暂停图标跟随电视状态
      this.playing = s === 'PLAYING';
      this.pushMediaState(true); // 系统播控跟随电视状态（进度取电视端）
    };
    this.castSession.onEnded = () => {
      // 自动连播：投屏中电视播完 → 直接续投下一集（与本机同一个「自动连播」开关）。
      // switchEpisode 内部：保存本集进度 → 本地加载新集（静音待命）→ castEpisodeTo 续投。
      if (AppState.autoPlayNext() && this.canNext()) {
        Toast.info('即将播放下一集');
        this.switchEpisode(this.epIndex + 1);
        return;
      }
      // 播完要释放代理/保活/轮询，否则资源一直挂着
      this.cleanupCastUi();
      Toast.info('投屏播放已结束');
    };
    this.castSession.onLost = (m: string) => {
      // 先静默自动重连一次：WiFi 抖动 / 电视短时无响应很常见，
      // 直接弹错误会让用户误以为投屏彻底失败。仍失败才提示并收尾。
      if (!this.castAutoRetried) {
        this.castAutoRetried = true;
        Toast.info('投屏连接中断，正在重连…');
        this.castSession.reconnect().then((ok: boolean) => {
          if (ok) {
            this.castState = this.castSession.state;
            this.castError = '';
            Toast.success('投屏已恢复');
            return;
          }
          this.castError = m;
          this.cleanupCastUi();
          Toast.error(m);
        }).catch(() => {
          this.castError = m;
          this.cleanupCastUi();
          Toast.error(m);
        });
        return;
      }
      this.castError = m;
      this.cleanupCastUi();
      Toast.error(m);
    };
    this.castSession.onRefused = (m: string) => {
      this.castError = m;
      this.cleanupCastUi();
      Toast.error(m);
    };
    // seek 校验结果：到位（或重试后仍不到位）都撤掉"跳转中"提示
    this.castSession.onSeekDone = (ok: boolean) => {
      this.castSeekPending = false;
      if (!ok) {
        Toast.warn('电视未响应跳转，可再试一次');
      }
    };
  }

  private async doConnectCast(d: CastDevice): Promise<void> {
    if (this.casting) {
      // ★换设备：传 false 不续播本机（紧接着会 connect 新设备并 pause，避免本机闪一下）
      await this.stopCast(false);
    }
    this.castError = '';
    this.castDeviceName = d.name;
    const ok = await this.castSession.connect(d);
    if (!ok) {
      this.castError = '连接失败：设备未响应，请重试';
      this.castDeviceName = '';
      return;
    }
    this.casting = true;
    this.castState = this.castSession.state;
    AppState.setLastCastDevice(d.name, d.ip);
    this.bindCastSessionCallbacks();
    // 暂停本地播放（保持实例，退出投屏可继续；投屏期间进度显示由电视端驱动）
    // ★不能用 this.playing 判断：该字段在投屏链路上被电视状态复用（castSession.onState），
    //   设备连接/面板交互期间可能已被改写，导致暂停被跳过、手机继续出声（用户报障根因）。
    //   pause() 对已暂停的播放器再调一次无害（幂等），故无条件调用。
    const p = this.player;
    if (p !== null) {
      try {
        p.pause();
      } catch (e) {
        Logger.error(TAG, `cast local pause: ${(e as Error).message}`);
      }
    }
    let castUrl = this.url;
    const mime = DlnaControl.guessMime(this.url); // 用原始地址判断类型（代理地址无扩展名）
    if (this.castCompat) {
      const origin = Http.originOf(this.url);
      castUrl = await this.castProxy.urlFor(this.url, origin.length > 0 ? `${origin}/` : '', Http.ua());
    }
    Logger.info(TAG, `cast url: ${castUrl.substring(0, 160)} mime=${mime} compat=${this.castCompat}`);
    const title = this.title.length > 0 ? this.title : 'RR影视 投屏';
    // 从当前本地进度继续
    const started = await this.castSession.startPlayback(castUrl, title, mime, this.curMs);
    if (!started) {
      this.castError = '投屏播放失败：电视可能不支持该媒体格式';
      this.casting = false;
      this.castDeviceName = '';
      this.castSession.stop().catch(() => {});
      return;
    }
    this.castDurMs = this.castSession.durationMs > 0 ? this.castSession.durationMs : this.durMs;
    this.castPosMs = this.curMs;
    this.startCastUiTimer();
    this.startKeepAlive();
    this.showCastPanel = false; // 投屏成功即收面板，直接看到"正在投屏中"画面
    Toast.success(`已投屏到 ${d.name}`);
  }

  // 投屏会话收尾（退出/断连/播完/格式不支持共用）：释放代理、保活与轮询 UI。
  // stopKeepAlive=false：调用方还要发 SOAP Stop，需要长时任务把收尾请求跑完（退出投屏路径）。
  private cleanupCastUi(stopKeepAlive: boolean = true): void {
    this.casting = false;
    this.castDeviceName = '';
    this.castState = '';
    this.castDurMs = -1;
    this.castSeekPending = false;
    // 投屏期间本机始终是暂停态（进度以电视为准）；收尾时把控制条状态同步回"暂停"，
    // 否则会残留电视端的"播放中"图标（退出投屏后本机实际没在播；位置已由 stopCast 的 seek 同步）
    this.playing = false;
    this.castProxy.stop();
    this.stopCastUiTimer();
    if (stopKeepAlive) {
      this.stopKeepAlive();
    }
    this.pushMediaState(true); // 系统播控：投屏收尾后回到本机状态
  }

  // 投屏中：1s 刷新进度/时长显示（电视不报进度时由 CastSession 本地插值）
  private startCastUiTimer(): void {
    this.stopCastUiTimer();
    this.castUiTimer = setInterval(() => {
      if (!this.casting) {
        return;
      }
      if (!this.castDragging) {
        this.castPosMs = this.castSession.positionMs();
      }
      const d = this.castSession.durationMs;
      this.castDurMs = d > 0 ? d : this.durMs;
    }, 1000);
  }

  private stopCastUiTimer(): void {
    if (this.castUiTimer >= 0) {
      clearInterval(this.castUiTimer);
      this.castUiTimer = -1;
    }
  }

  // 投屏期间保持后台运行（切后台/锁屏不断流；失败不影响前台投屏）
  // 长时任务统一由 CastKeepAlive 单例持有（页面/悬浮条只是“使用方”），
  // 这样悬浮移交时任务自然延续，不会出现“悬浮后释放、投屏仍在跑”的缺口。
  private startKeepAlive(): void {
    CastKeepAlive.acquire();
  }

  private stopKeepAlive(): void {
    CastKeepAlive.release();
  }

  // 退出投屏：取回电视进度同步到本地播放器
  // 一键重连上次设备（自动重连也失败后的手动兜底）：会话仍在，lastDevice 由 stop() 保留
  private reconnectCast(): void {
    if (this.castSession === null) {
      return;
    }
    Toast.info('正在重连投屏设备…');
    this.castSession.reconnect().then((ok: boolean) => {
      if (ok) {
        this.castError = '';
        this.castState = this.castSession !== null ? this.castSession.state : '';
        Toast.success('投屏已恢复');
      } else {
        Toast.error('重连失败，请确认设备已开机且在同一 Wi-Fi');
      }
    }).catch(() => {
      Toast.error('重连失败');
    });
  }

  // 读持久化的"停止后自动锁屏"开关（aboutToAppear 调用）
  private initSleepLock(): void {
    this.sleepLock = AppState.getString('sleep_lock_v1', '0') === '1';
  }

  // 锁屏浮层的时钟（应用内锁屏期间每秒刷新）
  private refreshLockClock(): void {
    const d = new Date();
    const hh = d.getHours();
    const mm = d.getMinutes();
    this.lockClock = `${hh < 10 ? '0' : ''}${hh}:${mm < 10 ? '0' : ''}${mm}`;
  }

  // ===== 睡眠定时器（纯本地倒计时；本机与投屏通用）=====
  private cycleSleep(): void {
    this.applySleep((this.sleepPresetIdx + 1) % SLEEP_PRESETS.length);
  }

  /** 设定睡眠定时档位（0 = 关闭） */
  private applySleep(idx: number): void {
    this.sleepPresetIdx = idx;
    const mins = SLEEP_PRESETS[idx];
    this.clearSleep();
    if (mins <= 0) {
      Toast.info('已关闭睡眠定时');
      return;
    }
    this.sleepLeftMs = mins * 60000;
    Toast.info(`${mins} 分钟后停止播放`);
    this.sleepTimer = setInterval(() => {
      this.sleepLeftMs -= 1000;
      if (this.sleepLeftMs <= 0) {
        this.fireSleep();
      }
    }, 1000);
  }

  private clearSleep(): void {
    if (this.sleepTimer >= 0) {
      clearInterval(this.sleepTimer);
      this.sleepTimer = -1;
    }
    this.sleepLeftMs = 0;
  }

  private fireSleep(): void {
    this.clearSleep();
    this.sleepPresetIdx = 0;
    if (this.casting && this.castSession !== null) {
      this.castSession.pause().catch(() => {});
    } else if (this.player !== null) {
      this.player.pause().catch(() => {});
      this.playing = false;
    }
    if (this.sleepLock) {
      // 停止播放 → 进入应用内锁屏：释放屏幕常亮（系统熄屏时间到也会自然锁屏）+ 全屏黑浮层
      this.applyKeepScreenOn(false);
      this.refreshLockClock();
      this.lockedBySleep = true;
      if (this.lockTimer >= 0) {
        clearInterval(this.lockTimer);
      }
      this.lockTimer = setInterval(() => {
        this.refreshLockClock();
      }, 1000);
      Toast.info('已停止播放并锁屏，点击屏幕解锁');
      return;
    }
    Toast.info('睡眠定时已到，已暂停播放');
  }

  private unlockByTap(): void {
    this.lockedBySleep = false;
    if (this.lockTimer >= 0) {
      clearInterval(this.lockTimer);
      this.lockTimer = -1;
    }
  }

  /**
   * 应用内锁屏浮层。
   * ★平台限制（2026-10-16 查 SDK 实测）：三方应用**无法锁系统屏**——
   *   `@ohos.screenLock` 只暴露 `unlockScreen`，`@ohos.power` 只有 isScreenOn/isActive/getPowerMode 等只读接口。
   *   因此"停止后自动锁屏"落地为：**释放屏幕常亮 + 全屏黑浮层（大时钟 + 点击解锁）**，
   *   观感等同于播放器锁屏；系统自身的熄屏时间一到亦会锁屏。
   */
  @Builder
  SleepLockOverlay() {
    Column({ space: 14 }) {
      Text(this.lockClock)
        .fontSize(64)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text('播放已停止')
        .fontSize(14)
        .fontColor('#B3FFFFFF')
      Text('点击屏幕解锁')
        .fontSize(12)
        .fontColor('#80FFFFFF')
        .margin({ top: 10 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#FF000000')
    .onClick(() => {
      this.unlockByTap();
    })
    .accessibilityText('播放已停止并锁屏，点击屏幕解锁')
  }

  private sleepLabel(): string {
    if (this.sleepLeftMs <= 0) {
      return '定时';
    }
    const m = Math.floor(this.sleepLeftMs / 60000);
    const s = Math.floor((this.sleepLeftMs % 60000) / 1000);
    return `${m}:${s < 10 ? '0' : ''}${s}`;
  }

  // 退出投屏：**先即时切回本机并续播，再后台等电视回真实进度做校正**。
  // ★2026-10-17 用户三连报障的根因都在这一个方法里：
  //   ① 「点了没有任何状态变化」——旧版一进来就 `await castSession.stop()`，等待期间 UI 毫无变化；
  //   ② 「延迟一段时间才生效」——该 await 要等 SOAP Stop（控制类超时 4s）+ 取进度，串行阻塞；
  //   ③ 「退出后手机不继续播」——旧版只 `p.seek(finalMs)` **没有 play()**，
  //      而投屏期间本机一直是 pause 保留实例 → 退出后停在静止画面。
  //   新顺序：快照 → 立即 cleanup（遮罩同帧消失＝点击反馈）→ 立即 seek+play 续播 → 后台 stop 仅做校正。
  async stopCast(resumeLocal: boolean = true): Promise<void> {
    if (this.castStopping) {
      return; // 防连点
    }
    this.castStopping = true;
    const castDur = this.castSession.durationMs;
    const snapMs = this.castSession.positionMs(); // 本地插值，立即可得（不等网络）
    // ① 立即退出投屏外观：遮罩与投屏控制条同帧消失，这本身就是最明确的点击反馈。
    //    ★不在这里停长时任务：③ 的 SOAP Stop 还在后台跑，需要保活把收尾请求跑完；
    //      等 Stop 返回后再释放（避免“退出后请求被挂起”）。通知栏不会重复弹（任务本来就在）。
    this.cleanupCastUi(false);
    // ② 立即在本机续播（不等 SOAP 往返）。
    //    ★换设备场景传 false：马上又要 connect + pause，续播会让本机画面闪一下
    if (resumeLocal) {
      this.resumeLocalAfterCast(snapMs);
    }
    Toast.info('已退出投屏');
    this.castStopping = false;
    // ③ 后台发 SOAP Stop；拿到电视真实进度后只做"续播进度落盘"的校正
    this.castSession.stop().then((finalMs: number) => {
      if (finalMs >= 0) {
        const dur = castDur > 0 ? castDur : this.durMs;
        if (this.resumeKey.length > 0 && dur > 0) {
          AppState.setResume(this.resumeKey, finalMs, dur);
        }
      }
    }).catch(() => {
    }).then(() => {
      // ③ 收尾请求已返回：释放长时任务（若期间又投了别的设备，release 会作用在新任务上，
      //    但 stopCast 与 doConnectCast 已用 castStopping/await 串行，正常不会重叠）
      this.stopKeepAlive();
    });
  }

  /**
   * 退出投屏后在本机续播：seek 到电视进度并 **显式 play()**。
   * ★投屏期间本机播放器是被 `pause()` 保留的实例（见 startCast 的注释），
   *   只 seek 不 play 会停在静止画面 —— 这是"退出投屏后手机上不播"的直接原因。
   */
  private resumeLocalAfterCast(ms: number): void {
    const p = this.player;
    if (p === null) {
      return;
    }
    if (ms > 0) {
      this.curMs = ms;
      try {
        p.seek(ms);
      } catch (e) {
        Logger.error(TAG, `exit cast seek: ${(e as Error).message}`);
      }
    }
    if (p.state === 'playing') {
      this.playing = true;
      return;
    }
    if (p.state === 'paused' || p.state === 'prepared' || p.state === 'completed') {
      p.play().then(() => {
        this.playing = true;
      }).catch((e: Error) => {
        Logger.error(TAG, `exit cast play: ${e.message}`);
      });
    }
  }

  // 投屏 ±10 秒（作用于电视）
  seekCastBy(deltaMs: number): void {
    if (!this.casting) {
      return;
    }
    let target = this.castSession.positionMs() + deltaMs;
    if (target < 0) {
      target = 0;
    }
    const dur = this.castDurMs > 0 ? this.castDurMs : this.durMs;
    if (dur > 0 && target > dur - 1000) {
      target = dur - 1000;
    }
    this.castPosMs = target;
    this.castDragging = true;
    this.castSession.seek(target).then(() => {
      this.castDragging = false;
    }).catch(() => {
      this.castDragging = false;
    });
    Toast.info(deltaMs > 0 ? '快进 10 秒' : '快退 10 秒');
  }

  private isLastCastDevice(d: CastDevice): boolean {
    const last = AppState.lastCastDevice();
    const lastIp = last.indexOf('\t') > 0 ? last.split('\t')[1] : '';
    return lastIp.length > 0 && d.ip === lastIp;
  }

  // 设备类别标签（按名称/厂商/型号关键词推断，帮助用户快速识别设备）
  castDeviceTag(d: CastDevice): string {
    const s = `${d.name} ${d.manufacturer} ${d.modelName}`.toLowerCase();
    if (s.indexOf('车') >= 0 || s.indexOf('car') >= 0 || s.indexOf('auto') >= 0) {
      return '车机';
    }
    if (s.indexOf('音箱') >= 0 || s.indexOf('speaker') >= 0 || s.indexOf('小爱') >= 0 ||
      s.indexOf('sound') >= 0 || s.indexOf('audio') >= 0) {
      return '音箱';
    }
    if (s.indexOf('电视') >= 0 || s.indexOf('tv') >= 0 || s.indexOf('大屏') >= 0 ||
      s.indexOf('display') >= 0 || s.indexOf('投影') >= 0) {
      return '电视';
    }
    return '';
  }

  // 品牌 · 型号（描述文档里解析出来的设备信息；为空则列表回退显示 IP）
  castDeviceMeta(d: CastDevice): string {
    const parts: string[] = [];
    if (d.manufacturer.length > 0) {
      parts.push(d.manufacturer);
    }
    if (d.modelName.length > 0 && d.modelName !== d.manufacturer) {
      parts.push(d.modelName);
    }
    return parts.join(' · ');
  }

  // 面板头部副标题：状态与设备数量概览
  castPanelSubtitle(): string {
    if (this.casting && this.castDeviceName.length > 0) {
      return `正在投屏到 ${this.castDeviceName}`;
    }
    if (this.castDevices.length > 0) {
      return `${this.castDevices.length} 台设备可用`;
    }
    if (this.castScanning) {
      return '正在搜索局域网设备…';
    }
    return '未发现设备';
  }

  // 复制投屏链接（保底路径）：经 CastProxy 代理化后拷到剪贴板，车机浏览器/VLC 粘贴即播
  private async copyCastUrl(): Promise<void> {
    try {
      const origin: string = Http.originOf(this.url);
      const url: string = await this.castProxy.urlFor(this.url, origin.length > 0 ? `${origin}/` : '', Http.ua());
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url);
      await pasteboard.getSystemPasteboard().setData(data);
      Toast.info('链接已复制：在车机浏览器或 VLC 中打开');
    } catch (e) {
      Logger.error(TAG, `copy cast url: ${(e as Error).message}`);
      Toast.error(`复制失败: ${Safe.errMsg(e)}`);
    }
  }

  // 该集是否有观看记录（与存储门槛一致，5 秒起存）：选集右上角小圆点（当前集不标）
  epWatched(idx: number): boolean {
    if (idx === this.epIndex) {
      return false;
    }
    const key = `${this.pSiteKey}_${this.pVodId}_${idx}`;
    return AppState.getResume(key) >= 5000;
  }

  toggleControls(): void {
    this.setOverlay(!this.controlsVisible);
  }

  onGestureStart(): void {
    this.gestureMode = '';
    this.seekBaseMs = this.curMs;
    this.seekTargetMs = 0;
  }

  // 手势判定：仅横向快进退（满幅 90 秒）；竖向滑动完全不接管（亮度/音量手势已按需求移除）。
  // ★PanGesture 必须配 PanDirection.Horizontal + distance:12：此前用 All + 默认
  // 5vp 距离，单击时手指的轻微移动会让持续型的 Pan 抢下手势、吞掉单击 TapGesture
  // （表现为「点击画面显隐控制层失效」——拖动进度条后手指未完全静止时尤其明显）。
  onGestureMove(e: GestureEvent): void {
    const dx = e.offsetX;
    if (this.gestureMode.length === 0) {
      if (Math.abs(dx) < 12) {
        return;
      }
      this.gestureMode = 'seek';
      this.castDragging = true; // 投屏中防 1s 刷新打扰
      this.previewFromGesture = true; // 画面横滑：气泡居中展示（进度条路径为贴条展示）
      this.onSeekDragStart(this.seekBaseMs); // 横滑快进与进度条共用预览气泡
    }
    // 满幅滑动 = 90 秒；宽度按当前方向取（竖屏用 portW——此前恒用 landW，
    // 竖屏下 landW 未更新会退化成 1，轻扫就是几十分钟）
    const base = this.landscape ? this.landW : this.portW;
    const delta = dx / Math.max(base, 1) * 90000;
    const maxMs = this.durMs > 0 ? this.durMs : this.seekBaseMs + delta;
    const target = Math.min(Math.max(this.seekBaseMs + delta, 0), maxMs);
    this.seekTargetMs = target;
    // 反馈走预览气泡（时间实时跟随）。★不能再用 Toast.info——每个 Move 事件重发
    // 一次系统 Toast，动画反复重头播：文字半透明显灰，停住后微动仍持续触发=闪烁
    this.previewMs = target;
    this.updatePreviewX(target);
    this.seekPreviewDebounced(target);
  }

  onGestureEnd(): void {
    if (this.gestureMode === 'seek' && this.seekTargetMs > 0) {
      this.seekTo(this.seekTargetMs);
    }
    this.gestureMode = '';
    this.seekTargetMs = 0;
    this.castDragging = false;
    if (this.previewShow) {
      this.onSeekDragEnd(); // 收起气泡并释放预览解码器
    }
  }

  releasePlayer(): void {
    const p = this.player;
    if (p !== null) {
      p.release().catch(() => {});
      this.player = null;
    }
  }

  // 释放拖动预览解码器（闲置过期/换源/退出页面）
  private releasePreviewPlayer(): void {
    this.previewSeq++;
    if (this.previewDebounce >= 0) {
      clearTimeout(this.previewDebounce);
      this.previewDebounce = -1;
    }
    if (this.previewReleaseTimer >= 0) {
      clearTimeout(this.previewReleaseTimer);
      this.previewReleaseTimer = -1;
    }
    const pp = this.previewPlayer;
    this.previewPlayer = null;
    this.previewHasFrame = false;
    if (pp !== null) {
      pp.release().catch(() => {});
    }
  }

  // 注意：不能用 get 访问器——ArkTS 转换会丢弃 struct 内的自定义 getter
  videoAspect(): number {
    return this.videoH > 0 ? this.videoW / this.videoH : 16 / 9;
  }

  boxAspect(): number {
    if (this.ratioMode === 1) {
      return 16 / 9;
    }
    if (this.ratioMode === 2) {
      return 4 / 3;
    }
    return this.videoAspect();
  }

  ratioLabel(): string {
    if (this.ratioMode === 1) {
      return '16:9';
    }
    if (this.ratioMode === 2) {
      return '4:3';
    }
    if (this.ratioMode === 3) {
      return '拉伸';
    }
    return '适应';
  }

  // 竖屏视频容器高度：盒子高度保持固定（16:9；4:3 模式更高；拉伸固定 232），保证页面布局稳定。
  // 画面由 surface 在盒内按目标比例等比居中（见 surfaceW/H）：宽画幅上下留黑、
  // 竖屏视频左右留黑，均不拉伸。
  videoBoxH(): number {
    // 竖屏视频全屏：与横屏全屏同款占用——视频顶格撑满整屏（系统条已隐藏，
    // 根 padding 也随之取消，顶栏/底栏自行避让叠加）
    if (this.portraitFull) {
      try {
        return px2vp(display.getDefaultDisplaySync().height);
      } catch (e) {
        return 560;
      }
    }
    // 非全屏：保持页面原有的视频区域高度（竖屏视频等比显示、左右留黑，不改区域高度）
    if (this.landscape || this.portW <= 0) {
      return 232;
    }
    if (this.ratioMode === 3) {
      return 232;
    }
    if (this.ratioMode === 1) {
      return this.portW * 9 / 16;
    }
    if (this.ratioMode === 2) {
      return this.portW * 3 / 4;
    }
    return this.portW * 9 / 16;
  }

  // surface 即最终画面尺寸——AVPlayer 会把视频拉伸铺满 surface，比例不符即变形。
  // 因此竖屏（含竖屏全屏）与横屏全屏都必须让 surface 按「目标比例」等比：
  //   适应 = 视频真实比例（等不到时按 16:9 兜底）；16:9 / 4:3 = 对应模式比例；拉伸 = 铺满。
  isPortraitVideo(): boolean {
    const va = this.videoAspect();
    return va > 0 && va < 0.95;
  }

  surfaceW(): number {
    // 竖屏（含竖屏全屏）：surface 按目标比例等比、居中留黑。
    // ★此前只对竖屏视频(va<0.95)做等比，横向视频直接铺满 16:9 盒 → 宽画幅(2.39:1 等)
    // 被横向拉扁（用户报障：竖屏"适应"仍是拉伸）；现与横屏同一套等比逻辑。
    if (!this.landscape) {
      if (this.ratioMode === 3) {
        return 0; // 拉伸模式：铺满视频盒
      }
      const va = this.boxAspect();
      const bh = this.videoBoxH();
      const pw = this.portW > 0 ? this.portW : 360;
      return Math.min(pw, bh * va);
    }
    if (this.ratioMode === 3 || this.landW <= 0 || this.landH <= 0) {
      return 0; // 0 = 铺满（调用处按 100% 处理）
    }
    const a = this.boxAspect();
    return a >= this.landW / this.landH ? 0 : this.landH * a;
  }

  surfaceH(): number {
    if (!this.landscape) {
      if (this.ratioMode === 3) {
        return 0;
      }
      const va = this.boxAspect();
      const w = this.surfaceW();
      return w > 0 ? w / va : 0;
    }
    if (this.ratioMode === 3 || this.landW <= 0 || this.landH <= 0) {
      return 0;
    }
    const a = this.boxAspect();
    return a >= this.landW / this.landH ? this.landW / a : 0;
  }

  // 说明：原 togglePortraitFull() 已删除。它只翻转 portraitFull 并直接改系统条，
  // 自「全屏」按钮统一走 setLandscape(true/false) 后已无调用方；
  // 留着是隐患（误调用会绕过 setLandscape 的状态一致性，直接破坏沉浸态标志）。

  // 读取系统媒体音量并监听变化（只读展示，不支持在此控件上调整）
  // 注意：onPageShow 每次回前台都会调用，必须防重复注册（否则监听器泄漏+重复回调）
  initVolumeWatcher(): void {
    if (this.volumeMgr !== null) {
      return;
    }
    try {
      const mgr = audio.getAudioManager();
      this.volumeMgr = mgr.getVolumeManager();
      const refresh = (): void => {
        mgr.getVolume(audio.AudioVolumeType.MEDIA).then((v: number) => {
          mgr.getMaxVolume(audio.AudioVolumeType.MEDIA).then((max: number) => {
            this.vol = max > 0 ? v / max : 0;
          }).catch(() => {});
        }).catch(() => {});
      };
      refresh();
      this.volumeMgr.on('volumeChange', (event: audio.VolumeEvent) => {
        if (event.volumeType === audio.AudioVolumeType.MEDIA) {
          refresh();
        }
      });
    } catch (e) {
      Logger.error(TAG, `volume watcher: ${(e as Error).message}`);
    }
  }

  applySpeed(idx: number): void {
    const p = this.player;
    if (p === null) {
      return;
    }
    this.speedIdx = idx;
    try {
      p.setSpeed(Player.SPEEDS[idx]);
    } catch (e) {
      Logger.error(TAG, `setSpeed: ${(e as Error).message}`);
    }
  }

  cycleSpeed(): void {
    this.applySpeed((this.speedIdx + 1) % Player.SPEEDS.length);
    Toast.info(`倍速 ${Player.SPEED_LABELS[this.speedIdx]}`);
  }

  // 长按临时倍速：按住 3 倍速，松手恢复（系统枚举支持到 3.0x，旧版"仅到 2x"结论已过时）
  boostStart(): void {
    if (this.speedBoost) {
      return;
    }
    this.speedBoost = true;
    const p = this.player;
    if (p !== null) {
      try {
        p.setSpeed(media.PlaybackSpeed.SPEED_FORWARD_3_00_X);
        Toast.info('3.0x 倍速中');
      } catch (e) {
        Logger.error(TAG, `boost: ${(e as Error).message}`);
      }
    }
  }

  boostEnd(): void {
    if (!this.speedBoost) {
      return;
    }
    this.speedBoost = false;
    this.applySpeed(this.speedIdx);
  }

  private scheduleResumeHintHide(): void {
    setTimeout(() => {
      this.resumeHint = '';
    }, 2500);
  }

  // 横屏选集/换线路面板开关
  toggleEpPanel(): void {
    this.showEpPanel = !this.showEpPanel;
    if (this.showEpPanel) {
      this.clearHideTimer();
      this.controlsVisible = true;
      if (this.allGroups.length > 1) {
        this.scanLineStats(); // 打开面板即刷新线路探测（延迟/清晰度）
      }
    } else {
      this.scheduleHide();
    }
  }

  // ===== 换线路面板与探测 =====

  /** 竖屏「换线路」底部弹层开关 */
  toggleLinePanel(): void {
    if (this.showLinePanel) {
      this.closeLinePanel();
      return;
    }
    if (this.allGroups.length <= 1) {
      return;
    }
    this.showLinePanel = true;
    this.scanLineStats();
  }

  private closeLinePanel(): void {
    this.showLinePanel = false;
    this.lineProbeSeq++; // 作废在途探测回调
  }

  /** 各线路探测：跳过当前线路（已在播放=最强可用信号），其余测延迟+清晰度 */
  private async scanLineStats(): Promise<void> {
    const seq = ++this.lineProbeSeq;
    const n = this.allGroups.length;
    const ms: number[] = [];
    const res: string[] = [];
    for (let i = 0; i < n; i++) {
      ms.push(-2);
      res.push('');
    }
    this.lineStatMs = ms;
    this.lineStatRes = res;
    const tasks: Promise<void>[] = [];
    for (let gi = 0; gi < n; gi++) {
      if (gi === this.groupIdx) {
        continue;
      }
      tasks.push(this.probeLine(gi, seq));
    }
    // 分批并发（每批 3）：带请求头拉小体积清单，压力可控
    for (let s = 0; s < tasks.length; s += 3) {
      await Promise.all(tasks.slice(s, s + 3));
      if (seq !== this.lineProbeSeq) {
        return;
      }
    }
  }

  /** 探测单条线路：type3 先经蜘蛛解析（用该线路的 flag），再 HTTP 探测 */
  private async probeLine(gi: number, seq: number): Promise<void> {
    // ★投屏中不做探测：电视正在拉流，手机再并发拉清单会与电视争抢 WiFi 带宽
    //   （用户 2026-10-15 要求"电视以最快网速播放"）。面板显示"投屏中"即可。
    if (this.casting) {
      return;
    }
    let ms = -1;
    let res = '';
    try {
      const g = this.allGroups[gi];
      const eps = Player.toEpisodes(g.episodes);
      if (eps.length > 0) {
        const idx = Math.min(this.epIndex, eps.length - 1);
        let url = eps[idx].url;
        let headers: Record<string, string> | null = null;
        const site = this.jsSite;
        if (site !== null) {
          const r = await JsSpider.play(site, g.from, url);
          url = r.url;
          headers = Object.keys(r.headers).length > 0 ? r.headers : null;
        }
        if (url.length > 0) {
          const pr: LineProbeResult = await LineProbe.probe(url, headers);
          ms = pr.ms;
          res = pr.res;
        }
      }
    } catch (e) {
      ms = -1;
    }
    if (seq !== this.lineProbeSeq) {
      return;
    }
    const msArr = this.lineStatMs.slice();
    const resArr = this.lineStatRes.slice();
    if (gi < msArr.length) {
      msArr[gi] = ms;
      resArr[gi] = res;
      this.lineStatMs = msArr;
      this.lineStatRes = resArr;
    }
  }

  /** 线路一行摘要（横屏胶囊两行显示用） */
  private lineStatText(gi: number): string {
    if (gi === this.groupIdx) {
      return '播放中';
    }
    const ms = gi < this.lineStatMs.length ? this.lineStatMs[gi] : -2;
    if (ms === -2) {
      return '检测中…';
    }
    if (ms < 0) {
      return '不可用';
    }
    const res = gi < this.lineStatRes.length ? this.lineStatRes[gi] : '';
    return res.length > 0 ? `${res} · ${ms}ms` : `${ms}ms`;
  }

  /** 线路探测耗时取值（越界安全）：-2=未测 / -1=不可用 / ≥0=ms */
  private statMsOf(gi: number): number {
    return gi >= 0 && gi < this.lineStatMs.length ? this.lineStatMs[gi] : -2;
  }

  /** 线路探测清晰度取值（越界安全） */
  private statResOf(gi: number): string {
    return gi >= 0 && gi < this.lineStatRes.length ? this.lineStatRes[gi] : '';
  }

  /** 线路一行右侧详情（竖屏弹层：延迟徽标 + 清晰度徽标） */
  @Builder
  LineStatBadges(gi: number) {
    if (gi === this.groupIdx) {
      Text('播放中')
        .fontSize(9)
        .fontColor('#FF8A3D')
        .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        .backgroundColor('#1AFF8A3D')
        .borderRadius(7)
    } else if (this.statMsOf(gi) === -2) {
      Text('检测中…')
        .fontSize(9)
        .fontColor('#80FFFFFF')
    } else if (this.statMsOf(gi) < 0) {
      Text('线路不可用')
        .fontSize(9)
        .fontColor('#E86A6A')
    } else {
      Row({ space: 6 }) {
        if (this.statResOf(gi).length > 0) {
          Text(this.statResOf(gi))
            .fontSize(9)
            .fontColor('#B3FFFFFF')
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .backgroundColor('#26FFFFFF')
            .borderRadius(7)
        }
        Text(`${this.statMsOf(gi)} ms`)
          .fontSize(9)
          .fontColor(this.statMsOf(gi) <= 500 ? '#7ED957'
            : (this.statMsOf(gi) <= 1500 ? '#E5C07B' : '#E86A6A'))
      }
    }
  }

  /** 线路列表（竖屏弹层）：名称 + 探测徽标 + 切换 */
  @Builder
  LineListBody() {
    Scroll() {
      Column({ space: 8 }) {
        ForEach(this.allGroups, (g: PlayGroup, gi: number) => {
          Row({ space: 10 }) {
            Text(g.from.length > 0 ? g.from : `线路${gi + 1}`)
              .fontSize(14)
              .fontColor(gi === this.groupIdx ? '#FF8A3D' : '#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            this.LineStatBadges(gi)
            if (gi !== this.groupIdx) {
              Text('切换')
                .fontSize(11)
                .fontColor('#FF8A3D')
                .padding({ left: 8, right: 2 })
            }
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 11, bottom: 11 })
          .backgroundColor(gi === this.groupIdx ? '#1AFF8A3D' : '#14FFFFFF')
          .borderRadius(10)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
          .accessibilityText('切换')
          .onClick(() => {
            if (gi !== this.groupIdx) {
              this.switchLine(gi);
            }
          })
        }, (g: PlayGroup, gi: number) =>
          `${gi}_${g.from}_${gi === this.groupIdx ? 1 : 0}_${gi < this.lineStatMs.length ? this.lineStatMs[gi] : -2}_${gi < this.lineStatRes.length ? this.lineStatRes[gi] : ''}`)
      }
      .width('100%')
    }
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .constraintSize({ maxHeight: 360 })
    .width('100%')
  }

  // 切换播放线路（播放组）：**保持当前集与播放进度**，从同一位置继续。
  // （旧实现从新线路第 1 集从头播——用户报障：换线路不该丢进度）
  switchLine(gi: number): void {
    if (gi < 0 || gi >= this.allGroups.length || gi === this.groupIdx) {
      return;
    }
    const eps = Player.toEpisodes(this.allGroups[gi].episodes);
    if (eps.length === 0) {
      return;
    }
    // 集对齐：优先同名集；否则同序号（越界时取新线路最后一集）
    let target = Math.min(this.epIndex, eps.length - 1);
    let curName = '';
    if (this.epIndex >= 0 && this.epIndex < this.episodes.length) {
      curName = this.episodes[this.epIndex].name;
    }
    if (curName.length > 0) {
      for (let i = 0; i < eps.length; i++) {
        if (eps[i].name === curName) {
          target = i;
          break;
        }
      }
    }
    // 切换位置：本地取当前进度；投屏取电视端实际进度
    let posMs = this.curMs;
    if (this.casting) {
      const tvPos = this.castSession.positionMs();
      posMs = tvPos > 0 ? tvPos : this.castPosMs;
    }
    // 保存本集进度（线路切换不丢续播点）
    if (this.resumeKey.length > 0 && this.durMs > 0 && posMs > 0) {
      AppState.setResume(this.resumeKey, posMs, this.durMs);
    }
    this.groupIdx = gi;
    this.episodes = eps;
    this.syncEpDs();
    this.epIndex = target;
    this.curMs = posMs;
    this.lastSaveMs = posMs;
    this.errRetried = false;
    this.resumeKey = `${this.pSiteKey}_${this.pVodId}_${target}`;
    this.url = eps[target].url;
    this.title = `${this.pVodName} · ${eps[target].name}`;
    // 换线路后 flag 随之变化：type3 源解析播放地址时必须用新线路名
    this.pPlayFlag = this.allGroups[gi].from;
    // 续播定位：本地在 prepared 后跳转；投屏由 startPlayback 的起播 Seek 完成
    this.lineSwitchMs = posMs > 0 ? posMs : -1;
    this.showLinePanel = false;
    this.autoSrcTriedUrl = ''; // 手动换线路：新地址重新获得自动换源资格
    this.startSource(this.url);
    if (this.casting) {
      // 投屏中：本地只加载不播放（避免双重声音），同时把新线路投到电视（带进度）
      this.wantPlay = false;
      this.castEpisodeTo(this.url, posMs);
    }
    Toast.info(`已切换线路：${this.groupName().length > 0 ? this.groupName() : `线路${gi + 1}`}`);
  }

  // 编码 mime → 友好名
  private static codecLabel(mime: string): string {
    const m = mime.toLowerCase();
    if (m.indexOf('avc') >= 0 || m.indexOf('h264') >= 0) {
      return 'H.264';
    }
    if (m.indexOf('hevc') >= 0 || m.indexOf('h265') >= 0) {
      return 'H.265';
    }
    if (m.indexOf('av01') >= 0 || m.indexOf('av1') >= 0) {
      return 'AV1';
    }
    if (m.indexOf('mp4a') >= 0 || m.indexOf('aac') >= 0) {
      return 'AAC';
    }
    if (m.indexOf('opus') >= 0) {
      return 'Opus';
    }
    if (m.indexOf('flac') >= 0) {
      return 'FLAC';
    }
    if (m.indexOf('mp3') >= 0 || m.indexOf('mpeg') >= 0) {
      return 'MP3';
    }
    return mime.replace('video/', '').replace('audio/', '').toUpperCase();
  }

  // 音轨循环切换（仅多音轨时可用）
  cycleAudio(): void {
    const p = this.player;
    if (p === null || this.audioTracks.length < 2) {
      return;
    }
    const next = (this.audioSel + 1) % this.audioTracks.length;
    p.selectTrack(this.audioTracks[next]).then(() => {
      this.audioSel = next;
      Toast.info(`音轨 ${next + 1}/${this.audioTracks.length}`);
    }).catch((e: Error) => {
      Logger.error(TAG, `selectTrack audio: ${e.message}`);
    });
  }

  // 字幕循环切换：关闭 → 轨1 → 轨2 → ... → 关闭
  cycleSubtitle(): void {
    const p = this.player;
    if (p === null || this.subTracks.length === 0) {
      return;
    }
    const total = this.subTracks.length + 1;
    const next = (this.subSel + 1 + 1) % total - 1; // 当前序号(0=关)推进一格
    if (this.subSel >= 0) {
      p.deselectTrack(this.subTracks[this.subSel]).catch(() => {});
    }
    if (next >= 0) {
      p.selectTrack(this.subTracks[next]).then(() => {
        this.subSel = next;
        Toast.info(`字幕 ${next + 1}/${this.subTracks.length}`);
      }).catch((e: Error) => {
        Logger.error(TAG, `selectTrack sub: ${e.message}`);
      });
    } else {
      this.subSel = -1;
      Toast.info('字幕已关闭');
    }
  }

  // 当前线路名（播放组）
  groupName(): string {
    if (this.groupIdx >= 0 && this.groupIdx < this.allGroups.length) {
      return this.allGroups[this.groupIdx].from;
    }
    return '';
  }

  // 读取轨道信息：编码/内嵌字幕轨数量（prepared 后调用）
  async loadTrackInfo(): Promise<void> {
    const p = this.player;
    if (p === null) {
      return;
    }
    try {
      let tracks = await p.getTrackDescription();
      if (tracks.length === 0) {
        await new Promise<void>((resolve) => {
          setTimeout(() => {
            resolve();
          }, 1500);
        });
        tracks = await p.getTrackDescription();
      }
      let vc = '';
      let ac = '';
      let subs = 0;
      let fps = 0;
      this.audioTracks = [];
      this.subTracks = [];
      this.audioSel = 0;
      this.subSel = -1;
      for (let i = 0; i < tracks.length; i++) {
        const t = tracks[i];
        // track_type 为数字（0=audio,1=video,2=subtitle），track_name 为 'video'/'audio' 等字符串
        const name = `${t['track_name'] ?? ''}`.toLowerCase();
        const tt = `${t['track_type'] ?? ''}`;
        const mime = `${t['codec_mime'] ?? ''}`;
        const isVideo = name.indexOf('video') >= 0 || tt === '1';
        const isAudio = name.indexOf('audio') >= 0 || tt === '0';
        const isSub = name.indexOf('subtitle') >= 0 || name.indexOf('text') >= 0 || tt === '2';
        if (isVideo) {
          if (vc.length === 0) {
            vc = Player.codecLabel(mime);
          }
          if (typeof t['frame_rate'] === 'number' && (t['frame_rate'] as number) > 0) {
            fps = Math.round((t['frame_rate'] as number) / 100);
          }
          if (this.videoW === 0 && typeof t['width'] === 'number' && (t['width'] as number) > 0) {
            this.videoW = t['width'] as number;
            this.videoH = typeof t['height'] === 'number' ? t['height'] as number : 0;
          }
        } else if (isAudio) {
          if (ac.length === 0) {
            ac = Player.codecLabel(mime);
          }
          if (typeof t['track_index'] === 'number') {
            this.audioTracks.push(t['track_index'] as number);
          }
        } else if (isSub) {
          subs++;
          if (typeof t['track_index'] === 'number') {
            this.subTracks.push(t['track_index'] as number);
          }
        }
      }
      this.videoCodec = vc;
      this.audioCodec = ac;
      this.subtitleCount = subs;
      this.fps = fps;
      Logger.info(TAG, `tracks: v=${vc} a=${ac} subs=${subs} fps=${fps} n=${tracks.length}`);
    } catch (e) {
      Logger.error(TAG, `trackInfo: ${(e as Error).message}`);
    }
  }

  exitPlayer(): void {
    this.restoreOrientation();
    NavStack.pop();
  }

  // 注意：不能用 get 访问器——ArkTS 转换会丢弃 struct 内的自定义 getter
  canPrev(): boolean {
    return this.episodes.length > 0 && this.epIndex > 0;
  }

  canNext(): boolean {
    return this.episodes.length > 0 && this.epIndex < this.episodes.length - 1;
  }

  // 投屏面板内容（横屏右侧 / 竖屏底部）
  @Builder
  CastPanelBody(isPortrait: boolean) {
    Column({ space: 10 }) {
      // 竖屏底部面板的拖拽柄：明确的面板边界（否则与上方播放区混成一体）
      if (isPortrait) {
        Row() {
          Row()
            .width(36)
            .height(4)
            .backgroundColor('#40FFFFFF')
            .borderRadius(2)
        }
        .width('100%')
        .height(20)
        .justifyContent(FlexAlign.Center)
        .margin({ top: -6, bottom: -6 })
        // 拖拽柄：向下滑超过阈值即关闭面板（用户 2026-10-16 要求）
        .gesture(
          PanGesture({ direction: PanDirection.Vertical, distance: 6 })
            .onActionUpdate((e: GestureEvent) => {
              const dy: number = e.offsetY;
              this.castPanelDragY = dy > 0 ? dy : 0;
            })
            .onActionEnd(() => {
              const close: boolean = this.castPanelDragY > 80;
              this.castPanelDragY = 0;
              if (close) {
                this.showCastPanel = false;
              }
            })
        )
      }

      // 头部：标题块 + 功能行（兼容转发/复制链接/搜索设备同一行、统一高度）
      Column({ space: 10 }) {
        Column({ space: 2 }) {
          Text(this.casting ? '投屏中' : '投屏')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
          Text(this.castPanelSubtitle())
            .fontSize(10)
            .fontColor('#80FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        Row({ space: 8 }) {
          // 兼容转发开关（防盗链源直连被拒时打开）
          Row({ space: 5 }) {
            Image($r('app.media.ic_check'))
              .width(13)
              .height(13)
              .fillColor(this.castCompat ? '#FF8A3D' : '#66FFFFFF')
            Text('兼容转发')
              .fontSize(10.5)
              .fontColor(this.castCompat ? '#FF8A3D' : '#B3FFFFFF')
          }
          .height(30)
          .padding({ left: 10, right: 10 })
          .backgroundColor(this.castCompat ? '#1AFF8A3D' : '#14FFFFFF')
          .borderRadius(15)
          .accessibilityText('兼容转发开关')
          .onClick(() => {
            this.castCompat = !this.castCompat;
            AppState.setCastCompat(this.castCompat);
            if (!this.castCompat) {
              this.castProxy.stop();
            }
            Toast.info(this.castCompat ? '兼容转发已开启（下次投屏生效）' : '兼容转发已关闭');
          })

          // 复制投屏链接（浏览器 / VLC 打开代理链接即可播放）
          Text('复制链接')
            .fontSize(10.5)
            .fontColor('#B3FFFFFF')
            .height(30)
            .padding({ left: 12, right: 12 })
            .backgroundColor('#14FFFFFF')
            .borderRadius(15)
            .accessibilityText('复制投屏链接')
            .onClick(() => {
              this.copyCastUrl();
            })

          Blank()

          // 搜索设备 / 搜索中（与上方功能胶囊同高）
          if (this.castScanning) {
            Row({ space: 6 }) {
              LoadingProgress()
                .width(14)
                .height(14)
                .color('#B3FFFFFF')
              Text('搜索中')
                .fontSize(10)
                .fontColor('#B3FFFFFF')
            }
            .height(30)
            .padding({ left: 12, right: 12 })
            .backgroundColor('#14FFFFFF')
            .borderRadius(15)
          } else {
            Text('搜索设备')
              .fontSize(10.5)
              .fontColor('#FF8A3D')
              .height(30)
              .padding({ left: 12, right: 12 })
              .backgroundColor('#1AFFFFFF')
              .borderRadius(15)
              .accessibilityText('搜索设备')
              .onClick(() => {
                this.startCastScan();
              })
          }
        }
        .width('100%')
      }
      .width('100%')

      if (this.castError.length > 0) {
        Row({ space: 8 }) {
          Text(this.castError)
            .fontSize(11)
            .fontColor('#FF7A7A')
            .layoutWeight(1)
          // 一键重连上次设备（自动重连也失败后的手动兜底；会话仍在，lastDevice 保留）
          if (this.casting) {
            Text('重连')
              .fontSize(10.5)
              .fontColor('#FFFFFF')
              .height(26)
              .padding({ left: 14, right: 14 })
              .backgroundColor('#FF8A3D')
              .borderRadius(13)
              .accessibilityText('重连投屏设备')
              .onClick(() => {
                this.reconnectCast();
              })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.castDevices.length === 0) {
        Column({ space: 10 }) {
          Image($r('app.media.ic_tv'))
            .width(40)
            .height(40)
            .fillColor('#4DFFFFFF')
          Text(this.castScanning ? '正在搜索局域网设备…' : '未发现投屏设备')
            .fontSize(12.5)
            .fontColor('#B3FFFFFF')
          Text('请确保手机与设备连接同一 Wi-Fi，且设备已开启投屏功能')
            .fontSize(10)
            .fontColor('#59FFFFFF')
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.castDevices, (d: CastDevice) => {
              Row({ space: 12 }) {
                // 设备图标：连接中高亮
                Stack() {
                  Image($r('app.media.ic_tv'))
                    .width(22)
                    .height(22)
                    .fillColor('#F2FFFFFF')
                }
                .width(42)
                .height(42)
                .backgroundColor(this.castConnecting === d.udn ? '#26FF8A3D' : '#14FFFFFF')
                .borderRadius(11)

                Column({ space: 3 }) {
                  Text(d.name)
                    .fontSize(13.5)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  // 元信息行：类别标签 + 上次投屏标记 + 品牌·型号（无型号回退 IP）
                  Row({ space: 5 }) {
                    if (this.castDeviceTag(d).length > 0) {
                      Text(this.castDeviceTag(d))
                        .fontSize(9)
                        .fontColor('#CCFFFFFF')
                        .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                        .backgroundColor('#1FFFFFFF')
                        .borderRadius(4)
                    }
                    if (this.isLastCastDevice(d)) {
                      Text('上次投屏')
                        .fontSize(9)
                        .fontColor('#FF8A3D')
                        .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                        .backgroundColor('#1AFF8A3D')
                        .borderRadius(4)
                    }
                    Text(this.castDeviceMeta(d).length > 0 ? this.castDeviceMeta(d) : d.ip)
                      .fontSize(10)
                      .fontColor('#80FFFFFF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  }
                  .width('100%')
                  if (this.castDeviceMeta(d).length > 0) {
                    Text(d.ip)
                      .fontSize(9.5)
                      .fontColor('#59FFFFFF')
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                if (this.casting && this.castDeviceName === d.name) {
                  Row({ space: 5 }) {
                    Circle()
                      .width(6)
                      .height(6)
                      .fill('#FF8A3D')
                    Text('投屏中')
                      .fontSize(10)
                      .fontColor('#FF8A3D')
                  }
                } else if (this.castConnecting === d.udn) {
                  LoadingProgress()
                    .width(16)
                    .height(16)
                    .color('#FF8A3D')
                }
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 11, bottom: 11 })
              .backgroundColor('#14FFFFFF')
              .borderRadius(10)
              .onClick(() => {
                this.connectCast(d);
              })
            }, (d: CastDevice) => `${d.udn}_${d.ip}_${this.castConnecting === d.udn ? 1 : 0}_${this.isLastCastDevice(d) ? 1 : 0}`)
          }
          .width('100%')
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .align(Alignment.Top)
      }
    }
    .width(isPortrait ? '100%' : '42%')
    .height(isPortrait ? '58%' : '100%')
    // ★横屏顶部与设置面板同样**避让系统状态栏**（`statusBarH + 12`）；竖屏是底部弹层，不涉及
    .padding({
      left: 14,
      right: 14,
      top: isPortrait ? 8 : this.statusBarH + 12,
      bottom: isPortrait ? 14 + this.safeBottom : 14
    })
    // ★与「设置」侧栏同一套**毛玻璃**（用户 2026-10-17："投屏弹窗样式应与设置面板一致"）：
    //   中性黑灰半透明底 `#66000000` + `COMPONENT_THICK` 材质（不带色偏），
    //   并去掉原来的实底 `#FF121218` 与顶部 1px 描边（设置面板同样没有轮廓线）。
    .backgroundColor('#66000000')
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
    .alignItems(HorizontalAlign.Start)
    .borderRadius(isPortrait ? { topLeft: 16, topRight: 16 } : 0)
    // 竖屏拖拽柄下拖时的实时位移（松手复位或关闭）
    .translate({ y: isPortrait ? this.castPanelDragY : 0 })
  }

  // 全屏「设置」侧边栏：把控制条右侧的 画幅 / 定时 / 选集 统一收进来（用户 2026-10-16 要求）
  // 全屏「设置」侧边栏（42% 宽、右侧滑入）：
  //  ★三点定稿（用户 2026-10-16）：
  //   ① 顶部让开**系统状态栏**（+ statusBarH），不再被状态栏压住；
  //   ② 配色对齐新 UI：**选中 = 主色实底 + 白字**、未选中 = 半透明白底 + 白字，标签提亮（不用灰字）；
  //   ③ 只保留**音量**（去掉亮度），且做成**极简读数放在标题行右侧**（小喇叭 + 百分比）。
  //  选集置顶且面板内直接点号切集（第二十二批定稿）。
  @Builder
  SetPanelBody() {
    Scroll() {
      Column({ space: 14 }) {
        // ===== 标题行 + 音量（极简读数：小图标 + 百分比，不做电平行）=====
        Row() {
          Column({ space: 2 }) {
            Text('设置')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
            Text('播放选项')
              .fontSize(10)
              .fontColor('#B3FFFFFF')
          }
          .alignItems(HorizontalAlign.Start)

          Blank()

          Row({ space: 4 }) {
            Image($r('app.media.ic_volume'))
              .width(15)
              .height(15)
              .fillColor('#FFFFFF')
            Text(`${Math.round(this.vol * 100)}%`)
              .fontSize(12)
              .fontColor('#FFFFFF')
          }
          .accessibilityText(`当前音量 ${Math.round(this.vol * 100)}%（只读，用系统音量键调节）`)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // ===== 选集（置顶）=====
        Column({ space: 8 }) {
          Row() {
            Text('选集')
              .fontSize(11)
              .fontColor('#CCFFFFFF')
            Blank()
            Text(`第 ${this.epIndex + 1} / ${this.episodes.length} 集`)
              .fontSize(10)
              .fontColor('#CCFFFFFF')
            Text(this.epGridOpen ? '收起 ▴' : '展开 ▾')
              .fontSize(11)
              .fontColor('#FFFFFF')
              .padding({ left: 10, right: 6, top: 4, bottom: 4 })
              .accessibilityText(this.epGridOpen ? '收起剧集列表' : '展开全部剧集')
              .onClick(() => {
                if (!this.setPanelTappable()) {
                  return;
                }
                this.epGridOpen = !this.epGridOpen;
              })
          }
          .width('100%')

          // 线路（多线路才出现；就在选集标题下，换线路不用再进二级面板）
          if (this.allGroups.length > 1) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.allGroups, (g: PlayGroup, gi: number) => {
                  Text(g.from.length > 0 ? g.from : `线路${gi + 1}`)
                    .fontSize(11)
                    .fontColor('#FFFFFF')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                    .backgroundColor(this.groupIdx === gi ? $r('app.color.tv_primary') : '#1FFFFFFF')
                    .borderRadius(11)
                    .onClick(() => {
                      if (!this.setPanelTappable() || gi === this.groupIdx) {
                        return;
                      }
                      this.switchLine(gi);
                    })
                }, (g: PlayGroup, gi: number) => `set_${gi}_${g.from}_${this.groupIdx === gi ? 1 : 0}`)
              }
              .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          // 收起（默认）：只显示当前集所在行 —— 与其他分区的间距自然是正常的 14vp，
          // 不再像"固定 150 高的空网格"那样给画幅留一大块空白（用户 2026-10-16）
          if (!this.epGridOpen) {
            Row({ space: 8 }) {
              ForEach(this.currentEpRow(), (idx: number) => {
                Column() {
                  this.EpCell(idx)
                }
                .layoutWeight(1)
              }, (idx: number) => `eprow_${idx}_${idx === this.epIndex ? 1 : 0}_${this.epWatched(idx) ? 1 : 0}_${this.episodes.length}`)
            }
            .width('100%')
          } else {
            // 展开：本面板内直接铺开全部集数（4 列、可滚动），集数多也方便切
            Grid() {
              LazyForEach(this.epDs, (ep: Episode, idx: number) => {
                GridItem() {
                  this.EpCell(idx)
                }
              }, (ep: Episode, idx: number) =>
                `setep_${idx}_${ep.url}_${idx === this.epIndex ? 1 : 0}_${this.epWatched(idx) ? 1 : 0}`)
            }
            .columnsTemplate(this.episodes.length === 1 ? '1fr' : '1fr 1fr 1fr 1fr') // 单集 → 拉满
            .columnsGap(8)
            .rowsGap(8)
            .height(this.epGridH()) // 自适应内容高度（集数多时封顶 190，可滚动）
            .scrollBar(BarState.Off)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        // 画幅（★投屏时置灰：只影响本机画面显示，对电视端无效 —— 用户要求"不能影响投屏端的项置灰"）
        Column({ space: 8 }) {
          Text(this.casting ? '画幅（投屏中不可用）' : '画幅')
            .fontSize(11)
            .fontColor('#CCFFFFFF')
            .opacity(this.casting ? 0.6 : 1)
          Row({ space: 8 }) {
            ForEach(RATIO_LABELS, (lb: string, i: number) => {
              Text(lb)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor(this.ratioMode === i ? $r('app.color.tv_primary') : '#1FFFFFFF')
                .borderRadius(14)
                .opacity(this.casting ? 0.35 : 1)
                .accessibilityText(this.casting ? '画幅比例（投屏中不可用）' : '画幅比例')
                .onClick(() => {
                  if (this.casting) {
                    return; // 投屏中不改变本机画幅（无意义）
                  }
                  if (!this.setPanelTappable()) {
                    return;
                  }
                  this.ratioMode = i;
                })
            }, (lb: string) => lb)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        // 睡眠定时（标题行右侧实时显示剩余时间；下方是档位 + 锁屏开关）
        Column({ space: 8 }) {
          Row() {
            Text('定时')
              .fontSize(11)
              .fontColor('#CCFFFFFF')
            Blank()
            if (this.sleepLeftMs > 0) {
              Text(`还剩 ${this.sleepLabel()}`)
                .fontSize(10)
                .fontColor('#FFFFFF')
            }
          }
          .width('100%')
          Row({ space: 8 }) {
            ForEach(SLEEP_LABELS, (lb: string, i: number) => {
              Text(lb)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor(this.sleepPresetIdx === i ? $r('app.color.tv_primary') : '#1FFFFFFF')
                .borderRadius(14)
                .accessibilityText('睡眠定时')
                .onClick(() => {
                  if (!this.setPanelTappable()) {
                    return;
                  }
                  this.applySleep(i);
                })
            }, (lb: string) => lb)
          }

          // 停止后自动锁屏（应用内锁屏浮层；平台无三方锁屏 API，详见 SleepLockOverlay 注释）
          Row() {
            Text('停止后自动锁屏')
              .fontSize(12)
              .fontColor('#FFFFFF')
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.sleepLock })
              .selectedColor($r('app.color.tv_primary'))
              .onChange((on: boolean) => {
                if (!this.setPanelTappable()) {
                  return; // 刚打开面板的抬指不算操作
                }
                this.sleepLock = on;
                AppState.putString('sleep_lock_v1', on ? '1' : '0');
              })
              .accessibilityText('停止后自动锁屏')
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      // ★内容不足一屏时 Scroll 会**垂直居中** → 展开选集会"上下两边一起撑"（用户 2026-10-16 报障：
      //   "应该是所有东西往下挤"）。按 §5.1#9 的既有修法：撑满视口 → 顶部对齐，展开只向下推。
      .constraintSize({ minHeight: '100%' })
    }
    .width('42%')
    .height('100%')
    // ★顶部避让系统状态栏（用户：面板被状态栏压住了）；面板只在横屏全屏出现
    .padding({ left: 14, right: 14, top: this.statusBarH + 12, bottom: 14 })
    // ★面板整块**毛玻璃**（与 App 顶部悬浮按钮同一套材质）：中性黑灰半透明底 + COMPONENT_THICK，
    //   不用带色偏的 #F21A1A22，也不要左侧那条竖轮廓线（用户 2026-10-16）
    .backgroundColor('#66000000')
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  @Builder
  TopBar() {
    Row({ space: 8 }) {
      Button() {
        Image($r('app.media.ic_back'))
          .width(24)
          .height(24)
          .fillColor('#FFFFFF')
      }
      .type(ButtonType.Circle)
      .backgroundColor(Color.Transparent) // 顶栏条已有一层底色，按钮不再叠一层
      // ★框架统一 44×44（与中部三键同尺寸：每个图标占用区域一致）
      .width(44)
      .height(44)
      .accessibilityText('返回')
      .onClick(() => {
        // 与系统返回键同一套"逐层退出"逻辑：面板 → 全屏 → 退出播放页
        this.handleBack();
      })

      Text(this.title)
        // ★字号统一 13.5（原标题 15 与按钮文字 11/12 的中间值，用户要求所有文字大小对齐）
        .fontSize(13.5)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      // 悬浮播放：缩小到底部继续播放（无二次确认，一点即走）。
      // 投屏中不显示：此时进度由电视驱动，遥控条已有"退出投屏"，再放悬浮语义会打架。
      // ★位置在投屏按钮左侧（用户 2026-10-16 要求两者对调）。
      if (!this.casting) {
        Button() {
          Image($r('app.media.ic_pip'))
            .width(24)
            .height(24)
            .fillColor('#FFFFFF')
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        // ★框架统一 44×44（与中部三键同尺寸：每个图标占用区域一致）
        .width(44)
        .height(44)
        .accessibilityText('悬浮播放')
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .onClick(() => {
          this.handoffToMini();
        })
      }

      Button() {
        Image($r('app.media.ic_cast'))
          .width(24)
          .height(24)
          .fillColor(this.casting ? '#FF8A3D' : '#FFFFFF')
      }
      .type(ButtonType.Circle)
      .backgroundColor(Color.Transparent)
      // ★框架统一 44×44（与中部三键同尺寸：每个图标占用区域一致）
      .width(44)
      .height(44)
      .accessibilityText(this.casting ? '关闭投屏' : '投屏')
      .onClick(() => {
        this.toggleCastPanel();
      })
    }
    .width('100%')
    // ★高度收紧（用户 2026-10-16：顶栏占用太高）：上下 padding 各压到 2（全屏只留状态栏 + 2）
    .padding({ left: 8, right: 14, top: this.fullScreenUi() && this.barsShown ? this.statusBarH + 2 : 2, bottom: 2 })
    // ★遮罩改**渐变**（用户 2026-10-16：不要纯色、参照 B 站）：顶部最深 → 底边完全透明，
    //   不再是一条硬边矩形（angle 180 = 自上而下，stop0 在顶部）
    .linearGradient({
      angle: 180,
      colors: [['#B3000000', 0.0], ['#66000000', 0.55], ['#00000000', 1.0]]
    })
    .onTouch((e: TouchEvent) => {
      this.onControlTouch(e);
    })
  }

  // ===== 拖动进度预览（B站式） =====

  @Builder
  SeekPreviewBubble() {
    Column({ space: 3 }) {
      // 预览帧：本机播放才做（投屏时画面在电视上，客户端出不了帧）；未出帧时 Hidden。
      // ★显隐必须用 visibility——XComponent 的 surface 层不受 opacity 控制（会穿透
      // 显示成黑块，后台切换 surface 重建后必现）
      if (!this.casting && this.playUrlResolved.length > 0) {
        Column() {
          XComponent({ id: 'seek_preview_surface', type: 'surface', controller: this.previewXcController })
            .onLoad(() => {
              this.onPreviewSurfaceLoad();
            })
            .width('100%')
            .height('100%')
            .backgroundColor(Color.Black)
        }
        .width(this.landscape ? 184 : 136)
        .height(this.landscape ? 104 : 77)
        .clip(true)
        .borderRadius(8)
        .border({ width: 1, color: '#55FFFFFF' })
        .visibility(this.previewHasFrame ? Visibility.Visible : Visibility.Hidden) // Hidden：节点/surface 保留，用 None 会反复销毁重建
      }
      Text(this.previewTimeLabel())
        .fontSize(12)
        .fontColor('#FFFFFF')
        .fontWeight(FontWeight.Medium)
        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
        .backgroundColor('#8C000000')
        .borderRadius(10)
    }
    .alignItems(HorizontalAlign.Center)
    // 进度条路径：排布基准=底边中点贴视频盒底边，offset 上浮"控制条高+8"到控制条
    // 上方、横向平移到拖动点。画面横滑路径：定位层已居中对齐，offset 归零=画面正中
    .offset(this.previewFromGesture
      ? { x: 0, y: 0 }
      : { x: this.previewX - this.videoBoxW() / 2, y: -this.previewUp })
    // 常驻挂载，拖动只切显隐。★surface 不受 opacity 控制，必须用 visibility
    .visibility(this.previewShow ? Visibility.Visible : Visibility.Hidden)
    .hitTestBehavior(HitTestMode.None) // 纯展示，不截胡滑动手势
  }

  /**
   * 面板刚打开的短时点击守卫（250ms）。
   * ★与「弹窗空白关闭区要加时间戳守卫」同一类坑（§5.1#12）：点「设置」齿轮的**抬指**
   *   会落在面板随后渲染出来的控件上（实测把「定时 60 分钟」按了下去）→ 250ms 内忽略面板内点击。
   */
  setPanelTappable(): boolean {
    return Date.now() - this.setPanelOpenAt > 250;
  }

  /**
   * 展开态网格的高度：**按内容行数自适应**（单元 34 + 行距 8），只有超出上限（190）才滚动。
   * ★用户 2026-10-16 报障："展开之后选集区域和画幅区域中间的间距又很大" —— 根因是固定 180 高，
   *   集数少时网格底部留出大片空白。改为随内容收敛后，与画幅之间只剩正常的分区间距（14vp）。
   */
  private epGridH(): number {
    const cols = 4;
    const rows = Math.max(1, Math.ceil(this.episodes.length / cols));
    const h = rows * 34 + (rows - 1) * 8;
    return Math.min(h, 190);
  }

  /**
   * 收起态要显示的"当前集所在行"（4 列一行，与展开后的网格列宽一致）。
   * 用户 2026-10-16："应该选中并显示当前集数所在的这一行，然后增加一个展开功能"。
   */
  private currentEpRow(): number[] {
    const n = this.episodes.length;
    const out: number[] = [];
    if (n === 0) {
      return out;
    }
    const cols = 4; // 与展开网格的 columnsTemplate('1fr 1fr 1fr 1fr') 保持一致
    const start = Math.floor(this.epIndex / cols) * cols;
    for (let i = start; i < n && i < start + cols; i++) {
      out.push(i);
    }
    return out;
  }

  // 选集单元格（收起行与展开网格共用）：选中=主色实底+白字；已看集右上角小点
  @Builder
  EpCell(idx: number) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Text(this.episodes.length > idx ? this.episodes[idx].name : '')
        .fontSize(11)
        .fontColor('#FFFFFF')
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .height(34)
        .backgroundColor(idx === this.epIndex ? $r('app.color.tv_primary') : '#1FFFFFFF')
        .borderRadius(6)
        .onClick(() => {
          if (!this.setPanelTappable()) {
            return; // 刚打开面板的抬指不算点击
          }
          this.scheduleHide();
          this.switchEpisode(idx);
        })
      if (this.epWatched(idx)) {
        Circle()
          .width(5)
          .height(5)
          .fill(idx === this.epIndex ? '#FFFFFF' : '#FF8A3D')
          .margin({ top: 4, right: 4 })
      }
    }
    .width('100%')
  }

  // 视频盒宽度（气泡 x 与定位层同坐标系）
  videoBoxW(): number {
    return this.landscape ? this.landW : this.portW;
  }

  previewTimeLabel(): string {
    const dur = this.casting
      ? (this.castDurMs > 0 ? this.castDurMs : -1)
      : (this.durMs > 0 ? this.durMs : -1);
    if (dur > 0) {
      return `${fmtTime(this.previewMs)} / ${fmtTime(dur)}`;
    }
    return fmtTime(this.previewMs);
  }

  previewBubbleHalfW(): number {
    return this.landscape ? 92 : 68;
  }

  /**
   * 气泡定位（★2026-10-16 改实测，勿改回估算）：
   * 旧实现按"进度条≈视频盒同宽"把 x 估成 `frac × 视频盒宽` —— 单栏控制条改版后，
   * 进度条左端要让出"播放键+当前时间"、右端要让出"总时长+倍速+设置/全屏"，
   * 估算值整体偏移（用户反馈："显示时点和滑块不对齐"）。
   * 现改为 **componentUtils 实测滑块与锚点（气泡定位层）的窗口矩形**：
   *   x  = (滑块左 − 锚点左) + 比例 × 滑块宽
   *   up = (锚点底 − 滑块顶) + 8   ← 气泡底边贴在滑块上沿上方 8vp
   * 两者都是"窗口坐标相减再转 vp"，与设备密度/横竖屏无关；实测失败退回旧算法。
   */
  private updatePreviewX(value: number): void {
    const max = this.casting
      ? (this.castDurMs > 0 ? this.castDurMs : 1)
      : (this.durMs > 0 ? this.durMs : 1);
    const frac = max > 0 ? Math.min(Math.max(value / max, 0), 1) : 0;
    const w = Math.max(this.videoBoxW(), 1);
    const half = this.previewBubbleHalfW();
    const lo = half + 4;
    const hi = Math.max(w - half - 4, lo);
    let x = frac * w;
    let up = this.controlBarH + 8;
    try {
      const sl = componentUtils.getRectangleById('player_seek_slider');
      const an = componentUtils.getRectangleById('preview_anchor');
      if (sl !== undefined && an !== undefined && sl.size.width > 0 && an.size.width > 0) {
        const sliderLeft = px2vp(sl.windowOffset.x - an.windowOffset.x);
        const sliderW = px2vp(sl.size.width);
        x = sliderLeft + frac * sliderW;
        const anchorBottom = an.windowOffset.y + an.size.height;
        up = px2vp(anchorBottom - sl.windowOffset.y) + 8;
      }
    } catch (e) {
      // 取不到实测（未挂载等）：保持旧估算
    }
    this.previewX = Math.min(Math.max(x, lo), hi);
    this.previewUp = Math.max(up, 8);
  }

  onSeekDragStart(value: number): void {
    // 注意：这里只管气泡与预览会话（进度条/画面横滑两条路径共用）；
    // Slider 的 value 冻结（seekDragging/dragMs）是进度条路径专属，留在 onChange 里
    this.previewMs = value;
    this.updatePreviewX(value);
    Logger.info(TAG, `preview probe: x=${this.previewX.toFixed(1)} up=${this.previewUp.toFixed(1)} frac-of-${this.videoBoxW().toFixed(0)}`);
    this.previewShow = true;
    // 复用未过期的解码器（8s 内的上一拖）——HLS prepare 要 1~3s，每次重建来不及出帧
    if (this.previewReleaseTimer >= 0) {
      clearTimeout(this.previewReleaseTimer);
      this.previewReleaseTimer = -1;
    }
    if (!this.casting && this.previewSurfaceId.length > 0 && this.previewPlayer === null) {
      this.startPreviewSession();
    }
  }

  onSeekDragMove(value: number): void {
    this.dragMs = value;
    this.previewMs = value;
    this.updatePreviewX(value);
    if (!this.casting && this.previewPlayer !== null) {
      this.seekPreviewDebounced(value);
    }
  }

  onSeekDragEnd(): void {
    this.previewShow = false;
    // 解码器保留 8s 供连续拖动复用，过期再释放
    if (this.previewReleaseTimer >= 0) {
      clearTimeout(this.previewReleaseTimer);
    }
    this.previewReleaseTimer = setTimeout(() => {
      this.previewReleaseTimer = -1;
      this.releasePreviewPlayer();
    }, 8000);
  }

  onPreviewSurfaceLoad(): void {
    const id = this.previewXcController.getXComponentSurfaceId();
    if (id !== this.previewSurfaceId && this.previewPlayer !== null) {
      // surface 已重建（后台切换等）：旧解码器渲染目标失效，丢弃待下次拖动重建
      this.releasePreviewPlayer();
    }
    this.previewSurfaceId = id;
    if (this.previewShow && this.previewPlayer === null) {
      this.startPreviewSession();
    }
  }

  // 预览会话：第二个 AVPlayer 挂气泡 surface。★prepared 状态下 seek 不渲染画面，
  // 必须"静音微播放"（volume 0 → play → playing 即 pause）才推得出目标帧。
  // 序号防竞态：会话被作废（拖完/换源）后在途回调全部丢弃
  private async startPreviewSession(): Promise<void> {
    const url = this.playUrlResolved;
    if (url.length === 0 || this.previewSurfaceId.length === 0) {
      return; // 降级：只显示时间
    }
    const seq = ++this.previewSeq;
    this.previewHasFrame = false;
    Logger.info(TAG, `preview session start seq=${seq}`);
    try {
      const p = await media.createAVPlayer();
      if (seq !== this.previewSeq) {
        p.release().catch(() => {});
        return;
      }
      this.previewPlayer = p;
      p.on('stateChange', (state: string) => {
        if (seq !== this.previewSeq) {
          return;
        }
        if (state === 'initialized') {
          p.surfaceId = this.previewSurfaceId;
        } else if (state === 'prepared') {
          // 用此刻最新的拖动位置出帧
          p.seek(Math.max(this.previewMs, 0), media.SeekMode.SEEK_PREV_SYNC);
        } else if (state === 'playing') {
          // 首帧已上 surface：定格显示并立刻暂停（音量已是 0，无声）
          this.previewHasFrame = true;
          p.pause().catch(() => {});
        }
      });
      p.on('seekDone', () => {
        if (seq !== this.previewSeq) {
          return;
        }
        // 静音微播放：逼出渲染（volume 0 全程静音）
        try {
          p.setVolume(0);
          p.play();
        } catch (e) {
        }
      });
      p.on('error', (err: BusinessError) => {
        if (seq === this.previewSeq) {
          this.previewHasFrame = false; // 出不了帧：纯时间
          Logger.error(TAG, `preview error ${err?.code ?? ''}: ${err?.message ?? ''}`);
        }
      });
      const headers = this.playHeadersResolved;
      const emptyHeaders: Record<string, string> = {};
      const src = media.createMediaSourceWithUrl(url, headers === null ? emptyHeaders : headers);
      await p.setMediaSource(src);
    } catch (e) {
      Logger.error(TAG, `preview session: ${(e as Error).message}`);
    }
  }

  // 拖动中的预览 seek：250ms 防抖（HLS 拉分片慢，跟随太勤会一直转圈）
  private seekPreviewDebounced(ms: number): void {
    if (this.previewDebounce >= 0) {
      clearTimeout(this.previewDebounce);
    }
    this.previewDebounce = setTimeout(() => {
      this.previewDebounce = -1;
      const pp = this.previewPlayer;
      if (pp === null) {
        return;
      }
      const st = pp.state;
      if (st === 'prepared' || st === 'playing' || st === 'paused' || st === 'completed') {
        try {
          pp.seek(Math.max(ms, 0), media.SeekMode.SEEK_PREV_SYNC);
        } catch (e) {
        }
      }
    }, 250);
  }

  // ★单行控制条（用户 2026-10-16：下方组件合并到一栏；音量数值已收进横屏「设置」侧栏）：
  //   [当前时间] [进度条·弹性占宽] [总时长] [音轨/字幕] [上一集/播放/下一集] [倍速] [设置|全屏]
  //   ★全部文字统一 13.5 = 原标题 15 与原按钮文字 11/12 的中间值（用户要求文字大小对齐）
  // ★单行控制条（用户 2026-10-16 定稿）：
  //   [播放/暂停·最左] [当前时间] [进度条·弹性占满中段] [总时长] [音轨/字幕] [倍速] [全屏|设置·最右]
  //   · 进度条取"两端之外的全部宽度"，夹在时间之间=视觉居中（用户：要尽量长、居中）
  //   · 上一集/下一集已移除（选集走「设置 → 选集」/竖屏剧集列表）
  //   · 全屏 = B 站式四角图标钮，框架 44×44、字形 24×24，与其它图标按钮完全对齐
  //   · 遮罩为**渐变**；全部文字统一 13.5（原标题 15 与原按钮文字 11/12 的中间值）
  @Builder
  ControlBar() {
    // ★可视间距统一：图标按钮改为 **24 可视盒 + responseRegion 触摸热区(44×36)**，
    //   不再用 44 的盒子撑出"看不见的 20vp 空隙"（用户 2026-10-16："控件之间间距应该平均一下"）；
    //   文字项也去掉左右内边距 → 所有可视间距都等于这里的 space
    Row({ space: 10 }) {
      if (this.casting) {
        // ★★投屏遥控（2026-10-17 重构，用户定稿："投屏与非投屏大体一致，仅个别区别"）：
        //   控件与顺序按**非投屏那套**原样铺开，差异只用"能不能用"表达 ——
        //     · 可用（动作路由到电视）：播放/暂停、进度条拖动；
        //     · 置灰（只影响本机、对电视无效）：倍速、音轨、字幕、全屏；
        //     · ★投屏专属按钮全部撤出控制条：±10 秒已按用户要求删除，「退出投屏」移到**遮罩**上。
        //   ★旧版这个分支里**没有进度条也没有播放键**（只有时间文本 + ±10s + 退出投屏），
        //     用户想拖进度时手指落在空白区 → 被 Blank 的 TapGesture 捕获 → 整层收起
        //     —— 这就是「投屏下一拖进度条就消失」的根因。
        //   时间/进度取 castPosMs/castDurMs（电视侧进度，由 CastSession 1s 轮询同步）。

        // 播放/暂停（togglePlay 内部已按 casting 路由到电视）
        Stack() {
          Image($r('app.media.ic_play'))
            .width(24)
            .height(24)
            .fillColor('#FFFFFF')
            .opacity(this.playing ? 0 : 1)
            .rotate({ angle: this.playing ? 90 : 0 })
            .scale({ x: this.playing ? 0.5 : 1, y: this.playing ? 0.5 : 1 })
            .animation({ duration: 200, curve: Curve.Friction })
          Image($r('app.media.ic_pause'))
            .width(24)
            .height(24)
            .fillColor('#FFFFFF')
            .opacity(this.playing ? 1 : 0)
            .rotate({ angle: this.playing ? 0 : -90 })
            .scale({ x: this.playing ? 1 : 0.5, y: this.playing ? 1 : 0.5 })
            .animation({ duration: 200, curve: Curve.Friction })
        }
        .width(24)
        .height(24)
        .responseRegion({ x: -10, y: -6, width: 44, height: 36 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText(this.playing ? '暂停' : '播放')
        .onClick(() => {
          this.togglePlay();
        })

        // 当前时间（拖动时显示拖动值；seek 校验中显示"跳转中…"）
        Text(this.castSeekPending ? '跳转中…' : fmtTime(this.seekDragging ? this.dragMs : this.castPosMs))
          .fontSize(13.5)
          .fontColor(this.castSeekPending ? '#FF8A3D' : '#FFFFFF')

        // 进度条：拖动即 seek 电视（seekTo 内部路由；castDragging 冻结 1s 轮询回写，避免滑块被拉回）
        Slider({
          value: this.seekDragging ? this.dragMs : this.castPosMs,
          min: 0,
          max: this.castDurMs > 0 ? this.castDurMs : 1,
          step: 1000
        })
          .layoutWeight(1)
          .height(28)
          .selectedColor($r('app.color.tv_primary'))
          .trackColor('#55FFFFFF')
          .blockColor('#FFFFFF')
          .trackThickness(this.landscape ? 3 : 2.5)
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin) {
              this.seekDragging = true;
              this.dragMs = value;
              this.castDragging = true;
              this.previewFromGesture = false;
              this.onSeekDragStart(value);
            }
            if (mode === SliderChangeMode.Moving) {
              this.dragMs = value;
              if (!this.previewShow) {
                this.seekDragging = true;
                this.castDragging = true;
                this.previewFromGesture = false;
                this.onSeekDragStart(value);
              } else {
                this.onSeekDragMove(value);
              }
            }
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              this.seekDragging = false;
              this.castDragging = false;
              this.onSeekDragEnd();
              this.seekTo(value);
            }
          })

        // 总时长（电视侧）
        Text(fmtTime(this.castDurMs > 0 ? this.castDurMs : 0))
          .fontSize(13.5)
          .fontColor('#FFFFFF')

        // ★±10 秒快进/快退已**按用户要求移除**（2026-10-17）：投屏端只用进度条定位即可，
        //   少两个按钮后与非投屏的间距节奏也更一致。`seekCastBy()` 方法保留备用（当前无入口）。

        // ↓↓↓ 以下为**置灰项**：只影响本机、无法作用于电视（用户要求"置灰告知不可用"）↓↓↓
        Text(Player.SPEED_LABELS[this.speedIdx])
          .fontSize(13.5)
          .fontColor('#FFFFFF')
          .opacity(0.35)
          .padding({ top: 6, bottom: 6 })
          .accessibilityText('倍速（投屏中不可用）')

        if (this.audioTracks.length > 1) {
          Text(`音轨${this.audioSel + 1}`)
            .fontSize(13.5)
            .fontColor('#FFFFFF')
            .opacity(0.35)
            .padding({ top: 6, bottom: 6 })
            .accessibilityText('音轨（投屏中不可用）')
        }
        if (this.subTracks.length > 0) {
          Text(this.subSel < 0 ? '字幕关' : `字幕${this.subSel + 1}`)
            .fontSize(13.5)
            .fontColor('#FFFFFF')
            .opacity(0.35)
            .padding({ top: 6, bottom: 6 })
            .accessibilityText('字幕（投屏中不可用）')
        }
        // 设置/全屏：与非投屏同位置 ——
        //   ★投屏中「设置」仍**可用**（面板里的选集/定时对投屏有效；画幅等已在面板内置灰）；
        //   ★投屏中「全屏」**置灰**（本机画面已被遮罩覆盖，全屏无意义）。
        if (this.landscape) {
          Stack() {
            Image($r('app.media.ic_settings'))
              .width(24)
              .height(24)
              .fillColor(this.showSetPanel ? $r('app.color.tv_primary') : '#FFFFFF')
          }
          .width(24)
          .height(24)
          .responseRegion({ x: -10, y: -6, width: 44, height: 36 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
          .accessibilityText('设置')
          .onClick(() => {
            this.showSetPanel = !this.showSetPanel;
            this.setPanelOpenAt = Date.now();
          })
        } else if (!this.portraitFull) {
          Stack() {
            Image($r('app.media.ic_fullscreen'))
              .width(24)
              .height(24)
              .fillColor('#FFFFFF')
              .opacity(0.35)
          }
          .width(24)
          .height(24)
          .responseRegion({ x: -10, y: -6, width: 44, height: 36 })
          .accessibilityText('全屏（投屏中不可用）')
        }

        // ★「退出投屏」已**移到投屏遮罩上**（用户 2026-10-17 要求）：
        //   不必先唤出控制条就能退出，控制条本身与非投屏保持同序、不再有投屏专属按钮。
      } else {
        // 播放/暂停：**最左**（用户定稿）
        Stack() {
          Image($r('app.media.ic_play'))
            .width(24)
            .height(24)
            .fillColor('#FFFFFF')
            .opacity(this.playing ? 0 : 1)
            .rotate({ angle: this.playing ? 90 : 0 })
            .scale({ x: this.playing ? 0.5 : 1, y: this.playing ? 0.5 : 1 })
            .animation({ duration: 200, curve: Curve.Friction })
          Image($r('app.media.ic_pause'))
            .width(24)
            .height(24)
            .fillColor('#FFFFFF')
            .opacity(this.playing ? 1 : 0)
            .rotate({ angle: this.playing ? 0 : -90 })
            .scale({ x: this.playing ? 1 : 0.5, y: this.playing ? 1 : 0.5 })
            .animation({ duration: 200, curve: Curve.Friction })
        }
        .width(24)
        .height(24)
        .responseRegion({ x: -10, y: -6, width: 44, height: 36 }) // 触摸热区（可视只有 24）
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText(this.playing ? '暂停' : '播放')
        .onClick(() => {
          this.togglePlay();
        })

        Text(fmtTime(this.seekDragging ? this.dragMs : (this.pendingSeekMs >= 0 ? this.pendingSeekMs : this.curMs)))
          .fontSize(13.5)
          .fontColor('#FFFFFF')

        Slider({
          // ★拖动期间必须冻结 value 绑定（用 dragMs）：视频在播，timeUpdate 每秒推
          // 新 value 会和手势打架——实测会卡断 onChange 事件流（胶囊滞后滑块、松手 seek 丢失）
          // ★pendingSeekMs：已发起未确认的 seek 目标。放手后滑块立即停在此处+进入加载，
          // 播放器恢复推帧后清除；seek 失败则清除回弹到真实进度。
          value: this.seekDragging ? this.dragMs
            : (this.pendingSeekMs >= 0
              ? this.pendingSeekMs
              : Math.min(this.curMs, this.durMs > 0 ? this.durMs : this.curMs)),
          min: 0,
          max: this.durMs > 0 ? this.durMs : 1,
          step: 1000
        })
          .layoutWeight(1) // ★取走两端之外的全部宽度 = 尽量长
          .id('player_seek_slider') // ★气泡按此组件的**实测矩形**对齐（见 updatePreviewX）
          .height(28)
          .selectedColor($r('app.color.tv_primary'))
          .trackColor('#55FFFFFF')
          .blockColor('#FFFFFF')
          .trackThickness(this.landscape ? 3 : 2.5)
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin) {
              this.seekDragging = true;
              this.dragMs = value;
              this.previewFromGesture = false; // 进度条路径：气泡贴条展示
              this.onSeekDragStart(value);
            }
            if (mode === SliderChangeMode.Moving) {
              this.dragMs = value;
              // Begin 并非必然触发（从轨道直接按住拖时真机常不发）——首个 Moving 兜底起泡
              if (!this.previewShow) {
                this.seekDragging = true;
                this.previewFromGesture = false;
                this.onSeekDragStart(value);
              } else {
                this.onSeekDragMove(value);
              }
            }
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              this.seekDragging = false;
              this.onSeekDragEnd();
              this.seekTo(value);
            }
          })

        Text(fmtTime(this.durMs))
          .fontSize(13.5)
          .fontColor('#FFFFFF')

        // 音轨/字幕：有才显示
        if (this.audioTracks.length > 1) {
          Text(`音轨${this.audioSel + 1}`)
            .fontSize(13.5)
            .fontColor('#FFFFFF')
            .padding({ top: 6, bottom: 6 })
            .accessibilityText('音轨')
            .onClick(() => {
              this.cycleAudio();
            })
        }
        if (this.subTracks.length > 0) {
          Text(this.subSel < 0 ? '字幕关' : `字幕${this.subSel + 1}`)
            .fontSize(13.5)
            .fontColor('#FFFFFF')
            .padding({ top: 6, bottom: 6 })
            .accessibilityText('字幕')
            .onClick(() => {
              this.cycleSubtitle();
            })
        }

        // 睡眠定时倒计时（用户："要有地方时刻提示还剩多少时间"）：只在定时生效时出现，
        // 点一下即取消（与设置面板里的档位同步）
        if (this.sleepLeftMs > 0) {
          Text(`定时 ${this.sleepLabel()}`)
            .fontSize(13.5)
            .fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .backgroundColor('#1FFFFFFF')
            .borderRadius(12)
            .accessibilityText(`睡眠定时还剩 ${this.sleepLabel()}，点击取消`)
            .onClick(() => {
              this.applySleep(0);
            })
        }

        // 倍速：唯一保留在控制条上的常用项
        // ★全屏下只显示数值（用户 2026-10-16："倍速"两个字不要了）；
        //   只加上下内边距（左右会破坏控件间距均分），宽度方向用热区补触摸面积
        Text(Player.SPEED_LABELS[this.speedIdx])
          .fontSize(13.5)
          .fontColor('#FFFFFF')
          .padding({ top: 6, bottom: 6 })
          .accessibilityText('倍速')
          .onClick(() => {
            this.cycleSpeed();
          })

        if (this.landscape) {
          // 全屏态：其余项（画幅/定时/音量/选集）统一收进「设置」侧边栏。
          // ★"设置"改**图标钮**（用户 2026-10-16）：齿轮 ic_settings，框架/字形与其它图标完全对齐
          Stack() {
            Image($r('app.media.ic_settings'))
              .width(24)
              .height(24)
              .fillColor(this.showSetPanel ? $r('app.color.tv_primary') : '#FFFFFF')
          }
          .width(24)
          .height(24)
          .responseRegion({ x: -10, y: -6, width: 44, height: 36 }) // 触摸热区（可视只有 24）
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
          .accessibilityText('设置')
          .onClick(() => {
            this.showSetPanel = !this.showSetPanel;
            this.setPanelOpenAt = Date.now();
          })
        } else if (!this.portraitFull) {
          // 全屏：最右、B 站式四角图标钮（框架 44×44 与其它图标钮对齐）
          Stack() {
            Image($r('app.media.ic_fullscreen'))
              .width(24)
              .height(24)
              .fillColor('#FFFFFF')
          }
          .width(24)
          .height(24)
          .responseRegion({ x: -10, y: -6, width: 44, height: 36 }) // 触摸热区（可视只有 24）
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
          .accessibilityText('全屏')
          .onClick(() => {
            this.setLandscape(true);
          })
        }
      }
    }
    .width('100%')
    .padding({
      left: 8,
      right: 10,
      bottom: this.fullScreenUi() && this.barsShown ? this.navH + 6 : 6,
      top: 2
    })
    .onAreaChange((o: Area, n: Area) => {
      this.controlBarH = Number(n.height); // 气泡上浮量用（实测控制条总高）
    })
    // ★遮罩为**渐变**：顶边透明 → 底部最深（angle 0 = 自下而上）
    .linearGradient({
      angle: 0,
      colors: [['#B3000000', 0.0], ['#66000000', 0.55], ['#00000000', 1.0]]
    })
    .onTouch((e: TouchEvent) => {
      this.onControlTouch(e);
    })
  }

  // 控制层交互：按下冻结自动隐藏（拖进度条不再中途隐藏），松手重新计时
  onControlTouch(e: TouchEvent): void {
    if (e.type === TouchType.Down) {
      this.clearHideTimer();
    } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
      this.scheduleHide();
    }
  }

  build() {
    NavDestination() {
    Stack() {
      Column() {
        // 视频区（内层包裹负责横屏比例黑边 / 竖屏比例高度）
        Stack() {
          Stack() {
            XComponent({ id: 'video_surface', type: 'surface', controller: this.xcController })
              .onLoad(() => {
                this.surfaceId = this.xcController.getXComponentSurfaceId();
                const p = this.player;
                // ★必须对"任意已就绪状态"重绑 surface，不能只在 initialized 时绑：
                //   从迷你条恢复时播放器已处于 playing/paused，若此处不重绑，
                //   surface 仍指向迷你条小窗（已随迷你条卸载销毁）→ 页面黑屏却有声音。
                //   移交（页面→迷你条）同理：旧 surface 随页面销毁，必须换绑小窗 surface。
                if (p !== null && this.surfaceId.length > 0 && p.state !== 'idle' && p.state !== 'released') {
                  p.surfaceId = this.surfaceId;
                  Logger.info(TAG, `bind surface to player (state=${p.state})`);
                }
                Logger.info(TAG, `xcomponent loaded, surfaceId=${this.surfaceId}`);
              })
              .width('100%')
              .height('100%')
              .backgroundColor(Color.Black)
              // surface 层的合成顺序高于普通 UI，投屏遮罩压不住它——投屏时干脆隐藏
              // （真机 2026-10-04 首验发现：遮罩声明在 surface 之上仍被画面穿透）
              .visibility(this.casting ? Visibility.Hidden : Visibility.Visible)
          }
          .width(this.surfaceW() > 0 ? this.surfaceW() : '100%')
          .height(this.surfaceH() > 0 ? this.surfaceH() : '100%')
          // 画面手势：双击暂停 / 横滑快进退 / 长按3x；单击显隐控制层。
          // ★Pan 必须 Horizontal + distance:12（详见 onGestureMove 注释），否则会吞单击
          .gesture(
            GestureGroup(GestureMode.Exclusive,
              TapGesture({ count: 2 })
                .onAction(() => {
                  this.togglePlay();
                }),
              LongPressGesture({ repeat: false, duration: 500 })
                .onAction(() => {
                  this.boostStart();
                }),
              PanGesture({ direction: PanDirection.Horizontal, fingers: 1, distance: 12 })
                .onActionStart((e: GestureEvent) => this.onGestureStart())
                .onActionUpdate((e: GestureEvent) => this.onGestureMove(e))
                .onActionEnd(() => this.onGestureEnd()),
              TapGesture()
                .onAction(() => {
                  this.toggleControls();
                })
            )
          )
          .onTouch((e: TouchEvent) => {
            if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
              this.boostEnd(); // 长按倍速松手恢复
            }
          })

          // 投屏中：整个播放画面被遮罩覆盖（视频在电视上播，本地不显示内容）
          if (this.casting) {
            Stack() {
              // ① 空白点击层：点画面唤出/收起控制层。
              //    ★必须与下面的内容**分层**：ArkUI 的 ClickEvent 没有 stopPropagation，
              //    若把 onClick 挂在同一个容器上、内容里又有按钮，会父子双触发（文档 §5.1 已记录该坑）。
              Column()
                .width('100%')
                .height('100%')
                .onClick(() => {
                  this.toggleControls();
                })

              // ② 居中内容：图标 + 状态 + 设备名 + 退出投屏。
              //    ★「退出投屏」直接放在遮罩上（用户 2026-10-17 要求）：不必先唤出控制条就能退出；
              //    ★"轻触屏幕显示遥控器"提示已按用户要求删除（控制条依然可点画面唤出）。
              Column({ space: 10 }) {
                Image($r('app.media.ic_cast'))
                  .width(44)
                  .height(44)
                  .fillColor('#B3FFFFFF')
                Text('正在投屏中')
                  .fontSize(15)
                  .fontColor('#FFFFFF')
                if (this.castDeviceName.length > 0) {
                  Text(this.castDeviceName)
                    .fontSize(12)
                    .fontColor('#B3FFFFFF')
                }
                Text('退出投屏')
                  .fontSize(13.5)
                  .fontColor('#FF8A3D')
                  .padding({ left: 18, right: 18, top: 7, bottom: 7 })
                  .backgroundColor('#1FFFFFFF')
                  .borderRadius(16)
                  .margin({ top: 10 })
                  // ★按下即缩放（用户报障"点了没有任何状态变化，以为没点上"）：
                  //   配合 stopCast 的"立即 cleanup"，点击到遮罩消失之间也有明确反馈
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
                  .accessibilityText('退出投屏')
                  .onClick(() => {
                    this.stopCast();
                  })
              }
              .alignItems(HorizontalAlign.Center)
            }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.Center)
            .backgroundColor('#000000')
          }

          if (this.hasError.length > 0) {
            Column({ space: 8 }) {
              Image($r('app.media.ic_warning'))
              .width(40)
              .height(40)
              .fillColor('#B3FFFFFF')
              Text(this.hasError)
                .fontSize(13)
                .fontColor('#FFFFFF')
                .textAlign(TextAlign.Center)
                .padding({ left: 24, right: 24 })
              Button('重试')
                .fontColor('#FFFFFF')
                .backgroundColor($r('app.color.tv_primary'))
                .onClick(() => {
                  this.startSource(this.url);
                })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .backgroundColor('#E6000000')
          } else if (this.buffering || this.statusText.length > 0) {
            Column({ space: 8 }) {
              LoadingProgress().width(36).height(36).color($r('app.color.tv_primary'))
              Text(this.statusText)
                .fontSize(12)
                .fontColor('#B3FFFFFF')
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            // ★纯展示层：必须穿透触摸。默认 hitTest 会吞掉全屏点击——
            // 拖动进度条后进入加载期（控制层已自动隐藏）时，点击画面将无法再次唤出控件。
            .hitTestBehavior(HitTestMode.None)
          }

          // 视频区内的控制层：顶栏+空白区+控制条（方向化转场 + 整层压暗）
          if (this.controlsVisible && this.hasError.length === 0) {
            Column() {
              Column() {
                this.TopBar()
              }
              .width('100%')
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -36 }))
                .animation({ duration: 230, curve: Curve.Friction }))

              Blank()
                // 空白中间区与画面层同一组手势：控制层可见时双击/横滑/长按不失效
                // （单击仍是开关控制层）
                .gesture(
                  GestureGroup(GestureMode.Exclusive,
                    TapGesture({ count: 2 })
                      .onAction(() => {
                        this.togglePlay();
                      }),
                    LongPressGesture({ repeat: false, duration: 500 })
                      .onAction(() => {
                        this.boostStart();
                      }),
                    PanGesture({ direction: PanDirection.Horizontal, fingers: 1, distance: 12 })
                      .onActionStart((e: GestureEvent) => this.onGestureStart())
                      .onActionUpdate((e: GestureEvent) => this.onGestureMove(e))
                      .onActionEnd(() => this.onGestureEnd()),
                    TapGesture()
                      .onAction(() => {
                        this.toggleControls();
                      })
                  )
                )
                .onTouch((e: TouchEvent) => {
                  if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
                    this.boostEnd(); // 长按倍速松手恢复
                  }
                })
              Column() {
                this.ControlBar()
              }
              .width('100%')
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 44 }))
                .animation({ duration: 230, curve: Curve.Friction }))
            }
            .width('100%')
            .height('100%')
            .backgroundColor('#33000000')
            .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))
          }

          // 睡眠定时常驻角标（用户 2026-10-16：定时状态应"淡淡地"显示在画面上，不能只在控制条里出现）：
          //   · 位置：视频区左上、**顶栏之下**（避开返回/标题/投屏等按键；字幕在底部、气泡在中央，均不相撞）
          //   · 底色极淡（20% 黑）只为压住画面保证可读，不做成按钮样式；hitTestBehavior(None) 不吃手势
          if (this.sleepLeftMs > 0) {
            Row({ space: 4 }) {
              Text('定时')
                .fontSize(11)
                .fontColor('#B3FFFFFF')
              Text(this.sleepLabel())
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor('#E6FFFFFF')
            }
            .padding({ left: 8, right: 9, top: 3, bottom: 3 })
            .backgroundColor('#33000000')
            .borderRadius(9)
            .position({
              x: 14,
              y: (this.landscape || this.portraitFull ? this.statusBarH : 0) + 42
            })
            .hitTestBehavior(HitTestMode.None)
            .accessibilityText(`睡眠定时还剩 ${this.sleepLabel()}`)
          }

          // 广告跳过胶囊：取代原来的 Toast（只弹 1.8s、不可撤销、连跳两段会互相覆盖）
          if (this.adTipVisible && !this.casting) {
            this.AdSkipTip()
          }

          // 拖动预览气泡定位层：★必须挂在常驻的视频区——放控制条里的话，控制条隐藏
          // 时整体卸载，而画面横滑恰发生在隐藏时（气泡不显示），卸载还会遗弃预览
          // surface 形成黑带残留。对齐随路径切换：画面横滑=居中，进度条=贴条上方
          Stack({ alignContent: this.previewFromGesture ? Alignment.Center : Alignment.Bottom }) {
            this.SeekPreviewBubble()
          }
          .width('100%')
          .height('100%')
          .id('preview_anchor') // ★气泡坐标系（宽度=视频盒宽，底边=盒底边）：实测用
          .hitTestBehavior(HitTestMode.None)

          // 横屏选集/换线路面板：右侧半屏，点空白区收起
          if (this.landscape && this.showEpPanel) {
            Row() {
              Column()
                .layoutWeight(1)
                .height('100%')
                .onClick(() => {
                  this.toggleEpPanel();
                })
                .gesture(PanGesture({ direction: PanDirection.Horizontal, fingers: 1 })
                  .onActionEnd((e: GestureEvent) => {
                    if (e.offsetX > 60) {
                      this.toggleEpPanel(); // 右滑收起面板
                    }
                  }))
              Column({ space: 10 }) {
                Text(this.doubanTotal > this.episodes.length
                  ? `选集 (${this.epIndex + 1}/${this.episodes.length} · 全${this.doubanTotal}集)`
                  : `选集 (${this.epIndex + 1}/${this.episodes.length})`)
                  .fontSize(13)
                  .fontColor('#FFFFFF')
                  .width('100%')
                if (this.allGroups.length > 1) {
                  Scroll() {
                    Row({ space: 8 }) {
                      ForEach(this.allGroups, (g: PlayGroup, gi: number) => {
                        Column({ space: 2 }) {
                          Text(g.from.length > 0 ? g.from : `线路${gi + 1}`)
                            .fontSize(11)
                            .fontColor(this.groupIdx === gi ? '#FF8A3D' : '#B3FFFFFF')
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                          Text(this.lineStatText(gi))
                            .fontSize(9)
                            .fontColor(this.groupIdx === gi ? '#FFFF8A3D' : '#66FFFFFF')
                        }
                        .alignItems(HorizontalAlign.Center)
                        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                        .backgroundColor(this.groupIdx === gi ? '#33FFFFFF' : '#1AFFFFFF')
                        .borderRadius(11)
                        .onClick(() => {
                          if (gi !== this.groupIdx) {
                            this.switchLine(gi);
                          }
                        })
                      }, (g: PlayGroup, gi: number) =>
                        `${gi}_${g.from}_${this.groupIdx === gi ? 1 : 0}_${this.statMsOf(gi)}_${this.statResOf(gi)}`)
                    }
                  }
                  .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .width('100%')
                }
                Grid() {
                  LazyForEach(this.epDs, (ep: Episode, idx: number) => {
                    GridItem() {
                      Stack({ alignContent: Alignment.TopEnd }) {
                        Text(ep.name)
                          .fontSize(11)
                          .fontColor('#FFFFFF')
                          .textAlign(TextAlign.Center)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width('100%')
                          .height(34)
                          .backgroundColor(idx === this.epIndex ? $r('app.color.tv_primary') : '#1FFFFFFF')
                          .borderRadius(6)
                          .onClick(() => {
                            this.showEpPanel = false;
                            this.scheduleHide();
                            this.switchEpisode(idx);
                          })
                        if (this.epWatched(idx)) {
                          Circle()
                            .width(5)
                            .height(5)
                            .fill(idx === this.epIndex ? '#FFFFFF' : '#FF8A3D')
                            .margin({ top: 4, right: 4 })
                        }
                      }
                    }
                  }, (ep: Episode, idx: number) => `${idx}_${ep.url}_${idx === this.epIndex ? 1 : 0}_${this.epWatched(idx) ? 1 : 0}`)
                }
                .columnsTemplate(this.episodes.length === 1 ? '1fr' : '1fr 1fr 1fr 1fr') // 单集 → 拉满
                .columnsGap(8)
                .rowsGap(8)
                .layoutWeight(1)
                .scrollBar(BarState.Off)
              }
              .width('42%')
              .height('100%')
              .padding({ left: 12, right: 12, top: 12, bottom: 12 })
              .backgroundColor('#E6000000')
              .alignItems(HorizontalAlign.Start)
              .transition(TransitionEffect.translate({ x: 320 }).combine(TransitionEffect.OPACITY)
                .animation({ duration: 260, curve: Curve.Friction }))
            }
            .width('100%')
            .height('100%')
            .zIndex(20)
          }

          // 续播提示（不拦截触摸）
          if (this.resumeHint.length > 0) {
            Column() {
              Text(this.resumeHint)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .backgroundColor('#99000000')
                .borderRadius(14)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .height(this.landscape || this.portraitFull ? '100%' : this.videoBoxH())
        .backgroundColor(Color.Black)
        .onAreaChange((o: Area, n: Area) => {
          this.landW = Number(n.width);
          this.landH = Number(n.height);
          if (!this.landscape) {
            this.portW = Number(n.width);
          }
        })

        // 竖屏下方：标题 + 选集（竖屏全屏时隐藏——视频已撑满整屏）
        if (!this.landscape && !this.portraitFull) {
          Column({ space: 8 }) {
            Text(this.title)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.tv_text'))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .padding({ left: 14, right: 14 })

            // 播放信息（标题下方）：改成「标签 + 值」的胶囊，可自动换行、对齐工整、未知项自动隐藏
            // （用户 2026-10-16 反馈原三行长文本太潦草）
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              Row({ space: 5 }) {
                Text('分辨率').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                Text(this.videoW > 0 ? `${this.videoW}×${this.videoH}` : '探测中')
                  .fontSize(11).fontColor($r('app.color.tv_text'))
              }
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .backgroundColor($r('app.color.tv_bg_card'))
              .borderRadius(Theme.RADIUS_SM)
              .margin({ right: 8, bottom: 8 })

              if (this.fps > 0) {
                Row({ space: 5 }) {
                  Text('帧率').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                  Text(`${this.fps}fps`).fontSize(11).fontColor($r('app.color.tv_text'))
                }
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .backgroundColor($r('app.color.tv_bg_card'))
                .borderRadius(Theme.RADIUS_SM)
                .margin({ right: 8, bottom: 8 })
              }

              Row({ space: 5 }) {
                Text('倍速').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                Text(Player.SPEED_LABELS[this.speedIdx]).fontSize(11).fontColor($r('app.color.tv_text'))
              }
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .backgroundColor($r('app.color.tv_bg_card'))
              .borderRadius(Theme.RADIUS_SM)
              .margin({ right: 8, bottom: 8 })

              if (this.videoCodec.length > 0) {
                Row({ space: 5 }) {
                  Text('视频').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                  Text(this.videoCodec).fontSize(11).fontColor($r('app.color.tv_text'))
                }
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .backgroundColor($r('app.color.tv_bg_card'))
                .borderRadius(Theme.RADIUS_SM)
                .margin({ right: 8, bottom: 8 })
              }

              if (this.audioCodec.length > 0) {
                Row({ space: 5 }) {
                  Text('音频').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                  Text(this.audioCodec).fontSize(11).fontColor($r('app.color.tv_text'))
                }
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .backgroundColor($r('app.color.tv_bg_card'))
                .borderRadius(Theme.RADIUS_SM)
                .margin({ right: 8, bottom: 8 })
              }

              if (this.subtitleCount > 0) {
                Row({ space: 5 }) {
                  Text('字幕').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                  Text(`${this.subtitleCount} 条`).fontSize(11).fontColor($r('app.color.tv_text'))
                }
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .backgroundColor($r('app.color.tv_bg_card'))
                .borderRadius(Theme.RADIUS_SM)
                .margin({ right: 8, bottom: 8 })
              }

              Row({ space: 5 }) {
                Text('线路').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                Text(this.groupName().length > 0 ? this.groupName() : '默认')
                  .fontSize(11).fontColor($r('app.color.tv_text'))
                  .maxLines(1).constraintSize({ maxWidth: 92 })
              }
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .backgroundColor($r('app.color.tv_bg_card'))
              .borderRadius(Theme.RADIUS_SM)
              .margin({ right: 8, bottom: 8 })

              if ((AppState.currentSite?.name ?? '').length > 0) {
                Row({ space: 5 }) {
                  Text('来源').fontSize(10).fontColor($r('app.color.tv_text_faint'))
                  Text(AppState.currentSite?.name ?? '')
                    .fontSize(11).fontColor($r('app.color.tv_text'))
                    .maxLines(1).constraintSize({ maxWidth: 100 })
                }
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .backgroundColor($r('app.color.tv_bg_card'))
                .borderRadius(Theme.RADIUS_SM)
                .margin({ right: 8, bottom: 8 })
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14 })

            if (this.episodes.length > 0) {
              Row({ space: 8 }) {
                Text(`选集 (${this.epIndex + 1}/${this.episodes.length})`)
                  .fontSize(13)
                  .fontColor($r('app.color.tv_text_sub'))
                  .layoutWeight(1)
                if (this.allGroups.length > 1) {
                  Text('换线路 ▾')
                    .fontSize(12)
                    .fontColor($r('app.color.tv_primary'))
                    .padding({ left: 10, right: 10, top: 3, bottom: 3 })
                    .backgroundColor('#26FF6A00')
                    .borderRadius(11)
                    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                    .onClick(() => {
                      this.toggleLinePanel();
                    })
                }
              }
              .width('100%')
              .padding({ left: 14, right: 14 })

              Grid() {
                LazyForEach(this.epDs, (ep: Episode, idx: number) => {
                  GridItem() {
                    Stack({ alignContent: Alignment.TopEnd }) {
                      Text(ep.name)
                        .fontSize(12)
                        .fontColor(idx === this.epIndex ? $r('app.color.tv_primary') : $r('app.color.tv_text'))
                        .textAlign(TextAlign.Center)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                        .height(36)
                        .backgroundColor(idx === this.epIndex ? $r('app.color.tv_bg_card_hover') : $r('app.color.tv_bg_card'))
                        .borderRadius(Theme.RADIUS_SM)
                        .onClick(() => {
                          this.switchEpisode(idx);
                        })
                      // 有历史进度的集：右上角小圆点
                      if (this.epWatched(idx)) {
                        Circle()
                          .width(6)
                          .height(6)
                          .fill('#FF8A3D')
                          .margin({ top: 5, right: 5 })
                      }
                    }
                  }
                }, (ep: Episode, idx: number) => `${idx}_${ep.url}_${idx === this.epIndex ? 1 : 0}_${this.epWatched(idx) ? 1 : 0}`)
              }
              .columnsTemplate(this.episodes.length === 1 ? '1fr' : '1fr 1fr 1fr 1fr') // 单集 → 拉满
              .columnsGap(8)
              .rowsGap(8)
              .layoutWeight(1)
              .padding({ left: 14, right: 14, bottom: 14 + this.safeBottom })
              .scrollBar(BarState.Off)
            } else {
              Blank()
            }
          }
          .layoutWeight(1)
          // 标题块与视频盒之间留出呼吸空间（此前只有 6px，视觉上紧贴播放器）
          .padding({ top: 14, bottom: 6 })
        }
      }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.tv_bg'))
    // 竖屏：视频避开状态栏（单倍避让）；横屏/竖屏全屏：满屏顶格（系统条已隐藏）
    .padding({ top: this.landscape || this.portraitFull ? 0 : this.safeTop })

      // 投屏面板（根层级：竖屏从页面最底部弹出，横屏为右侧面板）
      if (this.showCastPanel && !this.landscape) {
        Column() {
          Column()
            .layoutWeight(1)
            .width('100%')
            .onClick(() => {
              this.closeCastPanelByBlank();
            })
          this.CastPanelBody(true)
        }
        .width('100%')
        .height('100%')
        // 打开动画：面板自底部上滑 + 淡入（关闭反向）
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.translate({ y: 360 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 260, curve: Curve.Friction }),
          TransitionEffect.translate({ y: 360 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 200, curve: Curve.EaseIn })
        ))
      }
      if (this.showCastPanel && this.landscape) {
        Row() {
          Column()
            .layoutWeight(1)
            .height('100%')
            .onClick(() => {
              this.closeCastPanelByBlank();
            })
          this.CastPanelBody(false)
        }
        .width('100%')
        .height('100%')
        // 打开动画：面板自右侧滑入 + 淡入（关闭反向）
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.translate({ x: 360 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 260, curve: Curve.Friction }),
          TransitionEffect.translate({ x: 360 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 200, curve: Curve.EaseIn })
        ))
      }

      // 全屏「设置」侧边栏（右侧面板，点空白关闭）
      if (this.showSetPanel && this.landscape) {
        Row() {
          Column()
            .layoutWeight(1)
            .height('100%')
            .onClick(() => {
              this.showSetPanel = false;
            })
          this.SetPanelBody()
        }
        .width('100%')
        .height('100%')
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.translate({ x: 360 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 260, curve: Curve.Friction }),
          TransitionEffect.translate({ x: 360 }).combine(TransitionEffect.OPACITY)
            .animation({ duration: 200, curve: Curve.EaseIn })
        ))
      }

      // 换线路弹层（竖屏底部面板；横屏走选集面板内的线路区）
      if (this.showLinePanel && !this.landscape) {
        Column() {
          Column()
            .layoutWeight(1)
            .width('100%')
            .onClick(() => {
              this.closeLinePanel();
            })
          Column({ space: 10 }) {
            Row() {
              Row()
                .width(36)
                .height(4)
                .backgroundColor('#40FFFFFF')
                .borderRadius(2)
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .margin({ bottom: -6 })

            Column({ space: 2 }) {
              Text('切换线路')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
              Text('保持当前集与进度继续播放；延迟越低越流畅')
                .fontSize(10)
                .fontColor('#80FFFFFF')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')

            this.LineListBody()
          }
          .width('100%')
          .constraintSize({ maxHeight: '56%' })
          .padding({ left: 14, right: 14, top: 8, bottom: 14 + this.safeBottom })
          .backgroundColor('#FF121218')
          .border({ width: { top: 1 }, color: '#26FFFFFF' })
          .borderRadius({ topLeft: 16, topRight: 16 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .height('100%')
      }

      // 应用内锁屏浮层（睡眠定时到点 + 开关开启时出现）：最顶层，点任意处解锁
      if (this.lockedBySleep) {
        Column() {
          this.SleepLockOverlay()
        }
        .width('100%')
        .height('100%')
        .zIndex(60)
      }

      // §3.6 网页解析嗅探宿主：平时不渲染（sniffTarget 为空），嗅探时屏幕外 2×2 加载解析页
      SnifferView({ target: this.sniffTarget, onHit: (u: string) => {
        this.onSniffHit(u);
      } })

  }
    // 迷你条 ↔ 播放页的连续转场（配合 pageFade）：
    //   从迷你条恢复：0.94 微缩放 + 透明 → 1（像从横条"展开"成整屏）
    //   移交迷你条：反向淡出收缩，与迷你条上移动画衔接
    .scale({ x: 0.94 + 0.06 * this.pageFade, y: 0.94 + 0.06 * this.pageFade })
    .opacity(this.pageFade)
    .animation({ duration: 260, curve: Curve.EaseOut })
    }
    .hideTitleBar(true)
    .onReady((ctx: NavDestinationContext) => {
      this.navParam = ctx.pathInfo.param as PlayerParams;
    })
    .onShown(() => {
      this.onEnter();
    })
    .onHidden(() => {
      this.onLeave();
    })
    .onBackPressed(() => {
      return this.handleBack();
    })
}
}
