import { componentUtils, curves, display, window, LengthMetrics } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { Haptic } from '../common/Haptic';
import { common } from '@kit.AbilityKit';
import { AppState } from '../model/AppState';
import { Site, TypeClass, Movie, DetailParams, FilterGroup, FilterValue, VideoPage } from '../model/Models';
import { CmsApi } from '../api/CmsApi';
import { CmsJsonApi } from '../api/CmsJsonApi';
import { EmbyApi } from '../api/EmbyApi';
import { MovieCard } from '../components/MovieCard';
import { PosterImage } from '../components/PosterImage';
import { SkeletonGrid } from '../components/Skeleton';
import { StatusView } from '../components/StatusView';
import { Theme } from '../common/Theme';
import { WindowBar } from '../common/WindowBar';
import { Logger } from '../common/Logger';
import { DoubanApi, DoubanInfo } from '../api/DoubanApi';
import { BaikeApi } from '../api/BaikeApi';
import { MovieMeta } from '../common/MovieMeta';
import { ArrayDataSource } from '../common/ArrayDataSource';
import { NavStack } from '../common/NavStack';
import { ClassTree } from '../common/ClassTree';
import { TitleKey } from '../common/TitleKey';
import { Toast } from '../common/Toast';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';
import { CoverApi, CoverCandidate, CoverResult } from '../api/CoverApi';

const TAG: string = 'Index';
const PROBE_TTL_MS: number = 5 * 60 * 1000; // 片源探测结果会话缓存时长
const PROBE_CONCURRENCY: number = 12;        // 并发探测槽位数（滑动窗口：一源测完即补下一源，不等整批）
                                             // 6 → 12：JS 源看门狗 90s，槽位太少时 26 个 JS 源要跑 6 分钟以上
const PROBE_TIMEOUT_MS: number = 16000;      // HTTP 源探测看门狗（其自身 5s/8s 超时，16s 足够）
const PROBE_TIMEOUT_JS_MS: number = 90000;   // JS 源看门狗：蜘蛛多步网络请求可能跑 60s+，
                                             // 过小会误杀慢而有效的源（12s 曾误杀一批），90s 仅防死循环

// 父类「薄」的阈值：条数低于此值且存在子分类时，改用子类聚合补齐
const PARENT_THIN_MAX: number = 8;
const HERO_COUNT: number = 12; // 推荐位条数（用户 2026-10-16：至少 10 个）
// 不进推荐位的"非正片"备注（预告/花絮/片段等）
const HERO_JUNK_RE: RegExp = /预告|花絮|片花|片段|抢先|特辑|解读|剪辑|混剪/;

// 推荐位候选（打分用；ArkTS 禁止无类型对象字面量，故用类）
class HeroCand {
  movie: Movie = new Movie();
  score: number = 0;
}

/**
 * 单张首屏海报的高清补拉状态（2026-11-06）。
 * 替代原先「64 秒 8 轮后永久放弃」的定时器——那种做法遇到豆瓣限流会整段空转，
 * 之后本会话再也不补，用户看到的就是「等很久也不变高清」。
 */
class CoverJob {
  attempts: number = 0;   // 已失败次数（成功即清零）
  nextAt: number = 0;     // 退避到期时间（ms）
  dead: boolean = false;  // 全源确定性否定：本会话不再试
}

/** 每次进入首页最多解析几部（不是全部 12 张，只补当前可见的 1~3 张） */
const COVER_BUDGET_PER_ENTRY: number = 3;
/** 失败退避序列（ms）；到末尾后保持 60s */
const COVER_BACKOFF_MS: number[] = [3000, 8000, 20000, 60000];
const COVER_MAX_ATTEMPTS: number = 4;
/** 撞上豆瓣限流时整泵暂停时长 */
const COVER_RATE_PAUSE_MS: number = 30000;
/** 单张解析的总时限：超过就不再往下试，避免一条慢源拖住整泵 */
const COVER_CHAIN_DEADLINE_MS: number = 9000;
const HERO_HEADER_H: number = 94;   // 悬浮头高度 = 顶栏 46 + 分类条 40 + 间距 8（沉浸式面纱高度 / 信息层起始位置）

// 会话级缓存：哪些"源:分类"的父类无内容（ffzy 电影片等父类为空，需走子类聚合）
const parentEmptyCache: Map<string, boolean> = new Map<string, boolean>();

@Component
export struct HomeView {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;
  @StorageProp('winWidth') winWidth: number = 360;
  @StorageProp('winHeight') winHeight: number = 720; // 屏幕高（判断海报比例是否与屏幕相符用）
  @State booted: boolean = false;
  @State bootError: string = '';
  @State sites: Site[] = [];
  @State siteIdx: number = -1;
  @State siteFilter: string = '';
  @State classes: TypeClass[] = [];
  @State curTid: string = '';
  @State curTname: string = '首页推荐';
  private classScroller: Scroller = new Scroller(); // 分类条滚动控制（选中项滚入可视区）
  private density: number = 0;             // px→vp 换算系数
  @State movies: Movie[] = [];
  private ds: ArrayDataSource<Movie> = new ArrayDataSource<Movie>(); // LazyForEach 数据源（渲染用）
  @State page: number = 1;
  @State pageCount: number = 1;
  @State listLoading: boolean = false;
  @State listError: string = '';
  @State showSiteSheet: boolean = false;
  @State refreshing: boolean = false;
  @State topTab: string = ''; // 当前选中的一级分类 type_id（'' = 推荐流）
  @State siteStatus: Record<string, string> = {};
  private probeCache: Record<string, string> = {};  // 会话级探测结果缓存
  private probeCacheAt: number = 0;                 // 上次全量探测完成时刻
  private probeOrder: Site[] = [];                  // 探测期冻结的展示顺序（可用在前/置底在后，自顶向下测）
  private probeRunning: boolean = false;            // 探测进行中（重开面板挂到现有进度） // 片源列表可用性探测结果
  private filterProbed: Set<string> = new Set<string>(); // 「源#分类」已问过源侧 filters（含无结果），避免重复请求
  @State filterGroups: FilterGroup[] = []; // 筛选维度（源提供或合成）
  @State picked: Record<string, string> = {}; // 已选筛选 key→v（'' = 全部）
  @State showFilter: boolean = false; // 筛选面板展开
  private probeSeq: number = 0;
  private statusAcc: Record<string, string> = {}; // 探测累积器（非 @State，批末快照）
  private ctx: common.UIAbilityContext | null = null;
  private homeWin: window.Window | null = null; // 首页窗口（状态栏图标配色用，取一次缓存）
  private lastConfigVersion: number = -1;
  @Prop @Watch('onTick') tick: number = 0;
  @State heroMovies: Movie[] = [];     // 推荐 Banner 的精选条目（当前列表前 HERO_COUNT 张有海报的）
  @State heroIndex: number = 0;        // 当前轮播到的 Banner 序号
  // 轮播"活动位置"（连续值）：整数=停在某页，小数=正滑在两页之间。指示器靠它做跟手的中间态。
  @State heroScrollA: number = 0;
  @State heroRating: Map<string, number> = new Map(); // 豆瓣评分快照（key=siteKey_vodId），best-effort
  @State heroIntro: Map<string, string> = new Map();   // 豆瓣简介快照（同上），海报墙副标题用
  @State heroCover: Map<string, string> = new Map();   // 豆瓣大封面快照（首屏全屏显示用；源站海报仅 270 宽）
  // 已知为**横屏**的海报地址（按 URL 记录，不是按片子）：横屏图在全屏竖屏容器里用 Cover
  // 会被巨幅放大裁切，需改"模糊衬底 + Contain 完整呈现"（见 HeroSlide）。
  // ★按 URL 而非 hkey 记录：豆瓣大封面晚到后 heroPic 会换 URL，竖屏大封面不能被旧判定带偏。
  // ★"比例与屏幕不符"的海报地址（用户 2026-10-16 扩展：不再局限于横屏图）：
  //   凡是宽高比与屏幕差得比较多的海报，一律**不裁切**——用"同图模糊铺底 + Contain 完整呈现"，
  //   两侧/上下的空档由模糊版的海报自身颜色过渡填满（= 用户说的"临近颜色过渡出去"）。
  // URL → 铺法档位："bottom"（底边留白：竖版标准/方图/宽图，留白由信息遮罩吸收）
  //                "sides"（左右留白：细长竖图，左右边做渐隐虚化）
  // 不在表里 = A 档（与屏幕比例接近）→ Cover 铺满、不加模糊层
  @State heroFillBand: Map<string, string> = new Map();
  // 上述海报的**实测像素尺寸**（键=URL，值="宽x高"）：用来算出"完整呈现"的精确盒子，
  // 只有盒子尺寸精确 == 海报边缘，才能对边缘做渐隐虚化、让它与模糊铺底平滑衔接。
  @State heroFillDims: Map<string, string> = new Map();
  @State heroFocused: boolean = false; // 首屏横幅是否处于 TV 焦点（焦点环）
  private heroCtrl: SwiperController = new SwiperController(); // 程序化跳页（换源/换片单时回到第 1 张）
  @State skelPulse: boolean = false;   // 首屏骨架屏的呼吸动画开关（onAppear 触发一次后自循环）
  private heroSeq: number = 0;         // Hero 代次：切源/刷新时自增，作废在途的 enrichHero
  private heroTried: Set<string> = new Set(); // 本会话已发起过豆瓣匹配的条目（每部片每会话最多一次网络）
  private heroAltsCache: Map<string, string[]> = new Map(); // 备选海报数组缓存（**身份稳定**）
  // ★高清封面补拉（2026-11-06 重写）：串行、带预算、限流可恢复
  private coverJobs: Map<string, CoverJob> = new Map<string, CoverJob>();
  private coverQueue: string[] = [];
  private coverBusy: boolean = false;
  private coverBudget: number = 0;
  private coverTimer: number = -1;
  private coverPausedUntil: number = 0;

  onTick(): void {
    // 容器 onPageShow 时自增 tick：检查配置代次并重载
    this.aboutToAppear();
  }

  aboutToAppear(): void {
    this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    // ★先把首页状态栏图标定成白色（首屏是深色海报+黑遮罩，浅色主题下深色图标看不清）
    this.applyStatusBarTint();
    if (!this.booted) {
      if (AppState.sites.length === 0) {
        this.boot();
      } else {
        this.afterBoot();
      }
    } else if (AppState.version !== this.lastConfigVersion) {
      // 从设置页切换/删除配置源后返回：源已变化，强制重载首页
      this.lastConfigVersion = AppState.version;
      this.sites = AppState.sites;
      this.siteIdx = AppState.siteIndex;
      Logger.info(TAG, `config switched -> reload home (v${AppState.version}, ${this.sites.length} sites)`);
      this.loadHome();
    }
  }

  async boot(): Promise<void> {
    try {
      await AppState.init(this.ctx!);
      this.afterBoot();
    } catch (e) {
      const err = e as Error;
      Logger.error(TAG, `boot: ${err.message}`);
      this.bootError = err.message;
    }
  }

  afterBoot(): void {
    this.booted = true;
    this.lastConfigVersion = AppState.version;
    this.sites = AppState.sites;
    this.siteIdx = AppState.siteIndex;
    this.loadHome();
  }

  // 注意：不能用 get 访问器——ArkTS 转换会丢弃 struct 内的自定义 getter，运行时取到 undefined
  siteName(): string {
    if (this.siteIdx >= 0 && this.siteIdx < this.sites.length) {
      return this.sites[this.siteIdx].name;
    }
    return '选择片源';
  }

  /**
   * 当前源是否 Emby 媒体服务器（type4）。
   * Emby 是「一台服务器」而不是采集站：源列表里只有它自己，切换源没有意义
   * → 顶栏隐藏片源胶囊（用户 2026-10-17 定稿）。
   */
  private embyActive(): boolean {
    return this.siteIdx >= 0 && this.siteIdx < this.sites.length && this.sites[this.siteIdx].type === 4;
  }

  /** 源类型角标：type0=JSON 接口，type1=XML 接口，type3=JS 蜘蛛，type4=Emby 媒体服务器 */
  static typeLabel(s: Site): string {
    if (s.type === 4) {
      return 'Emby';
    }
    if (s.type === 3) {
      return s.runnable ? 'JS' : 'JS✕';
    }
    return s.type === 1 ? 'XML' : 'JSON';
  }

  // 片单入口：this.movies 供条件渲染与首屏横幅取数（列表 UI 已移除，ds 暂时保留备用）
  private setMovies(list: Movie[]): void {
    this.movies = list;
    this.ds.replaceAll(list);
    this.refreshHero();
  }

  /**
   * 单条推荐打分（2026-10-16 定稿）：不是"取列表前几个"，而是按信号排序。
   *   ① 更新新鲜度（源站 vod_time/<last>，越近说明越"在更/刚上新"）
   *   ② 释出新鲜度（vod_pubdate / vod_year）
   *   ③ 豆瓣热度（评分人数；**只读本地缓存**，零网络）
   *   ④ 豆瓣评分
   *   ⑤ 连载中（"更新至第N集"）轻加分；已完结不加
   */
  private scoreOf(m: Movie, now: number): number {
    let s = 0;
    if (m.updateMs > 0) {
      const days = (now - m.updateMs) / 86400000;
      if (days <= 1) {
        s += 4;
      } else if (days <= 3) {
        s += 3.4;
      } else if (days <= 7) {
        s += 2.8;
      } else if (days <= 15) {
        s += 2.2;
      } else if (days <= 30) {
        s += 1.6;
      } else if (days <= 90) {
        s += 1;
      } else {
        s += 0.4;
      }
    } else {
      s += 1.2; // 源站没给时间：中性分
    }
    const y = Number(m.year);
    const cy = new Date(now).getFullYear();
    if (Number.isFinite(y) && y > 1970) {
      s += y >= cy ? 2 : (y >= cy - 1 ? 1.2 : (y >= cy - 3 ? 0.6 : 0.2));
    } else {
      s += 0.6;
    }
    const d = DoubanApi.cachedOnly(m.siteKey, m.vodId);
    if (d !== null) {
      const c = d.ratingCount;
      if (c >= 100000) {
        s += 3;
      } else if (c >= 50000) {
        s += 2.6;
      } else if (c >= 20000) {
        s += 2.2;
      } else if (c >= 5000) {
        s += 1.7;
      } else if (c >= 1000) {
        s += 1.2;
      } else if (c >= 100) {
        s += 0.7;
      }
      const r = d.rating;
      if (r >= 8.5) {
        s += 2;
      } else if (r >= 8) {
        s += 1.6;
      } else if (r >= 7.5) {
        s += 1.2;
      } else if (r >= 7) {
        s += 0.8;
      } else if (r >= 6) {
        s += 0.4;
      }
    }
    if (m.remarks.indexOf('更新至') >= 0 || m.remarks.indexOf('连载') >= 0) {
      s += 0.6;
    }
    return s;
  }

  /** 类型轮转排序：相邻尽量不同类，滑动时观感有节奏（剧集/电影/综艺/动漫混排） */
  private static roundRobinByType(list: Movie[]): Movie[] {
    const groups: Movie[][] = [];
    const idxOf = new Map<string, number>();
    for (let i = 0; i < list.length; i++) {
      const t = list[i].typeName.length > 0 ? list[i].typeName : '其他';
      let gi = idxOf.get(t);
      if (gi === undefined) {
        gi = groups.length;
        idxOf.set(t, gi);
        groups.push([]);
      }
      groups[gi].push(list[i]);
    }
    const out: Movie[] = [];
    let round = 0;
    while (out.length < list.length && round < list.length) {
      for (let g = 0; g < groups.length; g++) {
        if (round < groups[g].length) {
          out.push(groups[g][round]);
        }
      }
      round++;
    }
    return out;
  }

  /**
   * 推荐位选片：候选（有海报、非花絮预告、同名去重）→ 打分降序 → 同类型限量（保证混排）
   * → 不足则放宽补齐 → 类型轮转排序。返回 HERO_COUNT 条。
   */
  private buildHeroPicks(): Movie[] {
    const now = Date.now();
    const cands: HeroCand[] = [];
    const seen = new Set<string>();
    for (let i = 0; i < this.movies.length; i++) {
      const m = this.movies[i];
      if (m.pic.length === 0 || m.name.length === 0 || HERO_JUNK_RE.test(m.remarks)) {
        continue;
      }
      // ★按**系列**去重：同一部剧的不同季（「第N季」「S02」「（第二季）」）视为同一系列，
      //   只保留分最高的一季，避免推荐位出现同一部剧的多个季。
      const k = TitleKey.seriesKey(m.name);
      if (k.length === 0 || seen.has(k)) {
        continue;
      }
      seen.add(k);
      const c = new HeroCand();
      c.movie = m;
      c.score = this.scoreOf(m, now);
      cands.push(c);
    }
    cands.sort((a: HeroCand, b: HeroCand) => b.score - a.score);
    const cap: number = Math.max(2, Math.ceil(HERO_COUNT / 3));
    const picked: Movie[] = [];
    const typeCnt = new Map<string, number>();
    for (let i = 0; i < cands.length && picked.length < HERO_COUNT; i++) {
      const t = cands[i].movie.typeName;
      const n = typeCnt.get(t) ?? 0;
      if (n >= cap) {
        continue;
      }
      typeCnt.set(t, n + 1);
      picked.push(cands[i].movie);
    }
    for (let i = 0; i < cands.length && picked.length < HERO_COUNT; i++) {
      if (picked.indexOf(cands[i].movie) < 0) {
        picked.push(cands[i].movie);
      }
    }
    return HomeView.roundRobinByType(picked);
  }

  // 计算推荐 Banner 精选集：仅「推荐流」(topTab==='') 展示，取前 HERO_COUNT 张有海报的条目；
  // 切到具体分类浏览时不显示 Banner（避免推荐高亮与分类列表语义冲突）。
  // 海报墙轮播 + 标题/简介/评分的真正"推荐"效果靠此区承载。
  private refreshHero(): void {
    if (this.topTab !== '' || this.movies.length === 0) {
      this.heroSeq++; // 收起 Hero：作废在途 enrich，停止为其继续发请求
      this.coverQueue = [];
      this.coverJobs.clear();
      if (this.coverTimer >= 0) {
        clearTimeout(this.coverTimer);
        this.coverTimer = -1;
      }
      if (this.heroMovies.length !== 0) {
        this.heroMovies = [];
      }
      return;
    }
    const picks: Movie[] = this.buildHeroPicks();
    // 探针：切换分类后横幅为空时，看这里（movies=条目数 / pics=有海报数 / picks=入选数）
    let picCnt = 0;
    for (let i = 0; i < this.movies.length; i++) {
      if (this.movies[i].pic.length > 0) {
        picCnt++;
      }
    }
    const tnames: string[] = [];
    for (let i = 0; i < picks.length && i < HERO_COUNT; i++) {
      // 带源站简介长度：排查"首页无简介"时一眼看出是"源站没给"还是"没回退"
      tnames.push(`${picks[i].name.slice(0, 6)}(${picks[i].typeName}/c${picks[i].content.length})`);
    }
    Logger.info(TAG, `hero probe: tid=${this.curTid} movies=${this.movies.length} pics=${picCnt} picks=${picks.length} -> ${tnames.join(' / ')}`);
    if (picks.length === 0) {
      this.heroSeq++;
      if (this.heroMovies.length !== 0) {
        this.heroMovies = [];
      }
      return;
    }
    if (this.sameHeroPicks(picks)) {
      // 精选集未变（典型：推荐流下拉刷新，列表头 5 张没变）：
      // 保留当前轮播位置，不重置到第 1 张（避免每次刷新都"跳回去"），
      // ★且**不自增代次**——否则会把在途 enrich 的结果作废，而 heroTried 又拦住重试，
      //   该片评分/简介本会话就永远不上屏了。此处只补一次纯读的缓存扫描。
      this.enrichHero(this.heroSeq);
      // 片单未变也补一次：上次可能被限流/网络抖动卡住，而这次限流可能已经恢复
      this.seedHeroCovers();
      this.refillCoverBudget();
      this.enqueueVisibleCovers(false);
      return;
    }
    this.heroSeq++;
    this.heroMovies = picks;
    // 片单换代：重建备选海报缓存——★必须在**这里**（渲染外）建好，而不是等 HeroSlide 渲染时按需建：
    //   在渲染帧里新建数组 = 给已挂载的 PosterImage 改 @Prop，会触发
    //   "State variable 'alts' has changed during render! Application error!"（真机实测 2026-10-16）。
    const ac = new Map<string, string[]>();
    for (let i = 0; i < picks.length; i++) {
      const pm = picks[i];
      ac.set(`${pm.siteKey}_${pm.vodId}`, pm.pic.length > 0 ? [pm.pic] : []);
    }
    this.heroAltsCache = ac;
    this.heroIndex = 0;
    this.heroScrollA = 0; // 换片单：指示器跟手位置同步归零
    try {
      this.heroCtrl.changeIndex(0, false); // 新片单：无动画回到第 1 张
    } catch (e) {
      // 组件尚未挂载时忽略
    }
    // 先用持久化的尺寸缓存预登记（零网络）：同一张图第二次出现时首帧就是精确盒子
    for (let i = 0; i < this.heroMovies.length; i++) {
      const hm = this.heroMovies[i];
      this.prefillHeroSize(this.heroPic(hm, `${hm.siteKey}_${hm.vodId}`));
    }
    this.enrichHero(this.heroSeq); // 异步补全评分/简介（best-effort，不阻塞首屏）
    // ★冷启动首帧就能用上次解析到的高清（零网络）：配合高清已落盘，首帧直读本地文件
    this.seedHeroCovers();
    this.refillCoverBudget();
    this.enqueueVisibleCovers(false);
  }

  /**
   * 把 `cover_v1|` 里已解析过的封面**同步**灌进 heroCover（零网络）。
   * 这是「打开 App 就是高清」的关键：上次会话解析成功并落盘后，本次首帧直接命中本地文件。
   */
  private seedHeroCovers(): void {
    if (this.heroMovies.length === 0) {
      return;
    }
    let next: Map<string, string> | null = null;
    for (let i = 0; i < this.heroMovies.length; i++) {
      const m = this.heroMovies[i];
      const hkey = `${m.siteKey}_${m.vodId}`;
      if ((next === null ? this.heroCover : next).get(hkey) !== undefined) {
        continue;
      }
      const c = CoverApi.cached(m.siteKey, m.vodId);
      if (c === null) {
        continue;
      }
      if (next === null) {
        next = new Map(this.heroCover);
      }
      next.set(hkey, c.url);
      Logger.info(TAG, `hero cover seed: ${hkey} <- ${c.source}`);
    }
    if (next !== null) {
      this.heroCover = next;
    }
  }

  /** 一次进入首页的补拉预算（切页回来/下拉刷新都会补一点，避免一次打满） */
  private refillCoverBudget(): void {
    this.coverBudget = COVER_BUDGET_PER_ENTRY;
  }

  /** 只补当前可见的 1~3 张：轮播用户只看一张，没必要 12 张全解析 */
  private enqueueVisibleCovers(front: boolean): void {
    const idxs: number[] = [this.heroIndex, this.heroIndex + 1, this.heroIndex - 1];
    for (let i = 0; i < idxs.length; i++) {
      const idx = idxs[i];
      if (idx < 0 || idx >= this.heroMovies.length) {
        continue;
      }
      const m = this.heroMovies[idx];
      this.enqueueCover(`${m.siteKey}_${m.vodId}`, front);
    }
  }

  private enqueueCover(hkey: string, front: boolean): void {
    if (hkey.length === 0 || this.heroCover.get(hkey) !== undefined) {
      return; // 已经有可用的高清（或本次已升级过）
    }
    if (this.coverJob(hkey).dead) {
      return;
    }
    const at = this.coverQueue.indexOf(hkey);
    if (at >= 0) {
      if (front && at > 0) {
        this.coverQueue.splice(at, 1);
        this.coverQueue.unshift(hkey);
      }
      return;
    }
    if (front) {
      this.coverQueue.unshift(hkey);
    } else {
      this.coverQueue.push(hkey);
    }
    this.scheduleCoverTick(80);
  }

  private coverJob(hkey: string): CoverJob {
    let job = this.coverJobs.get(hkey);
    if (job === undefined) {
      job = new CoverJob();
      this.coverJobs.set(hkey, job);
    }
    return job;
  }

  private scheduleCoverTick(delay: number): void {
    if (this.coverTimer >= 0 || this.coverQueue.length === 0) {
      return;
    }
    this.coverTimer = setTimeout(() => {
      this.coverTimer = -1;
      this.runCoverQueue().catch(() => {
      });
    }, delay);
  }

  /**
   * 串行补拉 worker：并发 1、每次进入首页最多 3 部、失败退避、**限流不消耗预算**。
   * 与旧实现的关键差别：限流时暂停 30s 后还能恢复，而不是把 8 轮轮次空转完就永久放弃。
   */
  private async runCoverQueue(): Promise<void> {
    if (this.coverBusy) {
      return;
    }
    this.coverBusy = true;
    const seq = this.heroSeq;
    try {
      while (this.coverQueue.length > 0) {
        if (seq !== this.heroSeq) {
          this.coverQueue = []; // 片单已换代：待办全部作废
          return;
        }
        const now = Date.now();
        if (now < this.coverPausedUntil || this.coverBudget <= 0) {
          return;
        }
        const hkey = this.coverQueue.shift();
        if (hkey === undefined) {
          return;
        }
        const job = this.coverJob(hkey);
        if (job.dead || this.heroCover.get(hkey) !== undefined) {
          continue;
        }
        if (now < job.nextAt) {
          this.coverQueue.push(hkey); // 还在退避期，本轮先跳过
          break;
        }
        const m = this.heroByKey(hkey);
        if (m === null) {
          continue;
        }
        this.coverBudget--;
        const r = await this.resolveOne(m, hkey, seq);
        if (seq !== this.heroSeq) {
          return;
        }
        if (r === 'ok' || r === 'cancel') {
          if (r === 'ok') {
            job.attempts = 0;
            continue;
          }
          return;
        }
        if (r === 'rate-limited') {
          this.coverBudget++; // ★限流不是我方的错，不扣预算
          this.coverPausedUntil = Date.now() + COVER_RATE_PAUSE_MS;
          this.coverQueue.unshift(hkey);
          Logger.info(TAG, `Cover rate-limited, pause ${COVER_RATE_PAUSE_MS / 1000}s`);
          return;
        }
        if (r === 'no-source') {
          // ★不直接判死：`no-source` 可能来自一次网络抖动（豆瓣/百科/TVmaze 的 null 无法区分
          //   「确认无此片」与「请求失败」）。改成同样走退避，最多 4 次后由 attempts 收口。
          //   代价可忽略：真无封面时三个源都已写否定缓存，后续几次是零网络的瞬时返回。
          job.attempts++;
          if (job.attempts >= COVER_MAX_ATTEMPTS) {
            job.dead = true;
            Logger.info(TAG, `hero cover give-up: ${hkey} (no-source x${job.attempts})`);
            continue;
          }
          const w0 = COVER_BACKOFF_MS[Math.min(job.attempts - 1, COVER_BACKOFF_MS.length - 1)];
          job.nextAt = Date.now() + w0;
          this.coverQueue.push(hkey);
          continue;
        }
        job.attempts++;
        if (job.attempts >= COVER_MAX_ATTEMPTS) {
          job.dead = true;
          Logger.info(TAG, `hero cover give-up: ${hkey} attempts=${job.attempts}`);
          continue;
        }
        const wait = COVER_BACKOFF_MS[Math.min(job.attempts - 1, COVER_BACKOFF_MS.length - 1)];
        job.nextAt = Date.now() + wait;
        this.coverQueue.push(hkey);
      }
    } finally {
      this.coverBusy = false;
      // 队列还有货（退避中）：过一会儿再来，但不要空转
      if (this.coverQueue.length > 0 && this.coverBudget > 0
        && Date.now() >= this.coverPausedUntil) {
        this.scheduleCoverTick(3000);
      }
    }
  }

  private heroByKey(hkey: string): Movie | null {
    for (let i = 0; i < this.heroMovies.length; i++) {
      const m = this.heroMovies[i];
      if (`${m.siteKey}_${m.vodId}` === hkey) {
        return m;
      }
    }
    return null;
  }

  /**
   * 解析一张：源链逐个试，**下载成功才算命中**（豆瓣 l_ratio 有概率 403/404）。
   * 返回 ok / no-source / rate-limited / network / cancel。
   */
  private async resolveOne(m: Movie, hkey: string, seq: number): Promise<string> {
    const tried: Set<string> = new Set<string>();
    const state = new CoverResult();
    const deadline = Date.now() + COVER_CHAIN_DEADLINE_MS;
    for (let i = 0; i < 5; i++) {
      if (Date.now() > deadline) {
        state.reason = 'timeout';
        break;
      }
      const cand = await CoverApi.next(m, tried, state);
      if (seq !== this.heroSeq) {
        return 'cancel';
      }
      if (cand === null) {
        break;
      }
      const local = await CoverApi.materialize(m, cand);
      if (seq !== this.heroSeq) {
        return 'cancel';
      }
      if (local.length === 0) {
        Logger.info(TAG, `hero cover dead url (${cand.source}): ${cand.url.substring(0, 72)}`);
        continue; // 换下一个源
      }
      this.promoteHero(hkey, m.pic, cand, seq);
      Logger.info(TAG, `hero cover ok: ${hkey} <- ${cand.source} ${cand.url.substring(0, 72)}`);
      return 'ok';
    }
    if (state.reason === 'rate-limited') {
      return 'rate-limited';
    }
    if (state.reason === 'no-source') {
      return 'no-source';
    }
    return 'network';
  }

  /**
   * 换图（本会话补齐后立即生效）：文件**已落盘**才调用，所以换上去的是本地文件，解码快。
   * ★必须继承旧 URL 的「铺法档位 + 像素尺寸」：否则 heroFillBand 按新 URL 查不到，
   *   isHeroFill 瞬间变 false，整屏会从「模糊衬底 + Contain」跳成「Cover 裁切」。
   */
  private promoteHero(hkey: string, baseUrl: string, cand: CoverCandidate, seq: number): void {
    setTimeout(() => {
      if (seq !== this.heroSeq) {
        return; // 渲染外落地，且防串代
      }
      const old = this.heroCover.get(hkey) ?? baseUrl;
      const cm = new Map(this.heroCover);
      cm.set(hkey, cand.url);
      this.heroCover = cm;
      if (old.length > 0 && old !== cand.url) {
        const band = this.heroFillBand.get(old);
        if (band !== undefined) {
          const b = new Map(this.heroFillBand);
          b.set(cand.url, band);
          this.heroFillBand = b;
        }
        const dims = this.heroFillDims.get(old);
        if (dims !== undefined) {
          const d = new Map(this.heroFillDims);
          d.set(cand.url, dims);
          this.heroFillDims = d;
        }
      }
      Logger.info(TAG, `hero cover promote: ${hkey} <- ${cand.source}`);
    }, 0);
  }

  /** PosterImage 上报「这张图偏小」时，把它插到队首（用户正在看它） */
  private onHeroLowRes(url: string): void {
    for (let i = 0; i < this.heroMovies.length; i++) {
      const m = this.heroMovies[i];
      const hkey = `${m.siteKey}_${m.vodId}`;
      if (this.heroCover.get(hkey) === url || m.pic === url) {
        this.enqueueCover(hkey, true);
        return;
      }
    }
  }

  // 精选集是否与当前一致（按 siteKey+vodId 逐项比对；长度不同即视为变化）
  private sameHeroPicks(picks: Movie[]): boolean {
    if (picks.length !== this.heroMovies.length) {
      return false;
    }
    for (let i = 0; i < picks.length; i++) {
      if (picks[i].siteKey !== this.heroMovies[i].siteKey || picks[i].vodId !== this.heroMovies[i].vodId) {
        return false;
      }
    }
    return true;
  }

  // 异步补全 Banner 的豆瓣评分/简介（best-effort，绝不影响列表本身）：
  //   1) 只读缓存优先（详情页已访问过的片秒出，零网络）；
  //   2) 本会话已发起过匹配的条目直接跳过——每部片每会话最多一次网络。
  //      否则下拉刷新 / 切分类回推荐流会把同一批片反复喂给豆瓣（冷启打满匿名配额连累全局）；
  //   3) 限频中立即停止本轮（本轮不再发起网络，只等缓存/用户进详情补齐）；
  //   4) 带代次号：列表已换代（切源/刷新）时立即放弃——不写过期结果、也不再发后续请求。
  // 每次更新都整体重赋值 @State（新建 Map 再 set 再回赋），确保 UI 重渲染（Map 原地 mutation ArkUI 不保证触发）。
  private async enrichHero(seq: number): Promise<void> {
    // ★并发 3 个槽位（滑动式）：5 张海报的豆瓣数据要在用户划到之前就备好。
    //   串行时第 4、5 张要等前面逐个拉完（2 秒以上），用户先划过去就只看到"有片名没简介"，
    //   过一会儿才补上——观感即"滑动后信息刷新慢"。并发不增加请求总数，只是并行发起。
    let next = 0;
    const eager: number = Math.min(6, this.heroMovies.length); // 只预取前 6 张，其余划过即补
    const worker = async (): Promise<void> => {
      while (true) {
        if (seq !== this.heroSeq) {
          return;
        }
        const i = next;
        next++;
        if (i >= eager) {
          return;
        }
        const m = this.heroMovies[i];
        const key = `${m.siteKey}_${m.vodId}`;
        if ((this.heroRating.get(key) ?? 0) > 0 || this.heroIntro.get(key) !== undefined) {
          continue;
        }
        const cached = DoubanApi.cachedOnly(m.siteKey, m.vodId);
        if (cached !== null) {
          this.applyHeroInfo(key, cached.rating, cached.intro, cached.coverUrl, cached.confidence);
          continue;
        }
        if (this.heroTried.has(key)) {
          continue; // 本次会话已匹配过（含"确认无匹配"的否定缓存），不再重复请求
        }
        if (DoubanApi.rateLimited()) {
          return; // 限频中：本槽位停止（其余槽位也很快会看到同样的限制）
        }
        this.heroTried.add(key); // ★先记后发：无论成败，本会话都不再对同一部片发起第二次匹配
        try {
          const info = await DoubanApi.cachedMatch(m, 0);
          if (seq !== this.heroSeq) {
            return; // 列表已换代：请求与结果均已过期
          }
          if (info !== null) {
            this.applyHeroInfo(key, info.rating, info.intro, info.coverUrl, info.confidence);
          } else {
            // ★豆瓣未收录（港澳/欧美/日韩较常见）→ 百科兜底：补简介 + 封面（无评分）
            await this.heroBaike(m, key, seq);
          }
        } catch (e) {
          // 单条失败不影响其余 Banner
        }
      }
    };
    // ★并发 3 → 2（2026-10-16）：冷启动一次性打十几条匹配，实测容易触发豆瓣限流，
    //   而限流返回的空响应会被误判成"豆瓣无此片"→ 整片信息缺失。降并发是最直接的缓解。
    const ws: Promise<void>[] = [];
    for (let w = 0; w < 2; w++) {
      ws.push(worker());
    }
    await Promise.all(ws);
  }

  /**
   * "划到哪张、立刻补哪张"：Swiper 索引一变化就为当前这张单独补豆瓣数据，
   * 不排队等 enrichHero 的剩余槽位（保证滑动结束后信息能立刻完整显示）。
   */
  private ensureHeroInfo(idx: number): void {
    if (idx < 0 || idx >= this.heroMovies.length) {
      return;
    }
    const m = this.heroMovies[idx];
    const key = `${m.siteKey}_${m.vodId}`;
    if ((this.heroRating.get(key) ?? 0) > 0 || this.heroIntro.get(key) !== undefined) {
      return;
    }
    const cached = DoubanApi.cachedOnly(m.siteKey, m.vodId);
    if (cached !== null) {
      this.applyHeroInfo(key, cached.rating, cached.intro, cached.coverUrl, cached.confidence);
      return;
    }
    if (this.heroTried.has(key) || DoubanApi.rateLimited()) {
      return;
    }
    this.heroTried.add(key);
    const seq = this.heroSeq;
    DoubanApi.cachedMatch(m, 0).then((info: DoubanInfo | null) => {
      if (seq !== this.heroSeq) {
        return;
      }
      if (info !== null) {
        this.applyHeroInfo(key, info.rating, info.intro, info.coverUrl, info.confidence);
      } else {
        // ★豆瓣未收录 → 百科兜底（异步，不阻塞滑动）
        this.heroBaike(m, key, seq).catch(() => {
        });
      }
    }).catch(() => {
    });
  }

  /**
   * 百科兜底（豆瓣未收录时）：只补**简介 + 封面**（百科没有结构化评分，不写 heroRating）。
   * ★走独立方法而不是复用 applyHeroInfo：后者的封面分支带"必须是豆瓣 l_ratio 大图"的校验，
   *   百科图不满足；且这样改动完全不碰豆瓣现有路径。
   */
  private async heroBaike(m: Movie, key: string, seq: number): Promise<void> {
    try {
      const bk = await BaikeApi.cachedMatch(m);
      if (seq !== this.heroSeq || bk === null) {
        return;
      }
      if (bk.abstract.length > 0 && this.heroIntro.get(key) === undefined) {
        const it = new Map(this.heroIntro);
        it.set(key, bk.abstract);
        this.heroIntro = it;
      }
      // ★封面同样交给 CoverApi 统一处理（这里只管简介），避免两套闸门口径不一致
    } catch (e) {
      // 单条失败不影响其余 Banner
    }
  }

  // 评分/简介/大封面落到 @State：整体重赋值触发重渲染（Map 原地 mutation 不保证刷新 UI）；已有值不覆盖（首果优先）
  private applyHeroInfo(key: string, rating: number, intro: string, cover: string, confidence: number): void {
    if (rating > 0 && (this.heroRating.get(key) ?? 0) <= 0) {
      const r = new Map(this.heroRating);
      r.set(key, rating);
      this.heroRating = r;
    }
    if (intro.length > 0 && this.heroIntro.get(key) === undefined) {
      const it = new Map(this.heroIntro);
      it.set(key, intro);
      this.heroIntro = it;
    }
    // ★封面不再在这里写（2026-11-06）：改由 CoverApi 统一把关（豆瓣/百科/TVmaze 多源 + 下载验证），
    //   本方法只负责评分与简介。旧实现把封面绑死在此处，导致「confidence>=2 + URL 含 l_ratio_poster」
    //   两道闸门任一不满足就永久停在 270 宽源海报。
    cover = cover;
    confidence = confidence;
  }

  // 翻页追加：只通知新增区间（onDataAdded），避免整表重建
  private appendMovies(added: Movie[]): void {
    if (added.length === 0) {
      return;
    }
    this.movies = this.movies.concat(added);
    this.ds.append(added);
  }

  // 当前是否展示首屏 Banner（推荐流 + 有带海报的精选）
  private heroOn(): boolean {
    // ★首屏横幅**只属于「首页」**（推荐位）；分类浏览一律用列表形态（用户 2026-10-16 定稿）
    return this.topTab === '' && this.heroMovies.length > 0;
  }

  /** 首屏数据加载中（骨架屏阶段）：除"无源欢迎页 / 各类错误页"外的空数据态 */
  private loadingHero(): boolean {
    return this.topTab === '' && this.bootError.length === 0 && this.listError.length === 0
      && this.movies.length === 0 && !(this.booted && this.sites.length === 0);
  }

  /**
   * 是否**沉浸式首屏**：有首屏 Banner 时，海报通栏满屏（顶到屏幕最上缘），
   * 顶栏/分类条改为悬浮在海报上（海报上方一段做渐变虚化+顶部渐隐为它们让出可读性）。
   * ★加载中（骨架屏）也算沉浸式：骨架与真实首屏用**同一套布局**，加载完成时不跳版。
   */
  private immersiveHead(): boolean {
    return this.heroOn() || this.loadingHero();
  }

  /**
   * ★首页状态栏图标配色（2026-10-18 定稿版）。
   *
   * ① 首页沉浸态（`topTab === ''`，含骨架屏）→ **固定白色图标**。
   *    · 用户定稿："回归首页状态栏保持亮色的方案"——此前试过**按海报亮度自适应**（采样顶部亮度、
   *      亮海报用深色图标），实测效果不理想，已整体回退（`common/PosterTone.ets` 一并删除）。
   *    · 顶部有黑色渐隐遮罩托底，白图标在深/浅海报上均可读。
   *    · ★判定用 `topTab === ''` 而不是 `immersiveHead()`：横幅数据未到位时 heroOn() 为假，
   *      但骨架屏同布局（同样深色铺满），用 heroOn 会让图标"白→深→白"闪。
   *
   * ② 必须能"恢复主题"：HomeView 常驻在 Index 里（不是 NavDestination），
   *    若这里把系统栏设成白色却**不复位**，切到「我的」等白底页面就会白底白字
   *    （用户报障："我的页面没有按照主题变色"）。
   *    ⇒ `forceTheme = true` 时忽略首页逻辑，直接按主题给色（由可见性变化调用）。
   *
   * ★窗口对象缓存到 `homeWin`，避免每次切分类都异步 getLastWindow。
   */
  private applyStatusBarTint(forceTheme: boolean = false): void {
    const ctx = this.ctx;
    if (ctx === null) {
      return;
    }
    const dark = WindowBar.isDarkConfig(ctx);
    let fg: string;
    if (!forceTheme && this.topTab.length === 0) {
      // 首页沉浸态：**固定白色**（用户 2026-10-18 定稿："回归首页状态栏保持亮色"——
      //   海报亮度自适应实测效果不理想，已回退）。顶部有黑色渐隐遮罩托底，白图标可读。
      fg = '#EDEDF2';
    } else {
      fg = dark ? '#EDEDF2' : '#1B1B22';
    }
    const put = (win: window.Window): void => {
      this.homeWin = win;
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: fg
      }).catch(() => {
      });
    };
    if (this.homeWin !== null) {
      put(this.homeWin);
      return;
    }
    window.getLastWindow(ctx).then(put).catch(() => {
    });
  }


  // 响应式列数（数值）：Banner 跨列与列模板共用同一断点，避免两处不一致
  private gridColumnCount(): number {
    const w = this.winWidth;
    if (w >= 1000) {
      return 6;
    }
    if (w >= 720) {
      return 4;
    }
    return 3;
  }

  // 响应式列数：随窗口宽度（vp）自适应，兼顾手机/平板/折叠屏/2in1
  private gridColumns(): string {
    const n = this.gridColumnCount();
    let tpl = '1fr';
    for (let i = 1; i < n; i++) {
      tpl += ' 1fr';
    }
    return tpl;
  }

  async loadHome(manual: boolean = false): Promise<void> {
    this.classes = [];
    this.curTid = '';
    this.curTname = '首页推荐';
    this.setMovies([]);
    this.page = 1;
    this.pageCount = 1;
    this.topTab = '';
    this.applyStatusBarTint(); // 回到首页推荐态：状态栏图标改回白色（深色海报）
    this.filterGroups = [];
    this.picked = {};
    this.showFilter = false;
    await this.loadHomeWithFailover(manual);
  }

  // 片源可用性探测（状态机：待检测 → 检测中 → Xms(延迟)/无数据/检测失败）
  // 分批并发 8、短超时轻量探测；累积器写入 + 批末快照，逐批推进直到全部测完
  async probeSites(): Promise<void> {
    // 会话缓存：5 分钟内直接复用上次探测结果，避免每次打开列表全量重探
    if (Date.now() - this.probeCacheAt < PROBE_TTL_MS && Object.keys(this.probeCache).length > 0) {
      this.statusAcc = {};
      const cur = AppState.sites;
      for (let i = 0; i < cur.length; i++) {
        const cached = this.probeCache[cur[i].key];
        this.statusAcc[cur[i].key] = cached !== undefined ? cached : '待检测';
      }
      this.snapshotStatus();
      return;
    }
    // 已有探测在跑：直接挂到进行中的进度上（不重置、不重复发起）
    if (this.probeRunning) {
      this.snapshotStatus();
      return;
    }
    const seq = ++this.probeSeq;
    this.probeRunning = true;
    this.statusAcc = {};
    // 冻结探测顺序 = 打开面板时的可见顺序（可用在前/置底在后）：
    // 状态自顶向下填充；失败源的实时置底重排推迟到探测结束后才影响显示
    this.probeOrder = this.sortedSites();
    const sites = this.probeOrder;
    for (let i = 0; i < sites.length; i++) {
      this.statusAcc[sites[i].key] = '待检测';
    }
    this.snapshotStatus();
    // 滑动窗口线程池：N 个槽位并行拉取，任一源测完立即补入下一个（不再按批等待）
    let nextIdx = 0;
    const worker = async (): Promise<void> => {
      while (true) {
        if (seq !== this.probeSeq) {
          return;
        }
        const i = nextIdx;
        nextIdx++;
        if (i >= sites.length) {
          return;
        }
        const site = sites[i];
        this.statusAcc[site.key] = '检测中';
        this.snapshotStatus();
        const st = await this.probeTimed(site, seq);
        if (seq !== this.probeSeq) {
          return;
        }
        if (st.length > 0) {
          this.applyProbeResult(site, st);
        }
      }
    };
    const workers: Promise<void>[] = [];
    for (let w = 0; w < PROBE_CONCURRENCY; w++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    this.probeRunning = false;
    this.probeCacheAt = Date.now();
    const snapshot: Record<string, string> = {};
    const keys = Object.keys(this.statusAcc);
    for (let i = 0; i < keys.length; i++) {
      snapshot[keys[i]] = this.statusAcc[keys[i]];
    }
    this.probeCache = snapshot;
  }

  // 可用状态判定（格式 "719ms"）
  private static isOkStatus(s: string): boolean {
    return s.length > 2 && s.endsWith('ms');
  }

  // 延迟分级配色：快(<800ms)=绿 / 中(800-2000ms)=黄 / 慢(≥2000ms)=橙；
  // 检测中=蓝（让出橙色给"慢"）；检测失败=红；无数据/待检测/本端不支持=灰
  /**
   * 源探测状态色。
   * ★片源面板是**固定深色毛玻璃**（`#66000000` + COMPONENT_THICK），因此这里必须用
   *   固定亮色而不是主题色：浅色主题的 `tv_yellow #B8860B` / `tv_blue #2D6CDF` /
   *   `tv_green #1E8E3E` 压深色底会发闷、糊成一片（用户 2026-10-18 要求"整窗配色都适配"）。
   *   （本方法仅被片源面板调用，改动不会影响其它页面。）
   */
  probeColor(status: string): ResourceColor {
    if (HomeView.isOkStatus(status)) {
      const ms = Number(status.substring(0, status.length - 2));
      if (!Number.isFinite(ms) || ms >= 2000) {
        return '#FF8A3D'; // 慢：橙（与主色同族，深底可读）
      }
      if (ms >= 800) {
        return '#FBBF24'; // 中：亮黄
      }
      return '#4ADE80'; // 快：亮绿
    }
    if (status === '检测中') {
      return '#60A5FA'; // 亮蓝
    }
    if (status === '检测失败') {
      return '#F87171'; // 亮红
    }
    return '#66FFFFFF';
  }

  private snapshotStatus(): void {
    const snapshot: Record<string, string> = {};
    const keys = Object.keys(this.statusAcc);
    for (let i = 0; i < keys.length; i++) {
      snapshot[keys[i]] = this.statusAcc[keys[i]];
    }
    this.siteStatus = snapshot;
  }

  // 单源探测（纯计算不写状态）+ 看门狗：超时按检测失败处理并立即释放并发名额，
  // 慢源在后台自然结束（结果被丢弃），不阻塞队列中后续源
  private probeTimed(site: Site, seq: number): Promise<string> {
    const limit: number = site.type === 3 ? PROBE_TIMEOUT_JS_MS : PROBE_TIMEOUT_MS;
    return new Promise<string>((resolve) => {
      let done = false;
      const timer = setTimeout(() => {
        if (!done) {
          done = true;
          Logger.info(TAG, `probe timeout(${limit}ms): ${site.name}`);
          resolve('检测失败');
        }
      }, limit);
      this.probeStatusOf(site, seq).then((st: string) => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve(st);
        }
      }).catch(() => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve('检测失败');
        }
      });
    });
  }

  private async probeStatusOf(site: Site, seq: number): Promise<string> {
    // Java 类（csp_*）源本客户端跑不了：直接标注、不发起任何请求，也不隐藏
    // （保留条目是为了让用户明白该配置里确实有这些源，而不是被我们吞掉）
    if (site.type === 3 && !site.runnable) {
      return '本端不支持';
    }
    let status = '检测失败';
    try {
      const cost = await CmsApi.probe(site);
      if (seq !== this.probeSeq) {
        return '';
      }
      if (cost >= 0) {
        status = `${cost}ms`;
      } else if (cost === -2) {
        status = '无数据';
      }
    } catch (e) {
      if (seq !== this.probeSeq) {
        return '';
      }
    }
    return status;
  }

  private applyProbeResult(site: Site, status: string): void {
    this.statusAcc[site.key] = status;
    this.probeCache[site.key] = status;
    // 全量结果落日志：面板会随结果实时重排，靠 UI 抓取容易串行；日志是唯一可靠来源
    Logger.info(TAG, `PROBE\t${site.name}\t${status}`);
    // §3.4 失败三分类：
    //   检测失败（超时/连接失败）→ net_fail 计数，连续 3 次才 demote（瞬时抖动不沉底）；
    //   无数据（HTTP 200 但内容不像列表）→ parse_fail，只标记「疑似源站改版」，不 demote；
    //   可用 → 清零计数并取消置底（原行为保留）。
    if (status === '检测失败') {
      AppState.recordSiteNetFail(site.key);
    } else if (status === '无数据') {
      AppState.recordSiteParseFail(site.key);
    } else if (HomeView.isOkStatus(status)) {
      AppState.recordSiteOk(site.key);
      AppState.undemoteSite(site.key);
    }
    this.snapshotStatus();
    Logger.info(TAG, `probe ${site.name} => ${status}`);
  }

  /** §3.4 一键重检：清计数/取消置底 → 作废探测缓存 → 立即重新全量探测 */
  async recheckSite(site: Site): Promise<void> {
    AppState.recheckSite(site.key);
    this.probeCacheAt = 0;
    this.probeCache = {};
    Toast.info(`已重新检测「${site.name}」`);
    await this.probeSites();
  }

  // 一级分类点击（动态适配源）：有 type_pid 层级 → 子类进"类型"筛选维度；
  // 无层级 → 直接选中该分类；父类本身不占类型选项（语义=全部）
  // 分类 chip 弹性脉冲
  // 选中项滚入可视区（居中）；定位失败静默
  private scrollChipTo(id: string): void {
    try {
      if (this.density <= 0) {
        const d = display.getDefaultDisplaySync();
        this.density = d.densityPixels > 0 ? d.densityPixels : 3.5;
      }
      const chip = componentUtils.getRectangleById(id);
      const area = componentUtils.getRectangleById('classScrollArea');
      const left = chip.windowOffset.x - area.windowOffset.x; // px
      // ★已完整可见就不滚动（2026-10-16 修复）：
      //   分类只有几个时整排都可见，此时"滚到居中"是一次无谓位移；更麻烦的是 topTab
      //   变化会让右侧筛选图标出现/消失 → Scroll 可视宽度改变 → 滚动目标失效，
      //   表现为「滚过去→布局变→再修正→动画结束再修正」的来回跳动。
      if (left >= 0 && left + chip.size.width <= area.size.width) {
        return;
      }
      const target = this.classScroller.currentOffset().xOffset
        + (left - (area.size.width - chip.size.width) / 2) / this.density;
      this.classScroller.scrollTo({
        xOffset: Math.max(0, target),
        yOffset: 0,
        animation: { duration: 240, curve: Curve.EaseOut }
      });
    } catch (e) {
      // 静默
    }
  }

  async pickTopClass(c: TypeClass): Promise<void> {
    Haptic.light();
    this.topTab = c.typeId;
    this.applyStatusBarTint(); // 切到分类列表：状态栏图标恢复跟随主题（浅色主题=深色图标）
    this.curTid = c.typeId;
    this.curTname = c.typeName;
    const children: TypeClass[] = this.classes.filter((cc: TypeClass) => cc.typePid === c.typeId);

    // 本地就能确定的筛选维度：同步装配完立刻走，绝不 await 源侧 filters。
    // 之前 await fetchFilters 挡在 fetchList 前面，而它对 t=1 源会发 2 个 HTTP 请求
    //（Http 默认 12s/30s 超时）→ 表现为「切类型后列表半天不刷新」。
    const groups: FilterGroup[] = [];
    if (children.length >= 2) {
      const tg = new FilterGroup('t', '类型');
      for (let i = 0; i < children.length; i++) {
        tg.values.push(new FilterValue(children[i].typeId, children[i].typeName));
      }
      groups.push(tg);
    }
    // ★Emby 不是 Apple CMS：没有 hits/score/area 概念，改用它真实的维度
    //   （排序 + 方向 + 已看状态；类型/分级随后由 /Items/Filters 异步补齐并缓存 24h）
    //   ★★2026-10-17 真机实测（务必遵守）：本服务器**支持** SortBy 全系 + SortOrder 双向、
    //     Genres / OfficialRatings / Filters(IsPlayed|IsUnplayed)；但**完全忽略年份过滤**
    //     （Years / MinProductionYear / ProductionYear / MinCommunityRating 实测 total 恒为未过滤总数）。
    //     故 Emby 分支**不得**再提供「年份」筛选行 —— 那是点了没反应的假控件。
    const curSite = AppState.currentSite;
    if (curSite !== null && curSite.type === 4) {
      groups.push(this.embyBy());
      groups.push(this.embyDir());
      groups.push(this.embyWatched());
    } else {
      groups.push(this.defaultBy());
      groups.push(this.defaultYear());
      groups.push(this.defaultArea());
    }
    this.filterGroups = groups;

    this.picked = {};
    for (let i = 0; i < groups.length; i++) {
      const gk = groups[i].key;
      if ((gk === 'by' || gk === 'dir') && groups[i].values.length > 0) {
        // ★by/dir 都要给默认选中项（CMS=time / Emby=date；方向默认降序），
        //   否则面板里该行两个选项都不高亮（点过才亮），用户看不出当前排序状态
        this.picked[gk] = groups[i].values[0].v;
      }
    }
    this.showFilter = false;
    this.setMovies([]);
    this.page = 1;
    this.pageCount = 1;

    // 源侧 filters 后台补齐（可选增强，不阻塞列表）；同源同分类只问一次
    this.loadSourceFilters(c.typeId);

    await this.fetchList(true);
  }

  /**
   * 后台拉取源侧 filters 并并入当前面板。
   * 失败或为空只记一次，避免每次切分类都重复发无效请求（精准性不受影响：
   * 拿得到就补上，拿不到就用本地合成的 排序/年份/地区）。
   */
  private loadSourceFilters(tid: string): void {
    const site = AppState.currentSite;
    if (site === null) {
      return;
    }
    const cacheKey = `${site.key}#${tid}`;
    if (this.filterProbed.has(cacheKey)) {
      return;
    }
    this.filterProbed.add(cacheKey);
    // ★Emby 走它自己的筛选接口（/Items/Filters → 类型/年份/分级，缓存 24h）；
    //   CmsJsonApi.fetchFilters 是 Apple CMS 的 `ac=filters`，对 Emby 只会白发请求
    const req = site.type === 4
      ? EmbyApi.fetchFilters(site, tid)
      : CmsJsonApi.fetchFilters(site, tid);
    req.then((srcGroups: FilterGroup[]) => {
      // 期间用户可能又切了分类：丢弃过期结果
      if (srcGroups.length === 0 || this.topTab !== tid) {
        return;
      }
      const merged = this.filterGroups.slice();
      for (let i = 0; i < srcGroups.length; i++) {
        const g = srcGroups[i];
        if (g.key === 'class' || g.key === 't') {
          continue;
        }
        if (!merged.some((x: FilterGroup) => x.key === g.key)) {
          merged.push(g);
        }
      }
      this.filterGroups = merged;
    }).catch(() => {
    });
  }

  // 源不提供 filters 时的合成维度（Apple CMS 标准参数）
  defaultBy(): FilterGroup {
    const by = new FilterGroup('by', '排序');
    by.values.push(new FilterValue('time', '最新'));
    by.values.push(new FilterValue('hits', '最热'));
    by.values.push(new FilterValue('score', '评分'));
    return by;
  }

  // Emby 排序（对应 SortBy；值用内部短名，翻译在 EmbyApi.filterQuery）
  // ★实测本服务器对以下 SortBy **全部生效**：DateCreated / PremiereDate / ProductionYear /
  //   CommunityRating / SortName / Random（2026-10-17 真机逐项验证，首条随参数变化）
  embyBy(): FilterGroup {
    const by = new FilterGroup('by', '排序');
    by.values.push(new FilterValue('date', '最近添加'));
    by.values.push(new FilterValue('premiere', '发行时间'));
    by.values.push(new FilterValue('rating', '评分'));
    by.values.push(new FilterValue('year', '制作年份'));
    by.values.push(new FilterValue('name', '名称'));
    by.values.push(new FilterValue('random', '随机'));
    return by;
  }

  // Emby 排序方向（SortOrder）★实测 Ascending/Descending 双向均生效
  //   用户明确需要"按发行时间从早到晚"这类表达 → 方向必须独立成行
  embyDir(): FilterGroup {
    const d = new FilterGroup('dir', '方向');
    d.values.push(new FilterValue('desc', '降序'));
    d.values.push(new FilterValue('asc', '升序'));
    return d;
  }

  // Emby 观看状态（Filters=IsPlayed/IsUnplayed）
  embyWatched(): FilterGroup {
    const w = new FilterGroup('watched', '观看');
    w.values.push(new FilterValue('unplayed', '未看'));
    w.values.push(new FilterValue('played', '已看'));
    return w;
  }

  defaultYear(): FilterGroup {
    const year = new FilterGroup('year', '年份');
    const y = new Date().getFullYear();
    for (let i = 0; i < 12; i++) {
      year.values.push(new FilterValue(`${y - i}`, `${y - i}`));
    }
    return year;
  }

  defaultArea(): FilterGroup {
    const area = new FilterGroup('area', '地区');
    const areas = ['大陆', '香港', '台湾', '美国', '韩国', '日本', '泰国', '英国', '法国', '其他'];
    for (let i = 0; i < areas.length; i++) {
      area.values.push(new FilterValue(areas[i], areas[i]));
    }
    return area;
  }

  // 筛选项点击（t 维度联动 curTid）
  async pickFilter(key: string, v: string): Promise<void> {
    this.picked[key] = v;
    if (key === 't') {
      this.curTid = v; // t 参数走 curTid，不进 params
    }
    this.setMovies([]);
    this.page = 1;
    this.pageCount = 1;
    await this.fetchList(true);
  }

  // 是否有生效的筛选（决定"筛选"按钮是否变橙色；"全部"=空值不算）
  hasActiveFilter(): boolean {
    const keys = Object.keys(this.picked);
    for (let i = 0; i < keys.length; i++) {
      const v = this.picked[keys[i]];
      if (v !== undefined && v.length > 0) {
        return true;
      }
    }
    return false;
  }

  // 一级分类 = 源 class 的顶级（type_pid=0）；源无层级信息时平铺全部
  // 但源的「推荐/精选/首页」与界面自带的「推荐」chip 语义重复，需剔除，
  // 否则顶部会出现「推荐 推荐 精选 …」（腾讯视频等官源实测如此）
  private static readonly RECOMMEND_ALIASES: string[] = [
    '推荐', '精选', '首页', '精选推荐', '热门推荐', '最新推荐'
  ];

  private isRecommendAlias(name: string): boolean {
    const n = name.trim();
    for (let i = 0; i < HomeView.RECOMMEND_ALIASES.length; i++) {
      if (n === HomeView.RECOMMEND_ALIASES[i]) {
        return true;
      }
    }
    return false;
  }

  topLevelClasses(): TypeClass[] {
    const hasHierarchy = this.classes.some((c: TypeClass) => c.typePid.length > 0 && c.typePid !== '0');
    const src = hasHierarchy
      ? this.classes.filter((c: TypeClass) => c.typePid === '0' || c.typePid === '')
      : this.classes;
    // 剔除与内置「推荐」重复的别名分类（其内容已由「推荐」tab 的 home() 流覆盖）
    const out: TypeClass[] = [];
    for (let i = 0; i < src.length; i++) {
      if (!this.isRecommendAlias(src[i].typeName)) {
        out.push(src[i]);
      }
    }
    return out;
  }

  // 首页加载：当前源失败时自动顺延尝试其他源（TVBox 源存活率低）
  // 全量顺延：DNS 死亡的源 NXDOMAIN 秒拒不会拖慢，直到找到可用源或全部试完
  async loadHomeWithFailover(manual: boolean): Promise<void> {
    const sites = AppState.sites;
    if (sites.length === 0) {
      return;
    }
    const startIdx = Math.max(0, AppState.siteIndex);
    // 用户手动选源时不顺延：否则点「爱奇艺」会因为它本身无数据而静默跳到下一个源
    //（实测会跳到优酷，用户看到的是"我点爱奇艺怎么变成优酷了"）
    const maxTry = manual ? 1 : sites.length;
    let lastErr = '';
    this.listLoading = true;
    this.listError = '';
    for (let i = 0; i < maxTry; i++) {
      const site = sites[(startIdx + i) % sites.length];
      try {
        // 分类表与列表并行拉取：videolist 响应通常不带 class，
        // 串行 await 会白白多花一个网络往返（切源变慢的主因之一）
        // §3.1 手动选源（manual）强制绕过 CMS 响应缓存
        const classesP = CmsApi.fetchClasses(site, manual);
        const vp = await CmsApi.list(site, '', 1, null, manual);
        if (vp.list.length === 0) {
          // 空数据（被拦截/失效的源常返回网页或空列表）→ 继续试下一个源
          lastErr = `${site.name}: 返回空数据`;
          Logger.info(TAG, `site ${site.name} returned empty, try next`);
          continue;
        }
        AppState.setSite(site.key);
        this.siteIdx = AppState.siteIndex;
        this.classes = vp.classes;
        // videolist 响应通常不带 class：补拉 ac=list 分类表（两级分类/筛选的依据）
        if (this.classes.length === 0) {
          this.classes = await classesP; // 已在并行执行，通常已就绪，几乎无额外等待
          const names: string[] = [];
          for (let i = 0; i < this.classes.length && i < 6; i++) {
            names.push(`${this.classes[i].typeId}:${this.classes[i].typeName}`);
          }
          Logger.info(TAG, `classes filled: ${this.classes.length} 个 [${names.join(', ')}]`);
        } else {
          // videolist 自带 class 时同样要走两级结构恢复（源不吐 type_pid 的平铺表）
          const grouped = ClassTree.inferFlatHierarchy(this.classes);
          if (grouped > 0) {
            Logger.info(TAG, `classes from videolist: flat -> inferred 2-level (${grouped} children)`);
          }
        }
        this.setMovies(vp.list);
        this.page = 1;
        this.pageCount = vp.pageCount;
        this.listLoading = false;
        if (i > 0) {
          Logger.info(TAG, `failover: switched to site ${site.name}`);
        }
        return;
      } catch (e) {
        lastErr = (e as Error).message;
        Logger.error(TAG, `site ${site.name} failed: ${lastErr}`);
      }
    }
    this.listLoading = false;
    this.listError = lastErr;
  }

  async fetchList(reset: boolean): Promise<void> {
    const site = AppState.currentSite;
    if (site === null) {
      this.listError = '没有可用片源';
      return;
    }
    if (this.listLoading) {
      return;
    }
    this.listLoading = true;
    this.listError = '';
    const targetPage = reset ? 1 : this.page + 1;
    try {
      // t 走 curTid 单独传，params 里排除，避免重复
      const params: Record<string, string> = {};
      const keys = Object.keys(this.picked);
      for (let i = 0; i < keys.length; i++) {
        if (keys[i] !== 't' && this.picked[keys[i]].length > 0) {
          params[keys[i]] = this.picked[keys[i]];
        }
      }
      const hasParams = Object.keys(params).length > 0;
      const effTid = this.picked['t'] !== undefined && this.picked['t'].length > 0 ? this.picked['t'] : this.curTid;
      // §3.1 下拉刷新（reset）强制绕过 CMS 响应缓存
      const fresh = reset;
      // 该分类的子类（type_pid 层级）：父类无内容时用于聚合
      const children: TypeClass[] = this.curTid.length > 0
        ? this.classes.filter((c: TypeClass) => c.typePid === this.curTid)
        : [];
      const pkey = `${site.key}:${effTid}`;
      let vp: VideoPage | null = null;
      if (children.length >= 1 && parentEmptyCache.get(pkey) === true) {
        // 已知父类无内容（如 ffzy 的"电影片"）：直接走子类（≥2 时聚合）
        Logger.info(TAG, `parent known empty, children mode: ${this.curTname} x${children.length}`);
        vp = await this.listViaChildren(site, children, targetPage, hasParams ? params : null);
      } else {
        vp = await CmsApi.list(site, effTid, targetPage, hasParams ? params : null, fresh);
        // 兼容降级（一）：筛选参数导致空 → 去掉参数重试
        if (reset && vp.list.length === 0 && hasParams) {
          const onlyT: Record<string, string> = {};
          if (effTid.length > 0) {
            onlyT['t'] = effTid;
          }
          Logger.info(TAG, `empty with filters, fallback: ${this.curTname}`);
          vp = await CmsApi.list(site, effTid, targetPage, Object.keys(onlyT).length > 0 ? onlyT : null, fresh);
        }
        // 兼容降级（二）：父类"薄"（无内容或只有零星几条）→ 子类聚合补齐。
        // 此前只在父类【完全为空】时才聚合，导致父类只返回 1-2 条的源
        //（如百度"电影"）切过去只看得到那 1-2 部，而"推荐"里同类内容其实很多。
        if (vp.list.length < PARENT_THIN_MAX && children.length >= 1) {
          parentEmptyCache.set(pkey, true);
          Logger.info(TAG, `parent thin(${vp.list.length}) -> children mode: ${this.curTname} x${children.length}`);
          const agg = await this.listViaChildren(site, children, targetPage, hasParams ? params : null);
          if (agg.list.length > 0) {
            vp = agg; // 聚合为空则保留父类原结果，避免"想补全反而变空"
          }
        }
      }
      // 一行汇总：分类层级与最终条数（定位「切分类后列表只有 1-2 条」这类问题很有用）
      Logger.info(TAG, `fetchList tid=${this.curTid} classes=${this.classes.length} children=${children.length} -> ${vp.list.length} 条`);
      // 分类纠偏：电影类目下剔除带剧集角标的错标条目（"已完结/更新至第X集"等实为连续剧）
      if (MovieMeta.isMovieCategory(this.curTname)) {
        const kept: Movie[] = [];
        for (let i = 0; i < vp.list.length; i++) {
          if (MovieMeta.isSeriesRemark(vp.list[i].remarks)) {
            Logger.info(TAG, `drop series-like in movie category: ${vp.list[i].name} [${vp.list[i].remarks}]`);
            continue;
          }
          kept.push(vp.list[i]);
        }
        if (kept.length !== vp.list.length) {
          Logger.info(TAG, `movie category corrected: ${vp.list.length} -> ${kept.length}`);
        }
        vp.list = kept;
      }
      if (reset) {
        // 注意：不覆盖 classes——分类表由 loadHome/fetchClasses 管理，
        // videolist 响应通常不带 class，覆盖会导致分类/筛选器整行消失
        this.setMovies(vp.list);
      } else {
        // 翻页去重后只把"新增"部分追加进数据源（LazyForEach 只构建新增条目）
        const existIds = new Set<string>();
        for (let i = 0; i < this.movies.length; i++) {
          existIds.add(`${this.movies[i].siteKey}_${this.movies[i].vodId}`);
        }
        const added: Movie[] = [];
        for (let i = 0; i < vp.list.length; i++) {
          const k = `${vp.list[i].siteKey}_${vp.list[i].vodId}`;
          if (!existIds.has(k)) {
            existIds.add(k);
            added.push(vp.list[i]);
          }
        }
        this.appendMovies(added);
      }
      this.page = targetPage;
      this.pageCount = vp.pageCount;
    } catch (e) {
      const err = e as Error;
      Logger.error(TAG, `fetchList: ${err.message}`);
      if (reset) {
        this.setMovies([]);
      }
      this.listError = err.message;
    } finally {
      this.listLoading = false;
    }
  }

  // 父类无内容时：并发拉取各子分类同一页，轮转交错合并（保持各子类的新旧顺序）
  async listViaChildren(site: Site, children: TypeClass[], page: number,
    params: Record<string, string> | null): Promise<VideoPage> {
    const kids = children.slice(0, 10);
    const tasks: Promise<VideoPage | null>[] = [];
    for (let i = 0; i < kids.length; i++) {
      tasks.push(CmsApi.list(site, kids[i].typeId, page, params).catch(() => null));
    }
    const parts = await Promise.all(tasks);
    const out = new VideoPage();
    let minPageCount = 0;
    const lists: Movie[][] = [];
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (p === null || p.list.length === 0) {
        continue;
      }
      lists.push(p.list);
      if (p.pageCount > 0 && (minPageCount === 0 || p.pageCount < minPageCount)) {
        minPageCount = p.pageCount;
      }
    }
    if (lists.length === 0) {
      out.pageCount = 1;
      return out;
    }
    const seen = new Set<string>();
    let idx = 0;
    while (out.list.length < 60 && idx < 60) {
      let added = false;
      for (let li = 0; li < lists.length; li++) {
        const l = lists[li];
        if (idx < l.length) {
          const item = l[idx];
          const k = `${item.siteKey}_${item.vodId}`;
          if (!seen.has(k)) {
            seen.add(k);
            out.list.push(item);
          }
          added = true;
        }
      }
      if (!added) {
        break;
      }
      idx++;
    }
    out.pageCount = minPageCount > 0 ? minPageCount : 1;
    return out;
  }

  // 下拉刷新：重载当前源当前分类的第一页
  async onPullRefresh(): Promise<void> {
    Logger.info(TAG, `pull refresh: site=${AppState.currentSite?.name ?? 'none'} tid=${this.curTid}`);
    await this.fetchList(true);
    this.refreshing = false;
  }

  async pickSite(idx: number): Promise<void> {
    if (idx < 0 || idx >= this.sites.length) {
      return;
    }
    Haptic.medium();
    this.showSiteSheet = false;
    this.siteIdx = idx;
    AppState.setSite(this.sites[idx].key);
    await this.loadHome(true);
  }

  @Builder
  SiteSheetBuilder() {
    Column() {
      // 标题行：片源列表 + 置底提示 + 关闭
      Row({ space: 8 }) {
        Text('片源列表')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        if (this.sunkSiteCount() > 0) {
          // 精简为「已置底 N」（用户 2026-10-18：原来的长句没必要，只留标签+数字）
          Text(`已置底 ${this.sunkSiteCount()}`)
            .fontSize(10)
            .fontColor('#66FFFFFF')
            .maxLines(1)
            .layoutWeight(1)
        }
        Text('✕')
          .fontSize(14)
          .fontColor('#B3FFFFFF')
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
          .backgroundColor('#1FFFFFFF')
          .borderRadius(15)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
          .accessibilityText('清除')
          .onClick(() => {
            this.showSiteSheet = false;
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 })

      TextInput({ placeholder: '搜索源名称', text: this.siteFilter })
        // ★与片源行**同高**（46）：同样的圆角值在高矮不同的块上观感完全不同
        //   （用户 2026-10-18："选中框圆角和搜索框圆角没有对齐"）。
        .height(46)
        .fontSize(14)
        .backgroundColor('#1FFFFFFF')
        .fontColor('#FFFFFF')
        .placeholderColor('#66FFFFFF')
        .borderRadius(Theme.RADIUS_SM)
        .margin({ left: 16, right: 16, top: 2, bottom: 8 })
        .onChange((v: string) => {
          this.siteFilter = v;
        })

      if (this.sites.length === 0) {
        Column({ space: 10 }) {
          Image($r('app.media.ic_empty'))
            .width(44)
            .height(44)
            .fillColor('#66FFFFFF')
          Text('还没有配置源')
            .fontSize(14)
            .fontColor('#B3FFFFFF')
          Button('去添加源')
            .backgroundColor($r('app.color.tv_primary'))
            .fontColor('#FFFFFF')
            .fontSize(13)
            .borderRadius(18)
            .padding({ left: 18, right: 18 })
            .onClick(() => {
              this.showSiteSheet = false;
              NavStack.pushPage('Settings');
            })
        }
        .width('100%')
        .padding({ top: 60 })
      } else {
      List({ space: 2 }) {
        ForEach(this.filteredSites(), (s: Site, idx: number) => {
          ListItem() {
            Row() {
              Text(`${idx + 1}`)
                .fontSize(11)
                .fontColor('#66FFFFFF')
                // ★序号列（用户 2026-10-18，**已真机截图确认过**）：
                //   截图实测 20 的固定宽在双位数（10/11）上直接顶住源名、缝隙全无。
                //   改为 `constraintSize(minWidth: 22)` + 固定 10 的右间距：
                //   个位数占 22 撑开呼吸，双位数自动变宽，且**两种位数下源名起始位置一致**
                //   （这才是"整齐一列"的关键，靠固定 width 做不到）。
                .constraintSize({ minWidth: 22 })
                .margin({ right: 10 })
                .textAlign(TextAlign.End)
              Column({ space: 2 }) {
                Text(s.name)
                  .fontSize(14)
                  // ★选中源的名字：**亮橙 + 极淡投影**（用户 2026-10-18："橙色字亮度不够，
                  //   有些背景下看不清"）。根因是毛玻璃会透出背后海报，明暗不可控：
                  //   · `#FF8A3D` 相对亮度仅 ~0.30，压在浅色海报上必然发糊 →
                  //     提亮到 `#FFB300`（相对亮度 ~0.55，同色相里最亮的一档）；
                  //   · 再加 1px 深色投影做"描边"，浅背景下把字形从背景里拉出来，
                  //     深背景下几乎不可见（与首页海报文字同一套做法，见 HeroInfo）。
                  .fontColor(AppState.sites.indexOf(s) === this.siteIdx
                    ? '#FFB300'
                    : (this.isSunk(s) ? '#66FFFFFF' : '#FFFFFF'))
                  .textShadow(AppState.sites.indexOf(s) === this.siteIdx
                    ? { radius: 4, color: '#99000000', offsetX: 0, offsetY: 1 }
                    : { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 })
                  .fontWeight(AppState.sites.indexOf(s) === this.siteIdx
                    ? FontWeight.Bold : FontWeight.Normal)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(s.api)
                  .fontSize(10)
                  .fontColor('#66FFFFFF')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              // 源可用性探测结果（状态机：待检测/检测中/可用/无数据/检测失败）
              if (this.siteStatus[s.key] !== undefined) {
                Text(this.siteStatus[s.key])
                  .fontSize(10)
                  .fontColor(this.probeColor(this.siteStatus[s.key]))
                  .maxLines(1)
              }

              // §3.4「疑似源站改版」标记：连续解析失败（HTTP 200 但结构错/空数据），不置底但提醒；
              // 点它一键重检（清计数 + 重新探测）
              if (AppState.siteParseSuspect(s.key)) {
                Text('疑似改版')
                  .fontSize(10)
                  .fontColor('#FBBF24')
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor('#1FFFFFFF')
                  .borderRadius(4)
                  .margin({ left: 6 })
                  .accessibilityText(`重新检测${s.name}`)
                  .onClick(() => {
                    this.recheckSite(s);
                  })
              }

              Text(HomeView.typeLabel(s))
                .fontSize(10)
                .fontColor(s.type === 3 && !s.runnable ? '#66FFFFFF' : '#B3FFFFFF')
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .backgroundColor('#1FFFFFFF')
                .borderRadius(4)
                .margin({ left: 6 })
            }
            .width('100%')
            // ★与搜索框**完全对齐**（用户 2026-10-18："选中框圆角和左右边距都和搜索框不一致"）：
            //   · 左右边距：List 自己 padding 16（= 搜索框 margin 16），行不再叠 margin；
            //   · 圆角：都用 Theme.RADIUS_SM(8)；
            //   · **高度也统一为 46** —— 同样的圆角值落在 53 高的行和 40 高的搜索框上，
            //     观感一个显方、一个显圆，这才是"圆角没对齐"的真实原因。
            .height(46)
            .padding({ left: 12, right: 12 })
            .borderRadius(Theme.RADIUS_SM)
            .backgroundColor(AppState.sites.indexOf(s) === this.siteIdx
              ? '#26FFFFFF' : Color.Transparent)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
            .animation({ duration: 180, curve: Curve.EaseInOut })
            .onClick(() => {
              this.pickSite(AppState.sites.indexOf(s));
            })
          }
        }, (s: Site) => `${s.key}_${this.isSunk(s) ? 'sunk' : 'ok'}`)
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      // ★沉浸式贴底（用户 2026-10-18："整个列表应该直接显示到屏幕最底"）：
      //   这里**不加 safeBottom** —— 列表/背景一路铺到屏幕底缘，滚到底也不提前收边。
      //   代价是最后一项可能被手势导航条压住一点，这是贴底沉浸式的既定取舍（与首页列表同款）。
      .padding({ left: 16, right: 16, bottom: 12 })

      }
    }
    .width('100%')
    .height('100%')
  }


  // 首屏横幅（沉浸式，整页唯一内容）：
  //   · 最底层 = 通栏铺满整屏的横向轮播（左右滑动切换推荐节目；本页不可上下滑动）
  //   · **上方**悬浮菜单/分类条；**下方**显示当前节目信息（随该张海报一起滑动）
  //   · 遮罩：**整页上下都不加罩**（用户 2026-10-16 定稿：顶部虚化/遮罩全部去掉，菜单靠毛玻璃托底）；
  //     只保留信息层自带的底部渐变压字衬底（HeroInfo）。
  @Builder
  HeroCarousel() {
    Stack({ alignContent: Alignment.TopStart }) {
      Swiper(this.heroCtrl) {
        ForEach(this.heroMovies, (m: Movie) => {
          this.HeroSlide(m, `${m.siteKey}_${m.vodId}`)
        },
        // ★key 必须绑定**实际使用的封面地址**（2026-11-07）：
        //   ArkUI 的 ForEach 在 key 不变时只复用节点、**不再执行条目构建器**，
        //   于是 `heroPic()` 不会重新求值 —— 后台补齐高清后写进 heroCover，
        //   画面却仍停在 270 宽的低清，必须滑走再滑回才会变（用户报障）。
        //   把地址拼进 key：封面一换 key 就变 → 只重建这一屏 → 当场换成高清。
        (m: Movie) => `${m.siteKey}_${m.vodId}_${this.heroPic(m, `${m.siteKey}_${m.vodId}`)}_hero`)
      }
      .width('100%')
      .height('100%')
      .autoPlay(true)
      .interval(10000) // 每张停留 10s（用户 2026-10-16 第二次定稿：5s → 10s）
      .loop(true)
      // 滑动进行中就跟随更新信息层：**以 Swiper 自己判定的当前页（selectedIndex）为准**。
      // ★不要自己按"进度过半"去猜目标页——快速划动/来回拖时目标会反复变，
      //   信息就会多次跳变（用户反馈）。selectedIndex 由 Swiper 内部判定，天然单调、不抖。
      .onContentDidScroll((selectedIndex: number, index: number, position: number, mainAxisLength: number) => {
        // ★指示器"中间态"（用户 2026-11-07）：把「当前显示页 + 已滑出的比例」折算成一个**连续**的
        //   活动位置 heroScrollA，长胶囊就会随手指在两点之间平滑移动 / 伸缩，而不是翻页后才跳变。
        //   `position` 是当前页已滑出的比例（0~1，无方向）；方向由 index 与 selectedIndex 的先后决定。
        const p: number = position > 1 ? 1 : (position < 0 ? 0 : position);
        let a: number = selectedIndex;
        if (index < selectedIndex) {
          a = index + p;        // 正在向前一张滑（index 是被拖走的那张）
        } else if (index > selectedIndex) {
          a = index - p;        // 正在向后一张滑
        }
        if (a >= 0 && a <= this.heroMovies.length - 1 && Math.abs(a - this.heroScrollA) >= 0.02) {
          this.heroScrollA = a;
        }
        if (selectedIndex >= 0 && selectedIndex < this.heroMovies.length
          && this.heroIndex !== selectedIndex) {
          this.heroIndex = selectedIndex;
          this.ensureHeroInfo(selectedIndex); // 顺带补齐它的豆瓣数据
        }
      })
      // ★indicator(false)：Swiper 缺省就显示内置圆点；此处关掉，改用信息层内的**自绘圆点行**
      //   （内置指示器落点不受控，且被固定的信息渐变层压在下面；不显式关掉会出现"两个指示器"）
      .indicator(false)
      .displayArrow(false)
      .onChange((idx: number) => {
        this.heroIndex = idx;
        this.heroScrollA = idx;   // 落位：中间态收尾对齐到整页，避免残留下小数
        // 划过即补：当前这张立刻补；同时预取左右邻位（下一篇滑动更顺）
        this.ensureHeroInfo(idx);
        this.ensureHeroInfo(idx + 1);
        this.ensureHeroInfo(idx - 1);
        // 封面同理，但**插队**：用户正在看这张，优先给它补高清
        this.enqueueVisibleCovers(true);
      })

      // ★上方**无任何遮罩/虚化**（用户 2026-10-16 二次确认：顶部盖在海报上的遮罩不需要）；
      //   下方信息层的衬底保留（见 HeroInfo 的渐变）。

      // 底部信息层（**固定**）：海报滑动时此层只更新文字内容，不随海报滑走
      Column() {
        this.HeroInfo()
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.End)
      .hitTestBehavior(HitTestMode.None)

      // TV 焦点环（浮层绘制，不占布局；通栏所以无圆角；纯装饰不参与读屏）
      if (this.heroFocused) {
        Column()
          .width('100%')
          .height('100%')
          .border({ width: 2, color: $r('app.color.tv_primary') })
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
    }
    .width('100%')
    .height('100%')
    // 入场过渡：加载完成/切源后首屏淡入 + 轻微缩放收拢（骨架屏同帧淡出）
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 1.03, y: 1.03 }))
      .animation({ duration: 480, curve: Curve.Friction }))
    .focusable(true)
    .onFocus(() => {
      this.heroFocused = true;
    })
    .onBlur(() => {
      this.heroFocused = false;
    })
    .onKeyEvent((e: KeyEvent) => {
      if (e.type === KeyType.Down
        && (e.keyCode === KeyCode.KEYCODE_ENTER
          || e.keyCode === KeyCode.KEYCODE_DPAD_CENTER
          || e.keyCode === KeyCode.KEYCODE_NUMPAD_ENTER)) {
        this.openCurHero();
        return true;
      }
      return false;
    })
    .accessibilityGroup(true)
    .accessibilityText(this.heroAnnounceCur())
    // 从详情页返回（本页重新可见）时：豆瓣数据可能已在详情页补齐 → 立刻从缓存刷新当前与邻位，
    // 避免"详情里有简介、回首页却没有"（ensureHeroInfo 先读缓存，命中即零网络）
    .onVisibleAreaChange([0.0, 0.6], (isVisible: boolean, ratio: number) => {
      if (isVisible) {
        this.ensureHeroInfo(this.heroIndex);
        this.ensureHeroInfo(this.heroIndex + 1);
        this.ensureHeroInfo(this.heroIndex - 1);
        // 从详情页返回也补一点预算（用户可能刚在详情页拿到了豆瓣大图）
        this.seedHeroCovers();
        this.refillCoverBudget();
        this.enqueueVisibleCovers(true);
      }
    })
  }

  // 单张海报（铺满整屏）：★顶部**不再有任何虚化/遮罩**（用户 2026-10-16 定稿：悬浮菜单
  //   已改毛玻璃托底，海报应全清晰）；底部压字衬底在固定的 HeroInfo 层里（那层保留）。
  // ★横屏海报适配：Cover 把 16:9 横图放大到竖屏 = 巨幅裁切 + 严重发虚；
  //   检测到横屏（加载完成回调上报原始尺寸）后改为"同图模糊铺底 + Contain 完整呈现"。
  // ★整张即详情入口：带**距离阈值**的 TapGesture（onClick 对拖动不敏感，会把滑动误判成点击）。
  /**
   * 首帧预登记：若该 URL 的尺寸已持久化，直接按它定档（免 Contaion→精确盒子的跳变）。
   * 在 HeroSlide 里逐帧调用成本极低（命中 map 即返回），且首次命中后会写入 @State。
   */
  private prefillHeroSize(url: string): void {
    if (url.length === 0 || this.heroFillDims.get(url) !== undefined) {
      return;
    }
    const cached = AppState.getImageBox(url);
    if (cached.length === 0) {
      return;
    }
    const parts = cached.split('x');
    if (parts.length !== 2) {
      return;
    }
    const w = Number(parts[0]);
    const h = Number(parts[1]);
    if (!(w > 0 && h > 0)) {
      return;
    }
    this.noteHeroSize(url, w, h);
  }

  @Builder
  HeroSlide(m: Movie, hkey: string) {
    Stack() {
      if (this.isHeroFill(this.heroPic(m, hkey))) {
        // 比例与屏幕不符 → **不裁切**：同图模糊铺底 + 原图完整呈现（用户 2026-10-16 方案）
        // ★外层 Top 对齐只为"顶部遮罩"定位；海报本体在内层 Stack 里**纵向居中**（用户 2026-10-16 二次定稿：
        //   太扁的海报若顶对齐，下方会空出一大片；居中后上下均分，再由上下两道遮罩把留白吃掉）
        Stack({ alignContent: Alignment.Top }) {
          Stack({ alignContent: Alignment.Center }) {
          // 铺底：整屏模糊（空档处就是海报自身的"临近色"）
          Stack() {
            PosterImage({
              url: this.heroPic(m, hkey),
              radius: 0,
              fullscreen: true,
              reportLowRes: true,
              alts: this.heroAlts(m),
              onLowRes: (u: string): void => {
                this.onHeroLowRes(u);
              }
            })
              .width('100%')
              .height('100%')
          }
          .width('100%')
          .height('100%')
          .blur(45)          // 45 比 60 更能看出"同一张图的延伸"，过渡更自然且省 GPU
          .opacity(0.6)

          // 前景：精确盒子（盒边 == 海报边），顶对齐（留白全落下方，由信息遮罩吸收）
          if (this.heroFillBox(this.heroPic(m, hkey)).length === 2) {
            if (this.heroBand(this.heroPic(m, hkey)) === 'sides') {
              // C 档（细长竖图）：左右边各做一层渐隐虚化（ArkUI 一个组件只能一个方向 → 嵌套两层），
              // 内层保留底边虚化
              Stack() {
                Stack() {
                  PosterImage({
                    url: this.heroPic(m, hkey),
                    radius: 0,
                          fullscreen: true,
                    clearBg: true,
                    reportLowRes: true,
                    alts: this.heroAlts(m),
                    onLowRes: (u: string): void => {
                      this.onHeroLowRes(u);
                    }
                  })
                    .width('100%')
                    .height('100%')
                    .linearGradientBlur(20, {
                      fractionStops: [[0, 0], [0, 0.9], [1, 1.0]],
                      direction: GradientDirection.Top // 底边渐隐
                    })
                }
                .width(this.heroFillBox(this.heroPic(m, hkey))[0])
                .height(this.heroFillBox(this.heroPic(m, hkey))[1])
                .linearGradientBlur(24, {
                  fractionStops: [[0, 0], [1, 0.1]],
                  direction: GradientDirection.Right // 左边渐隐（0→10%）
                })
              }
              .width(this.heroFillBox(this.heroPic(m, hkey))[0])
              .height(this.heroFillBox(this.heroPic(m, hkey))[1])
              .linearGradientBlur(24, {
                fractionStops: [[0, 1.0], [1, 0.9]],
                direction: GradientDirection.Left // 右边渐隐（90%→100%）
              })
            } else {
              // B/D 档（竖版标准 / 方图 / 宽图）：只做底边渐隐
              PosterImage({
                url: this.heroPic(m, hkey),
                radius: 0,
                  fullscreen: true,
                clearBg: true,
                reportLowRes: true,
                alts: this.heroAlts(m),
                onLowRes: (u: string): void => {
                  this.onHeroLowRes(u);
                }
              })
                .width(this.heroFillBox(this.heroPic(m, hkey))[0])
                .height(this.heroFillBox(this.heroPic(m, hkey))[1])
                .linearGradientBlur(22, {
                  fractionStops: [[0, 0], [0, 0.88], [1, 1.0]],
                  direction: GradientDirection.Top
                })
            }
          } else {
            // 尺寸未知（首帧且无缓存）：Contain 兜底，下一帧拿到尺寸即切精确盒子
            // ★这里必须上报尺寸：fill 档的"学会尺寸"就靠它（B/C/D 档的图片一律先走这一支）
            PosterImage({
              url: this.heroPic(m, hkey),
              radius: 0,
              fullscreen: true,
              fit: ImageFit.Contain,
              clearBg: true,
              reportLowRes: true,
              alts: this.heroAlts(m),
              onLowRes: (u: string): void => {
                this.onHeroLowRes(u);
              },
              onLoadedSize: (u: string, w: number, h: number): void => {
                // ★必须异步落地：加载回调可能落在渲染帧里，同步写 @State 会触发
                //   "State variable has changed during render! Application error!"（真机实测）
                setTimeout(() => {
                  this.noteHeroSize(u, w, h);
                }, 0);
              }
            })
              .width('100%')
              .height('100%')
          }
          }
          .width('100%')
          .height('100%')

          // ★动态上下遮罩（用户 2026-10-16 定稿）：长度与起点深度**跟随当前海报的纵向残余空间**
          //   （见 heroScrimGeom）：越空越长、越深；且始终咬进海报边缘 ≥60vp，接缝必落在渐变内。
          if (this.heroBand(this.heroPic(m, hkey)) !== 'sides'
            && this.heroScrimGeom(this.heroPic(m, hkey)).length === 4) {
            // 顶部
            Column() {
              Column()
                .width('100%')
                .height(this.heroScrimGeom(this.heroPic(m, hkey))[0])
                .linearGradient({
                  angle: 180,
                  // ★8 段 smootherstep 采样（旧版 5 段折线的拐点在 32%/64%/86%，看得出层次）
                  colors: this.heroTopScrimColors(this.heroScrimGeom(this.heroPic(m, hkey))[1])
                })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Start)
            .hitTestBehavior(HitTestMode.None)

            // 底部（信息层的衬底，比顶部再长一点：信息自身也需要压字）
            Column() {
              Column()
                .width('100%')
                .height(this.heroScrimGeom(this.heroPic(m, hkey))[2])
                .linearGradient({
                  angle: 0,
                  colors: [
                    [this.scrimColor(this.heroScrimGeom(this.heroPic(m, hkey))[3]), 0.0],
                    [this.scrimColor(this.heroScrimGeom(this.heroPic(m, hkey))[3] * 0.68), 0.38],
                    [this.scrimColor(this.heroScrimGeom(this.heroPic(m, hkey))[3] * 0.26), 0.72],
                    ['#00000000', 1.0]
                  ]
                })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.End)
            .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .height('100%')
      } else {
        // A 档（比例接近屏幕）：原样 Cover 铺满，不加模糊层
        PosterImage({
          url: this.heroPic(m, hkey),
          radius: 0,
          fullscreen: true,
          reportLowRes: true,
          alts: this.heroAlts(m),
          onLowRes: (u: string): void => {
            this.onHeroLowRes(u);
          },
          onLoadedSize: (u: string, w: number, h: number): void => {
            // ★同上：异步落地，避免在渲染帧里改 @State
            setTimeout(() => {
              this.noteHeroSize(u, w, h);
            }, 0);
          }
        })
          .width('100%')
          .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .gesture(TapGesture({ count: 1, distanceThreshold: 12 }).onAction(() => {
      this.openDetail(m);
    }))
    .accessibilityLevel('no')
  }

  // 备选海报（其它源的同一部剧）：返回**同一数组实例**（每次 build 新建数组会被判为 @Prop 变化）
  private heroAlts(m: Movie): string[] {
    const k = `${m.siteKey}_${m.vodId}`;
    let a = this.heroAltsCache.get(k);
    if (a === undefined) {
      a = m.pic.length > 0 ? [m.pic] : [];
      this.heroAltsCache.set(k, a);
    }
    return a;
  }

  /**
   * **动态遮罩**：上下遮罩的"长度"与"起点深度"由当前海报的**纵向残余空间**决定（用户 2026-10-16 设计）。
   *
   * 规则（居中呈现后，上下各一份残余 gap = (屏高 − 盒高) / 2）：
   *   · 长度：`遮罩高 = gap + 咬合`——越空越长，且**始终咬进海报边缘**，这样留白与海报的
   *     接缝一定落在渐变内部，不会露硬边。
   *   · 深度：起点不透明度随 gap 增长——残余越大越黑（大片模糊区本身更亮更"花"，需要更深起点压住）。
   *   · gap ≈ 0（海报几乎铺满，A/B 边界情形）→ 遮罩退化为一条薄边，不影响观感。
   *   · ★上下不对称（2026-10-16 用户反馈"上遮罩效果不好，加强深度与延伸距离"）：顶部要压住
   *     状态栏/头部按钮所在的那片区域，且留白接缝在视觉上半部更扎眼，所以顶部**比底部更暗更长**：
   *       顶部 咬合 = min(clamp(gap × 1.15, 140, 360), 海报高 × 0.30)，封顶屏高 62%，起点 α = clamp(0.80 + gap/600, 0.80, 0.97)；
   *       底部 咬合 = clamp(gap × 0.6, 60, 220)，封顶屏高 60%，起点 α = clamp(0.62 + gap/900, 0.62, 0.94)。
   * 返回 [顶高, 顶起始alpha, 底高, 底起始alpha]；尺寸未知时返回空数组（不加遮罩）。
   */
  private heroScrimGeom(url: string): number[] {
    const box = this.heroFillBox(url);
    const sh = Math.max(this.winHeight, 1);
    if (box.length !== 2) {
      return [];
    }
    const gap = Math.max((sh - box[1]) / 2, 0);
    // 底部（信息层衬底）
    const bite = Math.min(Math.max(gap * 0.6, 60), 220);
    const botH = Math.min(gap + bite * 1.5, sh * 0.6);
    const botAlpha = Math.min(0.62 + gap / 900, 0.94);
    // 顶部（头部按钮/状态栏区）：咬合更大、起点更暗
    // ★但咬进海报的部分最多到海报高的 30%（宽海报 gap 很大时，咬合若只看 gap 会把海报本体吃掉）
    const topBite = Math.min(Math.min(Math.max(gap * 1.15, 140), 360), box[1] * 0.30);
    const topH = Math.min(gap + topBite, sh * 0.62);
    const topAlpha = Math.min(0.80 + gap / 600, 0.97);
    return [topH, topAlpha, botH, botAlpha];
  }

  // 起始色（#AARRGGBB）：把 alpha 拼进颜色串，ArkUI 支持运行时拼色
  private scrimColor(alpha: number): string {
    const a = Math.max(0, Math.min(255, Math.round(alpha * 255)));
    const hx = a < 16 ? `0${a.toString(16)}` : a.toString(16);
    return `#${hx}000000`;
  }

  /**
   * Hero 顶部遮罩的 alpha 系数：0~12% 维持满值，之后 smootherstep 收尾到 0。
   * ★旧版是 5 段折线（拐点 32% / 64% / 86%），相邻段斜率差最多约 1.5 倍，`linearGradient`
   *   只做线性插值，放大后能看出横向的层次/台阶。改成单条解析曲线采样：两端导数为 0，
   *   采样点加密到 8 个后，折角在视觉上消失。
   */
  private veilFade(u: number): number {
    const hold: number = 0.12;
    const t: number = u <= hold ? 0 : (u - hold) / (1 - hold);
    const c: number = t < 0 ? 0 : (t > 1 ? 1 : t);
    return 1 - (6 * c * c * c * c * c - 15 * c * c * c * c + 10 * c * c * c);
  }

  /** Hero 顶部遮罩的颜色串（alpha 现算，不需要新增主题色） */
  private heroTopScrimColors(alpha: number): Array<[ResourceColor, number]> {
    return [
      [this.scrimColor(alpha * this.veilFade(0.0)), 0.0],
      [this.scrimColor(alpha * this.veilFade(0.12)), 0.12],
      [this.scrimColor(alpha * this.veilFade(0.25)), 0.25],
      [this.scrimColor(alpha * this.veilFade(0.40)), 0.40],
      [this.scrimColor(alpha * this.veilFade(0.55)), 0.55],
      [this.scrimColor(alpha * this.veilFade(0.70)), 0.70],
      [this.scrimColor(alpha * this.veilFade(0.85)), 0.85],
      ['#00000000', 1.0]
    ];
  }

  /**
   * "完整呈现"的精确盒子（宽, 高）：
   *   基准 = 等比缩放到屏幕内最大（Contain）；
   *   C 档（细长竖图）额外加**宽度下限 62%**（否则细成一根条），越界则回退"高度铺满"。
   * 取不到尺寸返回空数组 → HeroSlide 走 Contain 兜底（下一帧即切到精确盒子）。
   */
  private heroFillBox(url: string): number[] {
    const d = this.heroFillDims.get(url);
    if (d === undefined) {
      return [];
    }
    const parts = d.split('x');
    if (parts.length !== 2) {
      return [];
    }
    const iw = Number(parts[0]);
    const ih = Number(parts[1]);
    if (!(iw > 0 && ih > 0)) {
      return [];
    }
    const sw = Math.max(this.winWidth, 1);
    const sh = Math.max(this.winHeight, 1);
    const r = iw / ih;
    let w = iw * Math.min(sw / iw, sh / ih); // Contain 宽
    if (this.heroFillBand.get(url) === 'sides') {
      const floor = sw * 0.62;
      if (w < floor) {
        w = Math.min(floor, sh * r); // 抬高到宽度下限；若高度会超屏，则退为"高度铺满"
      }
    }
    return [w, w / r];
  }

  // 该地址是否已知"比例与屏幕不符"（HeroSlide 据此选"完整呈现"铺法）
  private isHeroFill(url: string): boolean {
    return url.length > 0 && this.heroFillBand.get(url) !== undefined;
  }

  private heroBand(url: string): string {
    const b = this.heroFillBand.get(url);
    return b === undefined ? '' : b;
  }

  /**
   * **四档适配**（用户 2026-10-16 定稿方案）——设 S=屏幕比、r=海报比：
   *   A 近屏比例：|r−S|/S < 5%          → Cover 铺满（不加模糊层，最省且几乎看不出裁切）
   *   B 竖版标准：0.58 ≤ r ≤ 0.85       → 完整呈现 + 顶对齐 + **底边渐隐**（留白由信息遮罩吸收）
   *   C 细长竖图：r < 0.58             → 完整呈现 + **左右边渐隐**（宽度下限 62%，避免细成一根条）
   *   D 方/宽图：r > 0.85              → 完整呈现 + **底边渐隐**（下方大片模糊区承载节目信息）
   * 判定即落库（尺寸写 prefs 的 `imgbox_v1|` LRU），同一张图第二次出现首帧就是精确盒子，不再跳。
   */
  private noteHeroSize(url: string, w: number, h: number): void {
    if (url.length === 0 || w <= 0 || h <= 0) {
      return;
    }
    const dims = `${w}x${h}`;
    // ★幂等判据改成「尺寸是否真的变了」（2026-11-07）：
    //   旧写法是「只要有记录就 return」，而 promoteHero 会把低清图的尺寸继承给高清 URL，
    //   于是高清图真正加载完也永远登记不上真实像素。比例一旦不同（竖版 vs 横版），
    //   铺法档位与精确盒子就全错。改成按值比较：同尺寸重复上报仍是空操作，不会反复重渲染。
    if (this.heroFillDims.get(url) === dims) {
      return;
    }
    const screenAspect = this.winWidth / Math.max(this.winHeight, 1);
    const posterAspect = w / h;
    const diff = Math.abs(posterAspect - screenAspect) / Math.max(screenAspect, 0.0001);
    const dm = new Map(this.heroFillDims);
    dm.set(url, dims);
    this.heroFillDims = dm;
    // 尺寸落盘：下次同图首帧即可用精确盒子（失败静默）
    AppState.putImageBox(url, w, h);
    // A 档（接近屏幕比例）= 不加渐隐层；其余按竖版/细长/方宽分档
    const band = diff < 0.05 ? '' : (posterAspect < 0.58 ? 'sides' : 'bottom');
    if (band !== (this.heroFillBand.get(url) ?? '')) {
      const bm = new Map(this.heroFillBand);
      if (band.length === 0) {
        bm.delete(url);
      } else {
        bm.set(url, band);
      }
      this.heroFillBand = bm;
    }
    if (band.length > 0) {
      Logger.info(TAG,
        `hero probe: fill[${band}] ${dims} (r=${posterAspect.toFixed(2)} vs S=${screenAspect.toFixed(2)}) -> ${url}`);
    }
  }

  /**
   * 指示点宽度：活动位置附近的点被拉长（未命中=5，正中=16）。
   * ★相邻两点的宽度之和恒为 21vp（含 space 5），滑动过程中整排总宽不变 → 居中不抖、不挤动其它点。
   */
  private heroDotW(i: number): number {
    const d: number = Math.abs(this.heroScrollA - i);
    return d >= 1 ? 5 : 5 + 11 * (1 - d);
  }

  /** 指示点主色占比（0=灰点，1=主色）：跨页时在两点之间连续过渡，形成"颜色也跟着走"的中间态 */
  private heroDotOn(i: number): number {
    const d: number = Math.abs(this.heroScrollA - i);
    return d >= 1 ? 0 : 1 - d;
  }

  // 当前节目信息层（**固定在底部、不随海报滑动**）：海报滑动时只更新这里的文字
  // （类型/年份/片名/简介/指示器均由 heroCur*/heroIndex 直读 @State 动态刷新）。
  // 指示器居中、偏下（信息层最后一行）。整层 hitTestBehavior(None)：点击/滑动穿透给海报本体。
  @Builder
  HeroInfo() {
    Column({ space: 7 }) {
      // 元信息行：类型（胶囊）/ 年份 · 国家。
      // ★评分**不在这里**——已按用户要求移到片名之后（见下方 Span）。
      Row({ space: 8 }) {
        if (this.heroCurType().length > 0) {
          Text(this.heroCurType())
            .fontSize(11)
            .fontColor('#FFFFFF')
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .backgroundColor('rgba(255,255,255,0.18)')
            .borderRadius(4)
        }
        if (this.heroCurMeta().length > 0) {
          Text(this.heroCurMeta())
            .fontSize(11)
            .fontColor('rgba(255,255,255,0.92)')
        }
      }

      // 片名 + 评分：**同一段文本流**（Span 同行内排版）——
      //   · 用户要求"评分显示在节目名称后面"：评分紧跟片名末字之后，黄色星标 + 分数；
      //   · 用户要求"考虑名称超一行"：最多 2 行；名称换行时评分自然跟到末字之后，
      //     不会像"Row 里放两段"那样被挤到行尾或错位（这也是不用 Row 的原因）。
      Text() {
        Span(this.heroCurName())
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        // 无评分时给空串：Text 内保持结构恒定（条件插 Span 在部分版本受限）
        Span(this.heroCurRating() > 0 ? `  ★ ${this.heroCurRating().toFixed(1)}` : '')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFD24A')
      }
      .maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .width('100%')

      // 简介：**固定 4 行高度**（即使暂无数据/内容较短也占位）——
      // 信息块高度恒定，滑动切换与数据到达时都不会回流跳动（"立刻就地显示"的关键）
      Text(this.heroCurIntro())
        .fontSize(13)
        .fontColor('rgba(255,255,255,0.85)')
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .lineHeight(19)
        .width('100%')
        .height(76)

      // 轮播指示器：**居中、偏下**。选中项=主色长胶囊，且随海报滑动**跟手变形**
      //   （用户 2026-11-07 定稿：要有中间态，随滑动状态实时变化，不是翻页后才跳一下）。
      //   · 宽度：按"活动位置"到该点的距离线性插值（相邻两点宽度之和恒为 21vp → 整排居中不抖）
      //   · 颜色：底层灰点 + 上层主色（opacity=活跃度），跨页时两点之间连续过渡
      Row({ space: 5 }) {
        ForEach(this.heroMovies, (hm: Movie, i: number) => {
          Stack() {
            Row()
              .width(this.heroDotW(i))
              .height(5)
              .borderRadius(2.5)
              .backgroundColor('rgba(255,255,255,0.45)')
            Row()
              .width(this.heroDotW(i))
              .height(5)
              .borderRadius(2.5)
              .backgroundColor($r('app.color.tv_primary'))
              .opacity(this.heroDotOn(i))
          }
          .width(this.heroDotW(i))
          .height(5)
        }, (hm: Movie, i: number) => `dot_${hm.siteKey}_${hm.vodId}_${i}`)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ top: 10 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .linearGradient({
      angle: 180,
      // ★再加深 + 拉长过渡（用户 2026-10-16）：起点从更深的黑起、整段过渡更长——
      //   海报居中后下方留白更多，需要更长的渐变把"留白 → 信息"之间的割裂吃掉。
      colors: [['#00000000', 0.0], ['#59000000', 0.14], ['#A6000000', 0.38], ['#E0000000', 0.66], ['#FF000000', 1.0]]
    })
    .padding({ left: 16, right: 16, top: 96, bottom: 14 + this.safeBottom })
    .hitTestBehavior(HitTestMode.None)
  }




  // 骨架条（圆角占位条）；h 同时决定圆角半径
  @Builder
  SkeletonBar(w: Length, h: number) {
    Row()
      .width(w)
      .height(h)
      .borderRadius(h / 2)
      .backgroundColor('#33FFFFFF')
  }

  // 首屏骨架屏：与真实首屏**同一套布局**（底部信息条 + 居中指示器占位），
  // 深色媒体基调（固定色，不跟主题——保证悬浮菜单的白色文字可读），整层缓慢呼吸。
  // 加载完成时淡出，由 HeroCarousel 的淡入 + 轻微缩放接上。
  @Builder
  HeroSkeleton() {
    Stack({ alignContent: Alignment.BottomStart }) {
      // 背景：深色渐变（媒体占位基调）
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({
          angle: 160,
          colors: [['#FF1E1E27', 0.0], ['#FF12121A', 0.5], ['#FF0B0B11', 1.0]]
        })

      // 信息占位：类型/年份 → 片名 → 4 行简介 → 指示器（位置与真实信息层一一对应）
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          this.SkeletonBar(48, 16)
          this.SkeletonBar(34, 16)
        }
        this.SkeletonBar('58%', 26)
        this.SkeletonBar('100%', 12)
        this.SkeletonBar('96%', 12)
        this.SkeletonBar('90%', 12)
        this.SkeletonBar('55%', 12)
        Row({ space: 5 }) {
          ForEach([0, 1, 2, 3, 4], (i: number) => {
            Row()
              .width(i === 0 ? 16 : 5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor('#33FFFFFF')
          }, (i: number) => `sk_dot_${i}`)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ top: 10 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, bottom: 14 + this.safeBottom })
      // 占位条缓慢呼吸（背景保持稳定渐变，只有"内容占位"在呼吸，观感更接近标准骨架屏）
      .opacity(this.skelPulse ? 0.62 : 1)
      .animation({
        duration: 1500,
        curve: Curve.EaseInOut,
        iterations: this.skelPulse ? -1 : 1,
        playMode: PlayMode.Alternate
      })
    }
    .width('100%')
    .height('100%')
    .onAppear(() => {
      // 触发一次状态变化让呼吸动画跑起来（iterations:-1 之后自循环）
      this.skelPulse = false;
      setTimeout(() => {
        this.skelPulse = true;
      }, 60);
    })
    .transition(TransitionEffect.OPACITY.animation({ duration: 320, curve: Curve.Friction }))
  }

  // 顶栏 + 分类条：流内（启动/空/错状态）与悬浮（沉浸式首屏）共用同一份实现。
  // 沉浸式下文字/图标改用固定浅色（海报上方是暗色面纱，主题色在浅色主题下看不清）。
  // 分类条**不含「推荐」chip**：默认态即推荐；再点已选中的分类 = 取消筛选回到默认。
  @Builder
  HeaderStack() {
    Column() {
      // 顶栏
      Row({ space: 6 }) {
        Text('RR影视')
          .fontSize(21)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.tv_primary'))
          // ★不加文字投影（用户 2026-11-07 定稿："去除顶部 APP 名称、类型名称下方的文字阴影"）。
          //   页头已有毛玻璃/底色渐变做底，投影只会让标题显脏、发虚。

        // ★片源切换：**纯图标**圆底按钮（用户 2026-11-05 定稿："和右边的搜索按钮类似，不要展示名称"）。
        //   与搜索/我的两颗按钮**完全同规格**：38×38 / 圆角 19 / 20×20 图标 / tv_glass_thin + 1px 描边。
        //   ★不用 Button：Button 的默认主题色底必须靠 `backgroundColor(Transparent)` 压掉，
        //     而 backgroundColor 与 backgroundBlurStyle 会互相干扰（材质被压没）→ 改用 Row 自绘。
        //   ★Emby 源（type4）时不显示：它是一台服务器、源列表里只有它自己，无源可切（用户 2026-10-17 定稿）
        if (!this.embyActive()) {
          Row() {
            Image($r('app.media.ic_switch_source'))
              .width(20)
              .height(20)
              .fillColor($r('app.color.tv_glass_txt'))
          }
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.tv_glass_thin'))
          .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
          .border({ width: 1, color: $r('app.color.tv_glass_line') })
          .borderRadius(19)
          .width(38)
          .height(38)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
          .accessibilityText(`切换片源，当前 ${this.siteName()}`)
          .onClick(() => {
            this.showSiteSheet = true;
            this.probeSites(); // 展开即开始检测各源可用性
          })
        }

        Blank()

        // ★图标按钮：磨砂毛玻璃圆底（不用 Button，避免默认底色压掉材质）
        Row() {
          Image($r('app.media.ic_search'))
            .width(20)
            .height(20)
            .fillColor($r('app.color.tv_glass_txt'))
        }
        .justifyContent(FlexAlign.Center)
        // 半透明深色玻璃底（毛玻璃材质在本布局取不到 backdrop，用等效可见的半透明底 + 白字保证清晰）
        .backgroundColor($r('app.color.tv_glass_thin'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
        .border({ width: 1, color: $r('app.color.tv_glass_line') })
        .borderRadius(19)
        .width(38)
        .height(38)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText('搜索')
        .onClick(() => {
          NavStack.pushPage('Search');
        })

        // ★图标按钮：磨砂毛玻璃圆底（同上）
        Row() {
          Image($r('app.media.ic_tab_mine_off'))
            .width(20)
            .height(20)
            .fillColor($r('app.color.tv_glass_txt'))
        }
        .justifyContent(FlexAlign.Center)
        // 半透明深色玻璃底（毛玻璃材质在本布局取不到 backdrop，用等效可见的半透明底 + 白字保证清晰）
        .backgroundColor($r('app.color.tv_glass_thin'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
        .border({ width: 1, color: $r('app.color.tv_glass_line') })
        .borderRadius(19)
        .width(38)
        .height(38)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText('我的')
        .onClick(() => {
          NavStack.pushPage('Mine');
        })
      }
      .width('100%')
      .height(46)
      // ★左右留白对称（用户 2026-11-07："RR影视 距左边界与'我的'按钮距右边界不一致，右边太小"）：
      //   原来 right=6 导致右侧图标贴边；统一 14，与下方筛选钮的 margin({right:14}) 也对齐。
      .padding({ left: 14, right: 14 })

      // 分类：按源动态适配（源 class 的顶级分类；无层级源平铺全部）
      if (this.topLevelClasses().length > 0) {
        Row({ space: 8 }) {
          Scroll(this.classScroller) {
            Row({ space: 8 }) {
              // 首个 chip = 「首页」：回到默认推荐（横幅展示当前源推荐流）
              Text('首页')
                .fontSize(13)
                .fontColor(this.chipTextColor(this.topTab === ''))
                // ★chip 文字不加投影（用户 2026-11-07 定稿）。可读性由玻璃底 + 1px 描边保证。
                .height(30)
                .padding({ left: 12, right: 12 })
                .backgroundColor(this.chipBgColor(this.topTab === ''))
                // 材质同样只在未选中（玻璃底）时叠：选中=纯主色，与筛选面板的选中胶囊完全同色
                .backgroundBlurStyle(this.topTab === '' ? BlurStyle.NONE : BlurStyle.COMPONENT_THICK,
                  { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
                // 极淡轮廓：亮海报上界定边缘（暗海报上几乎不可见），不改底色透明度
                .border({ width: 1, color: $r('app.color.tv_glass_line') })
                .borderRadius(15)
                .id('chip_home')
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                .onClick(() => {
                  if (this.topTab !== '') {
                    this.loadHome(true); // 从分类回到默认推荐
                  }
                  this.scrollChipTo('chip_home');
                })
              ForEach(this.topLevelClasses(), (c: TypeClass) => {
                Text(c.typeName)
                  .fontSize(13)
                  .fontColor(this.chipTextColor(this.topTab === c.typeId))
                  // ★chip 文字不加投影（同「首页」chip，用户 2026-11-07 定稿）
                  .height(30)
                  .padding({ left: 12, right: 12 })
                  // 未选中：半透明玻璃底；选中：主色实底（配色见 chipBgColor）
                  .backgroundColor(this.chipBgColor(this.topTab === c.typeId))
                  // 材质同样只在未选中（玻璃底）时叠：选中=纯主色，与筛选面板的选中胶囊完全同色
                  .backgroundBlurStyle(this.topTab === c.typeId ? BlurStyle.NONE : BlurStyle.COMPONENT_THICK,
                    { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
                  .border({ width: 1, color: $r('app.color.tv_glass_line') })
                  .borderRadius(15)
                  .id('chip_' + c.typeId)
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                  .onClick(() => {
                    this.pickTopClass(c); // 单次点击即切换（回到首页请点「首页」chip）
                    this.scrollChipTo('chip_' + c.typeId);
                  })
              }, (c: TypeClass) => c.typeId)
            }
            .padding({ left: 14, right: 8 })
            .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          // ★超量滑动（用户 2026-11-07）：分类条滑到头继续拖时有回弹，手感不再"撞墙"
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          // ★右端淡出（用户 2026-11-07）：分类条不进滚动区、钉在右侧，最后一颗 chip 滑到头会
          //   与它硬贴甚至被压住。给滚动容器加 fading edge，chip 临近边界时渐隐 → 与筛选钮自然叠化。
          .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(24) })
          .id('classScrollArea')
          .layoutWeight(1)

          // ★筛选入口（**仅分类浏览显示**）：做成**分类 chip 同族的胶囊**（漏斗图标 + "筛选"文字），
          //   钉在分类条右侧、不进滚动区。三种态：面板展开=主色实底+白内容（与选中 chip 一致）；
          //   有筛选生效但未展开=玻璃底 + 主色内容（提示"筛选中"）；其余=玻璃底 + 自适应内容。
          //   （用户 2026-10-16 反馈：原来的裸图标小方块与现在的玻璃设计不搭）
          if (this.topTab !== '' && this.filterGroups.length > 0) {
            Row({ space: 4 }) {
              Image($r('app.media.ic_filter'))
                .width(14)
                .height(14)
                .fillColor(this.filterTint())
              Text('筛选')
                .fontSize(13)
                .fontColor(this.filterTint())
            }
            .height(30)
            .padding({ left: 11, right: 12 })
            .backgroundColor(this.chipBgColor(this.showFilter))
            // 材质同样只在未选中（玻璃底）时叠：选中=纯主色，与筛选面板的选中胶囊完全同色
            .backgroundBlurStyle(this.showFilter ? BlurStyle.NONE : BlurStyle.COMPONENT_THICK,
              { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
            .borderRadius(15)
            .margin({ right: 14 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
            .accessibilityText('筛选')
            .onClick(() => {
              // 隐式动画：面板自身 transition + 下方列表位移一起平滑过渡
              this.getUIContext().animateTo({ duration: 260, curve: Curve.Friction }, () => {
                this.showFilter = !this.showFilter;
              });
            })
          }
        }
        // ★间距（用户定稿）：上方 = 与顶栏一致（10vp，两种模式同款）。
        //   下方：平时 18（与海报留白）；**筛选面板展开时收到 10** —— 面板是分类条的
        //   延伸浮层，应"贴"着分类条，并把 18 的留白让给面板→海报之间（见 FilterPanel）。
        //   ※ margin 只能一次调用（分两次写会互相覆盖）。
        .margin({ top: 10, bottom: this.showFilter ? 10 : 18 })
      }
    }
    .width('100%')
    .padding({ top: this.immersiveHead() ? this.safeTop : 0 })
  }

  // 分类 chip 配色：**两种模式同一套**（主题色）——头部样式在所有页面保持一致
  private chipTextColor(sel: boolean): ResourceColor {
    // 选中：主色实底上保持纯白；未选中：玻璃前景色（浅色模式深字、深色模式纯白），
    // 满足「不要灰字」+「适应日夜间模式」两条要求
    return sel ? '#FFFFFF' : $r('app.color.tv_glass_txt');
  }

  private chipBgColor(sel: boolean): ResourceColor {
    // 未选中：**更通透的玻璃底**（`tv_glass_thin`）；选中：主色实底。
    // ★2026-10-18 用户："首页上方的这些按钮改成毛玻璃样式，现在太不透明了，很突兀"——
    //   原 `tv_glass_bg` 在深色主题是 25% 黑、浅色是 60% 白，压在海报上像一块灰板；
    //   `tv_glass_thin` 深色 12% 黑 / 浅色 24% 白，只留一层极淡雾面，靠 `GLASS_BLUR_SCALE`
    //   的模糊来保证可读。顶栏三颗按钮与分类 chip **统一用这一档**，视觉才是一套。
    return sel ? $r('app.color.tv_primary') : $r('app.color.tv_glass_thin');
  }

  // 筛选钮前景色：面板展开=主色底上的纯白；有筛选生效但未展开=主色（提示"筛选中"）；
  // 其余=玻璃前景色（浅色模式深字、深色模式纯白）
  private filterTint(): ResourceColor {
    if (this.showFilter) {
      return '#FFFFFF';
    }
    return this.hasActiveFilter() ? $r('app.color.tv_primary') : $r('app.color.tv_glass_txt');
  }

  // 筛选面板内的选项胶囊配色：选中=主色实底+白字（与头部 chip 同一套语言）；
  // 未选中=卡片上浮一层的浅底 + 常规文字（不用灰字，用户明确）
  private optBg(sel: boolean): ResourceColor {
    return sel ? $r('app.color.tv_primary') : $r('app.color.tv_bg_card_hover');
  }

  private optTx(sel: boolean): ResourceColor {
    return sel ? '#FFFFFF' : $r('app.color.tv_text');
  }

  // 筛选面板（分类浏览下点分类条右侧「筛选」展开）：**与聚合首页同款**，
  // 维度来自源（或合成维度），点值即重拉列表（pickFilter → fetchList）。
  // ★版式（用户 2026-10-16 反馈"宽度/间距/内部布局不合理 + 弹出很生硬"后重做）：
  //   卡片式浮层：圆角 16 + 1px 描边（深色主题下在黑底上才有轮廓）+ 左右 14 与分类条对齐；
  //   行内"标签列 + 可选胶囊行"，胶囊选中=主色实底（与头部 chip 一致）；
  //   入场 = 淡入 + 轻微缩拢 + 自上方滑入（260ms Friction），不再"啪"地出现。
  @Builder
  FilterPanel() {
    Column({ space: 10 }) {
      ForEach(this.filterGroups, (g: FilterGroup) => {
        Row({ space: 10 }) {
          Text(g.name)
            .fontSize(11)
            .fontColor($r('app.color.tv_text_sub'))
            .width(36)
          Scroll() {
            Row({ space: 8 }) {
              Text('全部')
                .fontSize(12)
                .fontColor(this.optTx(this.picked[g.key] === undefined || this.picked[g.key].length === 0))
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                .backgroundColor(this.optBg(this.picked[g.key] === undefined || this.picked[g.key].length === 0))
                .borderRadius(13)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                .onClick(() => {
                  this.pickFilter(g.key, '');
                })
              ForEach(g.values, (v: FilterValue) => {
                Text(v.n)
                  .fontSize(12)
                  .fontColor(this.optTx(this.picked[g.key] === v.v))
                  .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                  .backgroundColor(this.optBg(this.picked[g.key] === v.v))
                  .borderRadius(13)
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                  .onClick(() => {
                    this.pickFilter(g.key, v.v);
                  })
              }, (v: FilterValue) => v.v)
            }
            .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          // 筛选面板的选项行同样给超量滑动，与分类条手感一致
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          .layoutWeight(1)
        }
        .width('100%')
      }, (g: FilterGroup) => g.key)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 12, bottom: 12 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(16)
    .border({ width: 1, color: $r('app.color.tv_divider') })
    // 与上方分类条贴合（10）、与下方海报留白（18，同分类条日常间距）——见分类条的动态 margin
    .margin({ left: 14, right: 14, bottom: 18 })
    // 入场：淡入 + 轻微缩拢 + 自上滑入（不再"啪"地出现）；出场只做淡出，回弹利落
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
      .combine(TransitionEffect.translate({ y: -8 }))
      .animation({ duration: 260, curve: Curve.Friction }))
  }

  // ===== 当前轮播节目（信息层/点击进详情用；全部直读 @State，随 Swiper 切换刷新）=====
  private heroCur(): Movie | null {
    if (this.heroMovies.length === 0) {
      return null;
    }
    const i: number = this.heroIndex >= 0 && this.heroIndex < this.heroMovies.length ? this.heroIndex : 0;
    return this.heroMovies[i];
  }

  // 首屏海报地址：有豆瓣大封面用大封面（源站海报普遍 270x405，全屏放大会糊），否则用源站海报
  private heroPic(m: Movie, hkey: string): string {
    const cover = this.heroCover.get(hkey);
    return cover !== undefined && cover.length > 0 ? cover : m.pic;
  }

  private heroCurName(): string {
    const m = this.heroCur();
    return m !== null ? m.name : '';
  }

  private heroCurType(): string {
    const m = this.heroCur();
    return m !== null ? m.typeName : '';
  }

  private heroCurYear(): string {
    const m = this.heroCur();
    return m !== null ? m.year : '';
  }

  // 元信息（年份 · 国家/地区）：用户要求首屏显示"这个节目是哪个国家的"，
  // 位置放类型胶囊之后（与详情页"类型 / 年份 / 国家"顺序一致）；缺项自动跳过。
  private heroCurMeta(): string {
    const m = this.heroCur();
    if (m === null) {
      return '';
    }
    const parts: string[] = [];
    if (m.year.length > 0) {
      parts.push(m.year);
    }
    if (m.area.length > 0) {
      parts.push(m.area);
    }
    return parts.join(' · ');
  }

  private heroCurRating(): number {
    const m = this.heroCur();
    return m !== null ? (this.heroRating.get(`${m.siteKey}_${m.vodId}`) ?? 0) : 0;
  }

  /**
   * 当前节目的简介：**与详情页同一套规则**（豆瓣简介优先，空则回退源站简介 movie.content）。
   * ★此前只用豆瓣简介 → 豆瓣未匹配上的片在首页"没简介"，但点进详情却有（详情页就是 douban ?? content），
   *   用户看到的就是这个不一致。列表接口实测 18/20 条自带 vod_content，回退基本都能兜住。
   */
  private heroCurIntro(): string {
    const m = this.heroCur();
    if (m === null) {
      return '';
    }
    const d = this.heroIntro.get(`${m.siteKey}_${m.vodId}`) ?? '';
    return d.length > 0 ? d : m.content;
  }

  private openCurHero(): void {
    const m = this.heroCur();
    if (m !== null) {
      this.openDetail(m);
    }
  }

  private heroAnnounceCur(): string {
    const m = this.heroCur();
    return m !== null ? this.heroAnnounce(m) : '';
  }

  private heroAnnounce(m: Movie): string {
    let s = m.name;
    if (m.typeName.length > 0) {
      s += `，${m.typeName}`;
    }
    if (m.year.length > 0) {
      s += `，${m.year}`;
    }
    const rating = this.heroRating.get(`${m.siteKey}_${m.vodId}`) ?? 0;
    if (rating > 0) {
      s += `，豆瓣 ${rating.toFixed(1)} 分`;
    }
    return `${s}，立即观看`;
  }

  private openDetail(m: Movie): void {
    const p = new DetailParams();
    p.siteKey = m.siteKey;
    p.vodId = m.vodId;
    p.movie = m;
    NavStack.push('Detail', p);
  }

  // 源列表：无效/不可用源置底（可见但沉底，组内保持原顺序）。
  // 置底=检测失败/无数据（demoted）或本端不支持（csp_* 等 Java 类源）
  // 展示列表：探测进行中冻结顺序（状态自顶向下填充，不因实时置底跳动）；
  // 探测结束后按"可用在前 / 失败置底"重排。文本过滤叠加在两种顺序之上
  filteredSites(): Site[] {
    const base: Site[] = (this.probeRunning && this.probeOrder.length > 0)
      ? this.probeOrder
      : this.sortedSites();
    const f = this.siteFilter.trim();
    if (f.length === 0) {
      return base;
    }
    const out: Site[] = [];
    for (let i = 0; i < base.length; i++) {
      if (base[i].name.toLowerCase().indexOf(f.toLowerCase()) >= 0) {
        out.push(base[i]);
      }
    }
    return out;
  }

  // 排序（无文本过滤）：可用在前、置底（检测失败/不支持）在后，组内保持原顺序
  sortedSites(): Site[] {
    const ok: Site[] = [];
    const sunk: Site[] = [];
    for (let i = 0; i < this.sites.length; i++) {
      if (this.isSunk(this.sites[i])) {
        sunk.push(this.sites[i]);
      } else {
        ok.push(this.sites[i]);
      }
    }
    return ok.concat(sunk);
  }

  // 源是否沉底：检测失败被 demote，或本就不可运行（csp_* 等 Java 类蜘蛛）
  isSunk(s: Site): boolean {
    return AppState.isSiteDemoted(s.key) || !s.runnable;
  }

  // 已置底的源数量，用于底部提示
  sunkSiteCount(): number {
    let n = 0;
    for (let i = 0; i < this.sites.length; i++) {
      if (this.isSunk(this.sites[i])) {
        n++;
      }
    }
    return n;
  }

  /**
   * ★分类页页头改为**悬浮毛玻璃**（用户 2026-11-05 定稿）：
   *   旧版页头在流内、整块铺 `tv_bg`，切到「电影/电视剧」后顶部就是一条**实心色块**，
   *   与海报之间是硬切边。现改为：页头浮在列表之上，顶部最不透明、向下渐透，
   *   海报列表从屏幕顶端开始滚动，向上滚时从页头下方被虚化透出。
   * 仅"分类浏览 + 已有列表数据"这一态启用；欢迎/错误/骨架/沉浸首屏保持原流式布局，避免回归。
   */
  private headOverlay(): boolean {
    return !this.immersiveHead() && this.topTab !== '' && this.movies.length > 0;
  }

  /**
   * 悬浮页头总高（含状态栏避让 + 分类条上下间距），供列表首项占位用。
   * 与 HeaderStack 的结构一一对应：顶栏 46 / 分类条 margin.top 10 + chip 30 + margin.bottom。
   */
  private headBandH(): number {
    const hasChips: boolean = this.topLevelClasses().length > 0;
    // ★玻璃底边 = 最后一个头部元素（分类条）底边 + GLASS_TAIL_VP；
    //   模糊从元素底边再往下 GLASS_FADE_VP 才归零。三段式的说明见 common/GlassBlur.ets 顶部。
    return this.safeTop + 46 + (hasChips ? 10 + 30 : 0) + GLASS_TAIL_VP;
  }

  /**
   * 页头毛玻璃（分类页与沉浸首页**共用同一套**，用户 2026-11-05 定稿）：
   * ① 背板分段递减模糊（顶部最强 → 末段几乎不模糊）
   * ② 底色顶部不透明 → 底部完全透明，与 ① 同步归零
   * ③ 页头内容（菜单栏 + 分类条）；筛选面板作为延伸浮层挂在页头下方
   * ★三者叠在**同一个 Stack** 里，菜单栏与分类条因此是**一整块**连续的玻璃。
   */
  @Builder
  HeaderGlass() {
    Stack({ alignContent: Alignment.Top }) {
      // ① 背板模糊：**没有**。页头的「变半径模糊」由下方滚动内容自己承担
      //   （Grid 上的 `linearGradientBlur`）——这样是**真·半径渐变**，不是"均匀模糊 + 透明度衰减"，
      //   也就不会出现分层。原因见 `common/GlassBlur.ets` 顶部注释。

      // ② 底色：顶部不透明 → 底部完全透明
      //   ★只留两个 stop（单条线性渐变），与 `components/GlassHeader` 完全同参。
      //     旧的第三个 stop(0.45) 让前 45% 变成完全平坦的一段，到 0.45 才突然开始下降 ——
      //     `linearGradient` 不做缓动，那道斜率断点与模糊曲线的 45% 折角重合，
      //     真机上看成一条横穿「RR影视」的硬线（用户 2026-11-05 第二次报障）。
      Column()
        .width('100%')
        .height(this.headBandH())
        .linearGradient({
          angle: 180, // 180 = 自上而下（stop0 在顶部）
          colors: [
            [$r('app.color.tv_head_glass'), 0.0],
            [$r('app.color.tv_bg_alpha0'), 1.0]
          ]
        })
        .hitTestBehavior(HitTestMode.None)

      // ③ 页头内容（沉浸态 HeaderStack 自己加 safeTop，这里不重复）
      Column() {
        this.HeaderStack()
      }
      .width('100%')
      .padding({ top: this.immersiveHead() ? 0 : this.safeTop })

      if (this.topTab !== '' && this.showFilter && this.filterGroups.length > 0) {
        // 面板本身有 left/right/bottom 的 margin，不能再调一次 margin（会互相覆盖）
        // ★用 margin 顶到页头下方（只占面板自身高度）。
        //   ❌ 不能用 `padding({top})`：那会让外层容器**连页头区域一起**变高，
        //      整块变成触摸目标 → 上方菜单栏/分类条全部点不动、筛选按钮也点不动（真机报障）。
        Column() {
          this.FilterPanel()
        }
        .width('100%')
        .margin({ top: this.headBandH() })
      }
    }
    .width('100%')
  }

  build() {
    // ★alignContent Top：悬浮层（顶栏+节目信息）是自动高度，默认居中会跑到屏幕中部
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        // 无首屏横幅时（启动/空/错）：顶栏与分类条在流内；
        // 有横幅（沉浸首屏）或分类网格（悬浮页头）时改为浮层（见下方）
        if (!this.immersiveHead() && !this.headOverlay()) {
          this.HeaderStack()
        }

        // 筛选面板（仅分类浏览）：紧贴分类条下方，展开时列表整体下移；与聚合首页同款
        // （悬浮页头时挂在浮层里，否则会落在浮层下面被盖住）
        if (!this.immersiveHead() && !this.headOverlay() && this.topTab !== '' && this.showFilter && this.filterGroups.length > 0) {
          this.FilterPanel()
        }

        // 状态
        if (this.booted && this.sites.length === 0) {
          StatusView({
            icon: $r('app.media.ic_tv'),
            title: '欢迎使用 RR影视',
            detail: '还没有配置源。先到设置页添加一个 TVBox 配置地址，才能浏览影片',
            actionLabel: '去添加源',
            onAction: () => {
              NavStack.pushPage('Settings');
            }
          })
        } else if (!this.booted && this.bootError.length > 0) {
          StatusView({
            icon: $r('app.media.ic_warning'),
            title: '配置加载失败',
            detail: this.bootError,
            actionLabel: '重试',
            onAction: () => {
              this.bootError = '';
              this.boot();
            }
          })
        } else if (this.listError.length > 0 && this.movies.length === 0) {
          StatusView({
            icon: $r('app.media.ic_warning'),
            title: '该片源暂无内容',
            detail: `${(AppState.currentSite?.name ?? '') || 'RR影视'} · ${this.listError}。可点顶部片源名切换其他源`,
            actionLabel: '重新加载',
            onAction: () => {
              this.loadHome(true);
            }
          })
        } else if (this.loadingHero()) {
          // 启动中 / 首屏拉取中：首屏骨架（与真实首屏同一套布局 + 呼吸动画）
          this.HeroSkeleton()
        } else if (this.topTab !== '' && this.movies.length === 0) {
          // 分类浏览首屏拉取中：网格骨架
          SkeletonGrid()
        } else if (this.heroOn()) {
          // ★「首页」：沉浸式首屏横幅（铺满整屏、左右横滑；不可上下滑动）
          this.HeroCarousel()
        } else if (this.movies.length > 0) {
          // ★分类浏览：海报墙列表（上下滚动 + 下拉刷新 + 翻页预取）
          Stack({ alignContent: Alignment.Bottom }) {
            Column() {
              Refresh({ refreshing: $$this.refreshing }) {
                Grid() {
                  // ★首项占位（悬浮页头）：让第一排海报从页头下方开始，
                  //   同时保留"滚上去能穿过页头"——毛玻璃才透得出画面。
                  //   `- rowsGap` 抵消网格行间距，保证与页头底边的视觉间距与旧版一致。
                  if (this.headOverlay()) {
                    GridItem() {
                      Row().width('100%').height(Math.max(0, this.headBandH() - 12))
                    }
                    .columnStart(0)
                    .columnEnd(this.gridColumnCount() - 1)
                  }
                  LazyForEach(this.ds, (m: Movie, idx: number) => {
                    GridItem() {
                      MovieCard({
                        movie: m,
                        appearDelay: Math.min(idx, 12) * 30,
                        onSelect: (mv: Movie) => {
                          const p = new DetailParams();
                          p.siteKey = mv.siteKey;
                          p.vodId = mv.vodId;
                          p.movie = mv;
                          NavStack.push('Detail', p);
                        }
                      })
                    }
                  }, (m: Movie) => `${m.siteKey}_${m.vodId}_${m.name}`)
                }
                .columnsTemplate(this.gridColumns())
                .columnsGap(10)
                .rowsGap(12)
                .cachedCount(8)
                .padding({ left: 14, right: 14, bottom: 12 + this.safeBottom })
                .width('100%')
                .height('100%')
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
                // ★页头「变半径模糊」：模糊对象是**列表自己**，渐变锚定在容器（=视口），
                //   顶部满半径、到页头底边衰减为 0 → 海报滚到页头下面被逐步虚化，且没有分层/硬边。
                .linearGradientBlur(
                  this.headOverlay() ? vp2px(GLASS_RADIUS_VP) : 0,
                  glassBlurOptions(this.headBandH(), this.winHeight)
                )
                // ★开始滑动节目列表即收起筛选面板（用户 2026-11-05 要求；与聚合首页同一套交互）
                .onScroll(() => {
                  if (this.showFilter) {
                    this.getUIContext().animateTo({ duration: 240, curve: Curve.Friction }, () => {
                      this.showFilter = false;
                    });
                  }
                })
                .onScrollIndex((first: number, last: number) => {
                  // 预取：距末尾 2 行（6 张卡）内提前拉下一页
                  // ★悬浮页头时第 0 项是占位，真实卡片索引要减 1
                  const lastCard: number = this.headOverlay() ? last - 1 : last;
                  if (this.movies.length > 0 && lastCard >= this.movies.length - 6
                    && this.page < this.pageCount && !this.listLoading) {
                    Logger.info(TAG, `prefetch next page (last=${last}, total=${this.movies.length})`);
                    this.fetchList(false);
                  }
                })
                .onReachEnd(() => {
                  if (this.page < this.pageCount && !this.listLoading) {
                    this.fetchList(false);
                  }
                })
              }
              .layoutWeight(1)
              .width('100%')
              .onRefreshing(() => {
                this.onPullRefresh();
              })
            }
            .width('100%')
            .height('100%')

            // 分页加载指示：悬浮在列表底部（不占布局，避免改变列表视口）
            if (this.listLoading && this.movies.length > 0) {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color($r('app.color.tv_primary'))
                Text(`第 ${this.page}/${this.pageCount} 页`).fontSize(12).fontColor($r('app.color.tv_text_sub'))
              }
              .padding({ left: 14, right: 14, top: 7, bottom: 7 })
              .backgroundColor($r('app.color.tv_bg_card'))
              .borderRadius(16)
              .margin({ bottom: 10 + this.safeBottom })
              .hitTestBehavior(HitTestMode.None)
              .accessibilityText(`加载中，第 ${this.page} 页，共 ${this.pageCount} 页`)
            }
          }
          .layoutWeight(1)
          .width('100%')
        } else if (this.topTab === '') {
          StatusView({ icon: $r('app.media.ic_empty'), title: '暂无可推荐内容', detail: '换个片源或分类试试' })
        } else {
          StatusView({ icon: $r('app.media.ic_empty'), title: '暂无内容', detail: '换个源或分类试试' })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.tv_bg'))
      // 沉浸式：去掉顶部内边距，海报顶到屏幕最上缘（状态栏区域由渐隐层保证可读）
      // 悬浮页头：内容同样从 y=0 开始，好让海报能滚到页头毛玻璃下面
      .padding({ top: this.immersiveHead() || this.headOverlay() ? 0 : this.safeTop })

      // ★页头浮层（2026-11-05 定稿，分类页与沉浸首页**同一套**）：
      //   菜单栏 + 分类条叠在一块**连续**的毛玻璃里，顶部最不透明、底部渐透且模糊几乎归零，
      //   海报从下面滚过时被虚化透出，交界处没有硬边。
      if (this.immersiveHead()) {
        Column() {
          this.HeaderGlass()
        }
        .width('100%')
        .transition(TransitionEffect.OPACITY.animation({ duration: 420, curve: Curve.Friction }))
      }

      if (this.headOverlay()) {
        this.HeaderGlass()
      }

      // 片源列表（2026-10-18 改造）：**毛玻璃浮层 + 不遮盖系统状态栏**
      //   · 与「投屏选择面板」同一套材质：`#66000000` + `COMPONENT_THICK` + `GLASS_BLUR_SCALE`（用户要求对齐）
      //   · 面板**四边留白**（顶部额外让开 `safeTop`），是悬空卡片而非"整屏铺一块纯色"
      //     —— 用户："不要直接到顶，也就是说不要遮盖系统状态栏"
      if (this.showSiteSheet) {
        Column() {
          Column() {
            this.SiteSheetBuilder()
          }
          .width('100%')
          .layoutWeight(1) // 占满外层留白后的剩余高度
          .backgroundColor('#66000000')
          .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
          // 只有顶部两个角是圆的（左右下三边贴屏幕边，圆角贴边反而露缝）
          .borderRadius({ topLeft: 16, topRight: 16 })
          .clip(true)
        }
        .width('100%')
        .height('100%')
        // ★只有顶部让开状态栏；左右与底部**贴边**（用户 2026-10-18：
        //   "只是要求不要置顶挡住状态栏，另外三边其实是可以贴边的"）
        .padding({ top: this.safeTop + 8 })
        .transition(TransitionEffect.translate({ y: 90 }).combine(TransitionEffect.OPACITY)
          .animation({ duration: 280, curve: Curve.Friction }))
      }
    }
    .width('100%')
    .height('100%')
    // ★兜底（2026-10-18）：从详情/播放/设置页**弹栈返回**时 `aboutToAppear` 不会重跑
    //   （HomeView 常驻在 Index 里、不是 NavDestination），而其它页面会按主题改系统栏配色。
    //   这里靠可见性变化，把首页的状态栏图标再校正一次（按当前海报亮度自适应）。
    .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean, ratio: number) => {
      if (isVisible && ratio > 0.5) {
        this.applyStatusBarTint(); // 回到首页：固定白色（顶部深色遮罩托底）
      } else if (!isVisible) {
        // ★离开首页（如切到「我的」）必须**恢复跟随主题**：
        //   否则会沿用首页的白色图标 → 白底页面白字（用户 2026-10-18 报障：
        //   "我的页面竟然是跟随首页定义的，没有按照主题来变色"）。
        this.applyStatusBarTint(true);
      }
    })
  }
}
