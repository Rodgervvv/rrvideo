import { MeasureText, display } from '@kit.ArkUI';
import { AppState } from '../model/AppState';
import { Movie, PlayGroup, Episode, DetailParams, PlayerParams, Site, SeasonRef } from '../model/Models';
import { CmsApi } from '../api/CmsApi';
import { PlayListParser } from '../api/CmsJsonApi';
import { DoubanApi, DoubanInfo } from '../api/DoubanApi';
import { BaikeApi, BaikeInfo } from '../api/BaikeApi';
import { RatingsApi, RatingsInfo } from '../api/RatingsApi';
import { TranslateApi } from '../api/TranslateApi';
import { MovieMeta } from '../common/MovieMeta';
import { QualityProbe, QualityInfo } from '../common/QualityProbe';
import { EnterAnim } from '../common/EnterAnim';
import { curves } from '@kit.ArkUI';
import { Haptic } from '../common/Haptic';
import { SkeletonDetail } from '../components/Skeleton';
import { StatusView } from '../components/StatusView';
import { Theme } from '../common/Theme';
import { Logger } from '../common/Logger';
import { Toast } from '../common/Toast';
import { Safe } from '../common/Safe';
import { Html } from '../common/Html';
import { NavStack } from '../common/NavStack';
import { TitleKey } from '../common/TitleKey';
import { ArrayDataSource } from '../common/ArrayDataSource';
import { DialogCenter } from '../common/DialogCenter';

const TAG: string = 'Detail';

function fmtPos(ms: number): string {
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

// 换源命中项
class SourceHit {
  site: Site = new Site();
  vodId: string = '';
  name: string = '';
  remarks: string = '';
  probeMs: number = -2; // 源响应耗时（-2=检测中 / -1=无响应 / ≥0=ms；异步探测后回填）
  // ===== 换源信息增强（2026-11-13 第六十二批）=====
  epUpdated: number = 0;   // 备注里的「更新至 N 集」（搜索命中即可得）
  done: boolean = false;   // 备注含「已完结/完结」
  epCount: number = 0;     // 直链组实际集数（QualityProbe 回填）
  width: number = 0;       // m3u8 master 实测宽度（0 = 未知）
  height: number = 0;      // 与宽度同一档的高度
  playFrom: string = '';   // 搜索返回的 vod_play_from（仅供探测，不上屏）
  playUrl: string = '';    // 搜索返回的 vod_play_url（仅供探测，不上屏）
}

@Component
export struct Detail {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;
  private navParam: DetailParams | undefined = undefined; // 由 NavDestination.onReady 写入
  @State movie: Movie = new Movie();
  @State groups: PlayGroup[] = [];
  @State curGroup: number = 0;
  /**
   * 选集网格的懒加载数据源。
   * ★Grid + ForEach 会一次性构建全部 GridItem（ForEach 的 cachedCount 对它基本无效），
   *   长剧 100+ 集时首帧与内存都吃紧；改 Grid + LazyForEach 后只构建可视区 + cachedCount。
   */
  private epDs: ArrayDataSource<Episode> = new ArrayDataSource<Episode>();
  @State epCount: number = 0; // 当前线路的集数（单集时选集按钮拉满，见 epColumns）
  /** 同系列各季（聚合首页进入时由 DetailParams.series 带入；其它入口走后台跨源搜索补齐） */
  @State seasons: SeasonRef[] = [];
  private seriesSeq: number = 0;
  @State loading: boolean = true;
  @State error: string = '';
  @State fav: boolean = false;
  @State briefOpen: boolean = false;
  @State briefOverflow: boolean = false; // 简介是否超过 3 行（决定是否显示 展开/收起）
  @State douban: DoubanInfo | null = null; // 豆瓣联动结果（null = 未匹配，卡片不显示）
  @State baike: BaikeInfo | null = null;   // 百度百科兜底（豆瓣未收录时提供海报/简介，不提供评分）
  /** 多评分渠道（第五十六批）：整体替换触发刷新；字段空串 = 该渠道不渲染 */
  @State ratings: RatingsInfo = new RatingsInfo();
  private ratingsSeq: number = 0;        // 换片/换源时作废在途的评分请求
  @State introShow: string = '';   // 展示用简介（豆瓣替换/机翻结果；空 = 用源简介）
  @State introSource: string = ''; // 简介来源标注
  @State nameTrans: string = '';   // 非中文标题的译文（小字显示在原名下方；空 = 不显示）
  private nameSeq: number = 0;     // 标题翻译竞态防护（换源/换片时作废旧请求）
  @State headerIn: boolean = false;  // 入场编排：海报弹性 + 区块错峰
  @State scrollY: number = 0;        // 滚动位移（氛围层视差）
  @State burstOn: boolean = false;   // 星标光点爆发进行中
  @State burstP: number = 0;         // 爆发进度 0→1
  private burstTimer: number = -1;
  @State showSrcSheet: boolean = false;
  @State srcSearching: boolean = false;
  @State srcHits: SourceHit[] = [];
  @State srcTotal: number = 0; // 本轮参与搜索的可用源数
  @State srcDone: number = 0; // 已完成搜索的源数（成功失败均计）
  @State srcSkipped: number = 0; // 跳过的不可用源数（不支持的类/已判失败）
  private srcForName: string = ''; // 本轮搜索结果对应的片名（换片/换源后决定是否需重搜）
  private hitProbeQueue: SourceHit[] = []; // 换源命中的延迟探测队列
  private hitProbeActive: number = 0;      // 在途探测数（并发上限 4）
  @State similar: Movie[] = [];
  private srcSeq: number = 0;
  private fetchSeq: number = 0;
  private params: DetailParams = new DetailParams();
  private doubanSeq: number = 0;   // 豆瓣联动的竞态防护
  private doubanKey: string = '';  // 当前联动对应的影片（换片时清空旧状态）
  private introTried: string = ''; // 机翻失败不重试的标记（键同 doubanKey）

  // 路由参数/接口结果跨边界后字段可能是 undefined，统一归一化为完整 Movie
  private static toMovie(src: Movie | null, from: string): Movie {
    const m = new Movie();
    if (src === null || src === undefined) {
      return m;
    }
    if (!Safe.isStr(src.name) || !Safe.isStr(src.pic) || !Safe.isStr(src.typeName)
      || !Safe.isStr(src.year) || !Safe.isStr(src.area) || !Safe.isStr(src.playUrl)) {
      Logger.info(TAG, `normalize(${from}) 字段缺失: name=${Safe.isStr(src.name)} pic=${Safe.isStr(src.pic)} ` +
        `typeName=${Safe.isStr(src.typeName)} year=${Safe.isStr(src.year)} area=${Safe.isStr(src.area)} ` +
        `playUrl=${Safe.isStr(src.playUrl)}`);
    }
    m.vodId = Safe.str(src.vodId);
    m.name = Safe.str(src.name);
    m.pic = Safe.str(src.pic);
    m.remarks = Safe.str(src.remarks).trim();
    m.year = Safe.str(src.year);
    m.area = Safe.str(src.area);
    m.typeName = Safe.str(src.typeName);
    m.typeId = Safe.str(src.typeId);
    m.actor = Html.toText(Safe.str(src.actor));
    m.director = Html.toText(Safe.str(src.director));
    m.content = Html.toText(Safe.str(src.content));
    m.playFrom = Safe.str(src.playFrom);
    m.playUrl = Safe.str(src.playUrl);
    m.siteKey = Safe.str(src.siteKey);
    return m;
  }

  /**
   * 源普遍自带两组播放：网页分享组（如 feifan/liangzi）+ 直链 m3u8 组（如 ffm3u8/lzm3u8）。
   * 有直链组时只保留直链组——内容相同且无需解析；仅当全是网页组时才保留原样（播放时再解析）。
   */
  private static preferDirect(groups: PlayGroup[]): PlayGroup[] {
    const direct: PlayGroup[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      if (g.episodes.length === 0) {
        continue;
      }
      const u = g.episodes[0].url;
      const isShare = u.indexOf('/share/') >= 0 || u.indexOf('/play/') >= 0;
      const isMedia = u.indexOf('.m3u8') > 0 || u.indexOf('.mp4') > 0;
      if (isMedia || !isShare) {
        direct.push(g);
      }
    }
    return direct.length > 0 ? direct : groups;
  }

  // 测量简介是否需要展开：内容高度 > 3 行才显示展开按钮
  private updateBriefOverflow(): void {
    const content = this.introDisplay();
    if (content.length === 0) {
      this.briefOverflow = false;
      return;
    }
    try {
      const d = display.getDefaultDisplaySync();
      const contentW = px2vp(d.width) - 28; // 左右 padding 14
      const limited = MeasureText.measureTextSize({
        textContent: content,
        fontSize: 12,
        constraintWidth: contentW
      });
      const single = MeasureText.measureTextSize({
        textContent: content,
        fontSize: 12,
        constraintWidth: 100000
      });
      const h1 = typeof limited.height === 'number' ? limited.height : 0;
      const h0 = typeof single.height === 'number' ? single.height : 0;
      // 比值法：约束宽度下的高度 / 单行高度 = 行数（单位无关）
      const lines = h0 > 0 ? h1 / h0 : 0;
      this.briefOverflow = lines > 3.05;
      Logger.info(TAG, `brief: h1=${h1} h0=${h0} lines=${lines} w=${contentW} len=${content.length} overflow=${this.briefOverflow}`);
    } catch (e) {
      this.briefOverflow = content.length > 100; // 兜底估算
      Logger.error(TAG, `brief measure fail: ${(e as Error).message}`);
    }
  }

  private introDisplay(): string {
    return this.introShow.length > 0 ? this.introShow : this.movie.content;
  }

  // 豆瓣联动：置信匹配 → 评分/集数/首播卡 + 简介中文替换/机翻兜底（全链路静默失败）
  private async loadDouban(): Promise<void> {
    const m = this.movie;
    if (m.name.trim().length === 0) {
      return;
    }
    const key = `${m.siteKey}|${m.vodId}`;
    if (key !== this.doubanKey) {
      // 换片（含换源）：清空上一部的联动状态
      this.doubanKey = key;
      this.douban = null;
      this.baike = null;
      this.introShow = '';
      this.introSource = '';
      this.introTried = '';
      this.briefOpen = false;
      this.ratings = new RatingsInfo();
      this.ratingsSeq++;
    }    const seq = ++this.doubanSeq;
    let epCount = 0;
    for (let i = 0; i < this.groups.length; i++) {
      epCount += this.groups[i].episodes.length;
    }
    // 集数为 0 时由 DoubanApi.cachedMatch 内部用备注集数兜底（统一入口，勿在此重复实现）
    let info: DoubanInfo | null = null;
    try {
      info = await DoubanApi.cachedMatch(m, epCount);
    } catch (e) {
      Logger.info(TAG, `douban match fail: ${(e as Error).message}`);
    }
    if (seq !== this.doubanSeq) {
      return;
    }
    this.douban = info;
    // 评分行即时种子（2026-11-13 融入头部后）：豆瓣分不等 IMDb/烂番茄链路，先显示
    if (info !== null && info.rating > 0) {
      const seed = new RatingsInfo();
      seed.douban = info.rating.toFixed(1);
      this.ratings = seed;
    }
    // ★多评分渠道独立异步补齐：loadDouban 后面有多处提前 return，故紧跟结果赋值触发，
    //   fire-and-forget，不阻塞简介/百科链路；失败由 RatingsApi 内部静默吞掉。
    const rseq = ++this.ratingsSeq;
    this.loadRatings(m, info, rseq);
    // ★豆瓣未收录（港澳/欧美/日韩较常见）→ 百度百科兜底：只补"海报 + 中文简介"，不补评分
    if (info === null) {
      try {
        const bk = await BaikeApi.cachedMatch(m);
        if (seq !== this.doubanSeq) {
          return;
        }
        this.baike = bk;
        if (bk !== null) {
          this.updateBriefOverflow();
        }
      } catch (e) {
        Logger.info(TAG, `baike match fail: ${(e as Error).message}`);
      }
    }
    // 元数据补全：源方缺失的字段用豆瓣补齐（只补空，不覆盖）
    if (info !== null) {
      if (m.director.trim().length === 0 && info.directors.length > 0) {
        this.movie.director = info.directors;
      }
      if (m.actor.trim().length === 0 && info.actors.length > 0) {
        this.movie.actor = info.actors;
      }
    }
    const sourceIntro = m.content;
    const srcEmpty = sourceIntro.trim().length === 0;
    // 源简介已是中文：不替换（不为补充而补充）
    if (!srcEmpty && MovieMeta.isChineseText(sourceIntro)) {
      return;
    }
    const doubanIntro = info !== null ? info.intro.trim() : '';
    // 豆瓣人工中文简介优先（源简介缺失或非中文时）
    if (doubanIntro.length > 0 && MovieMeta.isChineseText(doubanIntro)) {
      this.introShow = doubanIntro;
      this.introSource = '简介来自豆瓣';
      this.updateBriefOverflow();
      return;
    }
    // ★百科兜底简介（词条摘要本身就是中文，无需机翻）
    const baikeIntro = this.baike !== null ? this.baike.abstract.trim() : '';
    if (baikeIntro.length > 0 && MovieMeta.isChineseText(baikeIntro)) {
      this.introShow = baikeIntro;
      this.introSource = '简介来自百度百科';
      this.updateBriefOverflow();
      return;
    }
    // 机翻兜底（设置可关；同一部片失败不重试）
    if (!AppState.introTranslate() || this.introTried === key) {
      return;
    }
    const base = srcEmpty ? doubanIntro : sourceIntro;
    if (base.trim().length === 0) {
      return;
    }
    this.introTried = key;
    const translated = await TranslateApi.translate(base, MovieMeta.langOf(base));
    if (seq !== this.doubanSeq || translated.trim().length === 0) {
      return;
    }
    this.introShow = translated;
    this.introSource = 'AI 翻译，仅供参考';
    this.updateBriefOverflow();
  }

  /** 多评分渠道补齐：整体替换 @State 触发刷新；换片时由 ratingsSeq 作废旧结果。 */
  private async loadRatings(m: Movie, info: DoubanInfo | null, seq: number): Promise<void> {
    try {
      const r = await RatingsApi.lookup(m, info);
      if (seq !== this.ratingsSeq) {
        return;
      }
      this.ratings = r;
    } catch (e) {
      Logger.info(TAG, `ratings load fail: ${(e as Error).message}`);
    }
  }

  /**
   * 评分渠道统一形态（用户 2026-11-13 定稿）：纯彩色 icon + 分数，无药丸底色。
   * 图标按各自自然比例显示（不强制 1:1）：统一高 18vp，宽度逐项指定；
   * 空值由调用侧过滤，不渲染占位。
   */
  @Builder
  RatingChip(icon: Resource, value: string, label: string, w: number) {
    Row({ space: 5 }) {
      Image(icon)
        .width(w)
        .height(18)
        .objectFit(ImageFit.Contain)
      Text(value)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
    }
    .margin({ right: 10, bottom: 4 })
    .accessibilityText(`${label} ${value}`)
  }

  aboutToAppear(): void {
    setTimeout(() => {
      this.headerIn = true;
    }, 90);
  }

  aboutToDisappear(): void {
    if (this.burstTimer >= 0) {
      clearTimeout(this.burstTimer);
      this.burstTimer = -1;
    }
  }

  // 氛围背景源：源海报优先，豆瓣封面兜底，百科词条图再兜底
  private backdropSrc(): string {
    return this.posterSrc();
  }

  /**
   * 海报源优先级（详情页海报卡 / 氛围背景 / 播放器海报）：源海报 → 豆瓣大封面 → **百科词条图（1080 宽）**。
   * ★源海报仍排第一：它是采集站给的"本片海报"，不会串片；百科图只在前面都缺时才用。
   */
  private posterSrc(): string {
    if (this.movie.pic.length > 0) {
      return this.movie.pic;
    }
    if (this.douban !== null && this.douban.coverUrl.length > 0) {
      return this.douban.coverUrl;
    }
    return this.baike !== null ? BaikeApi.largerCover(this.baike.coverUrl) : '';
  }

  // 由 NavDestination.onShown 调用（参数已在 onReady 写入 navParam）
  private onEnter(): void {
    // ★返回场景防护（onShown 在"从播放页返回"时会再次触发）：
    //   换源/换季/相似跳转只就地更新了 this.params + this.movie，navParam.movie
    //   仍是进入本页时的旧数据（如入口 A 源的列表数据）。若继续走下面初始化流程，
    //   页面会被 navParam.movie 打回入口源——现象：A 源进入 → 换到 B 源 →
    //   播放后返回 → 详情页变回 A 源（换季/相似跳转后返回被打回入口同理）。
    //   判定：当前影片已就地切换过（vodId 有值）且与 params 指向同一部片 → 保持现状。
    if (this.movie.vodId.length > 0
      && this.movie.siteKey === this.params.siteKey && this.movie.vodId === this.params.vodId) {
      this.groups = Detail.preferDirect(PlayListParser.parseGroups(this.movie.playFrom, this.movie.playUrl));
      this.syncEpDs();
      this.loading = false;
      this.maybeStartSeriesSearch();
      return;
    }
    const p = this.navParam;
    if (p !== null && p !== undefined) {
      this.params = p;
      this.params.siteKey = Safe.str(p.siteKey);
      this.params.vodId = Safe.str(p.vodId);
      // 聚合首页带入的同系列各季（快路径）；其它入口为空，稍后走后台跨源搜索补齐
      this.seasons = (p.series !== undefined && p.series !== null) ? p.series : [];
      if (p.movie !== null && p.movie !== undefined && Safe.str(p.movie.playUrl).length > 0) {
        // 列表页自带完整播放数据：直接展示，不重复请求
        this.movie = Detail.toMovie(p.movie, 'params');
        this.updateBriefOverflow();
        this.fav = AppState.isFavorite(this.movie);
        this.groups = Detail.preferDirect(PlayListParser.parseGroups(this.movie.playFrom, this.movie.playUrl));
      this.syncEpDs();
        this.loading = false;
        this.loadDouban();
        this.tryTranslateName(); // 非中文标题：小字译文
        this.loadSimilar(); // ★列表直达路径也必须加载相似推荐（此前只在网络路径调用）
        this.maybeStartSeriesSearch();
        return;
      }
    } else if (this.params.vodId.length === 0) {
      // 从播放页返回时 getParams() 为空：已有参数则直接沿用，避免误报参数错误
      this.error = '参数错误';
      this.loading = false;
      return;
    }
    this.fetchDetail();
  }

  async fetchDetail(fresh: boolean = false): Promise<void> {
    const seq = ++this.fetchSeq; // 换源/点推荐连点时的竞态防护
    this.loading = true;
    this.error = '';
    try {
      const site = AppState.findSite(this.params.siteKey);
      if (site === null) {
        throw new Error('找不到来源站点');
      }
      // §3.1 手动换源（fresh）强制绕过 CMS 响应缓存
      const m = await CmsApi.detail(site, this.params.vodId, fresh);
      if (seq !== this.fetchSeq) {
        return; // 已被更新的一次详情请求取代
      }
      if (m === null) {
        throw new Error('影片不存在或源不可用');
      }
      this.movie = Detail.toMovie(m, 'api');
      this.updateBriefOverflow();
      this.groups = Detail.preferDirect(PlayListParser.parseGroups(this.movie.playFrom, this.movie.playUrl));
      this.syncEpDs();
      this.fav = AppState.isFavorite(this.movie);
      this.loadDouban();
      this.tryTranslateName(); // 非中文标题：小字译文
    } catch (e) {
      this.error = Safe.errMsg(e, '加载失败');
      Logger.error(TAG, `fetchDetail: ${this.error}`);
    } finally {
      if (seq === this.fetchSeq) {
        this.loading = false;
      }
    }
    if (seq === this.fetchSeq) {
      this.loadSimilar();
      this.maybeStartSeriesSearch();
    }
  }

  // ===== 季切换 =====

  /** 已有季列表（首页快路径带入）就不重复搜索 */
  private maybeStartSeriesSearch(): void {
    if (this.seasons.length > 1 || this.movie.name.length === 0) {
      return;
    }
    this.startSeriesSearch();
  }

  /**
   * 慢路径：其它入口（搜索/收藏/历史）进入详情时没有季列表，
   * 后台按「系列基名」跨源搜索补齐。**不阻塞详情页主内容加载**。
   * 关键词用去掉季标记后的原始片名（不能用 TitleKey.seriesKey——那是归一化后的内部 key）。
   */
  private startSeriesSearch(): void {
    const kw = this.seriesKeyword();
    if (kw.length < 2) {
      return;
    }
    const base = TitleKey.seriesKey(this.movie.name);
    if (base.length === 0) {
      return;
    }
    const seq = ++this.seriesSeq;
    const found: SeasonRef[] = [];
    const seen = new Set<number>();

    // 先把当前条目算作一季，保证 chip 行立刻有基准
    const curSeason = TitleKey.seasonOf(this.movie.name);
    const curKey = curSeason > 0 ? curSeason : 1;
    const curRef = new SeasonRef();
    curRef.season = curKey;
    curRef.label = `第${curKey}季`;
    curRef.siteKey = this.params.siteKey;
    curRef.vodId = this.params.vodId;
    curRef.name = this.movie.name;
    curRef.remarks = this.movie.remarks;
    found.push(curRef);
    seen.add(curKey);

    const sites: Site[] = [];
    for (let i = 0; i < AppState.sites.length; i++) {
      const s = AppState.sites[i];
      if (!s.searchable || !s.runnable) {
        continue;
      }
      if (AppState.isSiteDemoted(s.key)) {
        continue;
      }
      sites.push(s);
    }
    if (sites.length === 0) {
      return;
    }

    let next = 0;
    const worker = async (): Promise<void> => {
      while (true) {
        if (seq !== this.seriesSeq) {
          return;
        }
        const i = next;
        next++;
        if (i >= sites.length) {
          return;
        }
        try {
          const vp = await CmsApi.search(sites[i], kw, 1);
          if (seq !== this.seriesSeq) {
            return;
          }
          for (let j = 0; j < vp.list.length; j++) {
            const m = vp.list[j];
            if (TitleKey.seriesKey(m.name) !== base) {
              continue; // 基名不同 → 不是同一系列
            }
            const sn = TitleKey.seasonOf(m.name);
            const key = sn > 0 ? sn : 1;
            if (seen.has(key)) {
              continue;
            }
            seen.add(key);
            const r = new SeasonRef();
            r.season = key;
            r.label = `第${key}季`;
            r.siteKey = m.siteKey;
            r.vodId = m.vodId;
            r.name = m.name;
            r.remarks = m.remarks;
            found.push(r);
          }
        } catch (e) {
          // 单源失败忽略
        }
      }
    };
    const n = Math.min(4, sites.length);
    const ws: Promise<void>[] = [];
    for (let i = 0; i < n; i++) {
      ws.push(worker());
    }
    Promise.all(ws).then(() => {
      if (seq !== this.seriesSeq || found.length <= 1) {
        return; // 只有一季无需显示
      }
      found.sort((a: SeasonRef, b: SeasonRef) => a.season - b.season);
      this.seasons = found;
      Logger.info(TAG, `series search: ${found.length} 季`);
    });
  }

  /** 搜索关键词：去掉季标记后的原始片名（保留大小写，供源侧搜索用） */
  private seriesKeyword(): string {
    let s = this.movie.name;
    s = s.replace(/第[一二三四五六七八九十0-9]+[季部辑]/g, '');
    s = s.replace(/season\s*[0-9]+/gi, '');
    s = s.replace(/(^|[^a-z0-9])s\s*[0-9]{1,2}($|[^0-9a-z])/gi, '$1');
    return s.trim();
  }

  /** 切季：与换源同语义（改写 params 后就地重载详情） */
  switchSeason(ref: SeasonRef): void {
    if (this.params.siteKey === ref.siteKey && this.params.vodId === ref.vodId) {
      return;
    }
    Haptic.light();
    this.similar = [];
    this.params.siteKey = ref.siteKey;
    this.params.vodId = ref.vodId;
    const nm = new Movie();
    nm.vodId = ref.vodId;
    nm.name = ref.name;
    nm.siteKey = ref.siteKey;
    this.movie = Detail.toMovie(nm, 'season');
    this.groups = [];
    this.syncEpDs();
    this.fetchDetail();
  }

  /** 选集网格数据源同步：groups/curGroup 变化后必须调用，否则网格内容不更新 */
  private syncEpDs(): void {
    const g = this.curGroup >= 0 && this.curGroup < this.groups.length ? this.groups[this.curGroup] : null;
    this.epDs.replaceAll(g !== null ? g.episodes : []);
    this.epCount = g !== null ? g.episodes.length : 0;
  }

  /**
   * 选集网格列模板：**只有一集时用单列**，让那一个按钮横向拉满、与上方内容左右对齐
   * （用户 2026-10-16）；其余集数维持一行 4 列。
   * ※ 注意：此前试过的"≤2 个放大居中"已被用户否决，这里**只**处理"恰好 1 集"。
   */
  private epColumns(): string {
    return this.epCount === 1 ? '1fr' : '1fr 1fr 1fr 1fr';
  }

  /** 当前是否选中该季（按实际 siteKey+vodId 比对，最可靠） */
  isCurSeason(s: SeasonRef): boolean {
    return s.siteKey === this.params.siteKey && s.vodId === this.params.vodId;
  }

  // 相似推荐：同分类候选池（第一页，最多 40 条）+ 相似度打分排序后取前 12。
  // 打分维度（加权）：演员/导演重合 +3、同年 +3 / 年份差 ≤2 +2、地区一致 +2、类型一致 +2；
  // 全部无法判定时回退候选原始顺序（同分类本身即为合理基线）
  async loadSimilar(): Promise<void> {
    this.similar = [];
    const tid = Safe.str(this.movie.typeId);
    if (tid.length === 0) {
      return;
    }
    try {
      const site = AppState.findSite(this.movie.siteKey);
      if (site === null) {
        return;
      }
      const vp = await CmsApi.list(site, tid, 1);
      const cur = this.movie;
      const curYear = Detail.parseYear(Safe.str(cur.year));
      const curNames = Detail.nameSet(`${Safe.str(cur.actor)}/${Safe.str(cur.director)}`);
      const pool: Movie[] = [];
      const scores: number[] = [];
      for (let i = 0; i < vp.list.length && pool.length < 40; i++) {
        const m = vp.list[i];
        if (m.vodId === cur.vodId) {
          continue;
        }
        pool.push(m);
        scores.push(Detail.similarity(cur, curYear, curNames, m));
      }
      const idx: number[] = [];
      for (let i = 0; i < pool.length; i++) {
        idx.push(i);
      }
      idx.sort((a: number, b: number) => scores[b] - scores[a]);
      const out: Movie[] = [];
      for (let i = 0; i < idx.length && out.length < 12; i++) {
        out.push(pool[idx[i]]);
      }
      this.similar = out;
    } catch (e) {
      Logger.info(TAG, `similar skip: ${Safe.errMsg(e)}`);
    }
  }

  private static parseYear(s: string): number {
    const y = parseInt(s);
    return isNaN(y) ? 0 : y;
  }

  // 演员/导演名字集合（逗号/顿号/斜杠/空格分隔；ArkTS 无正则字面量，用替换法）
  private static nameSet(s: string): string[] {
    const norm = s.split('，').join(',').split('、').join(',').split('/').join(',').split(' ').join(',');
    const parts = norm.split(',');
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i].trim();
      if (p.length > 0) {
        out.push(p);
      }
    }
    return out;
  }

  private static similarity(cur: Movie, curYear: number, curNames: string[], m: Movie): number {
    let s = 0;
    const area = Safe.str(cur.area);
    if (area.length > 0 && Safe.str(m.area) === area) {
      s += 2;
    }
    const y = Detail.parseYear(Safe.str(m.year));
    if (curYear > 0 && y > 0) {
      const d = curYear > y ? curYear - y : y - curYear;
      if (d === 0) {
        s += 3;
      } else if (d <= 2) {
        s += 2;
      }
    }
    const tn = Safe.str(cur.typeName);
    if (tn.length > 0 && Safe.str(m.typeName) === tn) {
      s += 2;
    }
    if (curNames.length > 0) {
      const names = Detail.nameSet(`${Safe.str(m.actor)}/${Safe.str(m.director)}`);
      for (let i = 0; i < names.length; i++) {
        if (curNames.indexOf(names[i]) >= 0) {
          s += 3;
          break;
        }
      }
    }
    return s;
  }

  // 当前正在使用的源名（顶栏展示 + 换源面板"当前源"行；源已删/找不到时回退 key）
  curSiteName(): string {
    const site = AppState.findSite(this.movie.siteKey);
    if (site !== null && site.name.length > 0) {
      return site.name;
    }
    return this.movie.siteKey.length > 0 ? this.movie.siteKey : '未知源';
  }

  // 换源候选（过滤掉与当前源重复的条目）：
  // 复用旧搜索结果「换源后再点换源」时，当前源可能还留在旧列表里——
  // 面板顶部已有独立的"当前源"行，候选区不再重复展示它
  private srcHitsShown(): SourceHit[] {
    const cur = this.movie.siteKey;
    const out: SourceHit[] = [];
    for (let i = 0; i < this.srcHits.length; i++) {
      if (this.srcHits[i].site.key !== cur) {
        out.push(this.srcHits[i]);
      }
    }
    return out;
  }

  // 换源入口：搜索进行中或已有本轮结果 → 直接打开面板复用；否则开新一轮搜索。
  // ★此前每次点"换源"都取消旧搜索从零重来（JS 蜘蛛串行，全量要 1~3 分钟），
  // 用户等不及反复重开就永远看不到完整结果——"每次搜的不是全的"的主因
  openSrcSheet(): void {
    if (this.srcSearching) {
      this.showSrcSheet = true;
      return;
    }
    const name = Safe.str(this.movie.name);
    if (this.srcForName.length > 0 && (this.srcHits.length > 0 || this.srcDone > 0) &&
      Detail.matchName(this.srcForName, name)) {
      this.showSrcSheet = true; // 同一部片：复用本轮结果（换源后片名可能带后缀，用归一化匹配判断）
      return;
    }
    this.startSrcSearch();
  }

  // 全量换源搜索：只搜"可运行且未判失败"的源（不支持的类/置底源跳过并计数），
  // 分批并发、逐源上报进度；片名匹配做归一化双向包含
  async startSrcSearch(): Promise<void> {
    const name = Safe.str(this.movie.name);
    if (name.length === 0) {
      return;
    }
    const seq = ++this.srcSeq;
    this.showSrcSheet = true;
    this.srcSearching = true;
    this.srcHits = [];
    this.hitProbeQueue = []; // 旧队列丢弃（在途回调只更新已移除的对象，无副作用）
    this.srcDone = 0;
    this.srcSkipped = 0;
    this.srcForName = name;
    const sites: Site[] = [];
    for (let i = 0; i < AppState.sites.length; i++) {
      const s = AppState.sites[i];
      if (!s.searchable || s.key === this.movie.siteKey) {
        continue;
      }
      if (!s.runnable || AppState.isSiteDemoted(s.key)) {
        this.srcSkipped++; // 架构不支持 / 探测失败的源：不浪费时间
        continue;
      }
      sites.push(s);
    }
    this.srcTotal = sites.length;
    // ★逐源即时上屏（用户 2026-11-13 定稿）：不用"分批 await"，改并发池——
    //   任何源一命中就追加一行立即显示，集数/清晰度由后台队列逐项补全，
    //   绝不等到全部源检测完才出列表。
    const batch: number = 6; // 搜索并发数
    let launched = 0;
    const worker = async (): Promise<void> => {
      while (launched < sites.length) {
        if (seq !== this.srcSeq) {
          return;
        }
        const idx = launched;
        launched++;
        await this.searchSourceOne(sites[idx], name, seq);
      }
    };
    const workers: Promise<void>[] = [];
    const n = Math.min(batch, sites.length);
    for (let i = 0; i < n; i++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    if (seq === this.srcSeq) {
      this.srcSearching = false;
      Logger.info(TAG, `src search done: ${this.srcDone}/${this.srcTotal} hits=${this.srcHits.length} skipped=${this.srcSkipped}`);
    }
  }

  async searchSourceOne(site: Site, name: string, seq: number): Promise<void> {
    const t0 = Date.now();
    try {
      const vp = await CmsApi.search(site, name, 1);
      const cost = Date.now() - t0; // 搜索往返即源真实响应耗时，无需再单独 probe 一轮
      if (seq !== this.srcSeq) {
        return;
      }
      for (let i = 0; i < vp.list.length; i++) {
        const m = vp.list[i];
        if (Detail.matchName(name, m.name)) {
          const hit = new SourceHit();
          hit.site = site;
          hit.vodId = m.vodId;
          hit.name = m.name;
          hit.remarks = m.remarks;
          hit.probeMs = cost; // 延迟第一手：搜索实际耗时
          // 集数信息第一手：备注（搜索阶段就能拿到；探测后用真实集数校正）
          hit.epUpdated = MovieMeta.epUpdatedFromRemark(m.remarks);
          hit.done = /已完结|完结/.test(m.remarks);
          // ★搜索接口(videolist&wd=)本身就返回播放地址（实测含全集直链）：
          //   直接交给探测，省掉一次大 detail 请求（剧集 detail 可达数百 KB）
          hit.playFrom = m.playFrom;
          hit.playUrl = m.playUrl;
          this.srcHits = this.srcHits.concat([hit]);
          this.enqueueHitProbe(hit); // 只测清晰度（~2KB m3u8 头），不阻塞搜索
          break; // 每源只取第一条命中
        }
      }
    } catch (e) {
      // 单源失败忽略
    } finally {
      if (seq === this.srcSeq) {
        this.srcDone++;
      }
    }
  }

  // ===== 换源命中：清晰度/集数探测（并发上限 6，硬超时 8s，不阻塞搜索） =====

  private enqueueHitProbe(h: SourceHit): void {
    this.hitProbeQueue.push(h);
    this.pumpHitProbes();
  }

  private pumpHitProbes(): void {
    while (this.hitProbeActive < 6 && this.hitProbeQueue.length > 0) {
      const h = this.hitProbeQueue.shift();
      if (h === undefined) {
        return;
      }
      this.hitProbeActive++;
      // 只做一件事：用搜索已带回的播放地址读 m3u8 头（~2KB）。
      // 不再前置 CmsApi.probe（那会重发一次列表请求、把每个源拖慢一个超时档），
      // 也不再发 detail（播放地址搜索阶段就有）。
      QualityProbe.probePlay(h.site.key, h.vodId, h.playFrom, h.playUrl)
        .then((qi: QualityInfo) => {
          h.width = qi.width;
          h.height = qi.height;
          h.epCount = qi.epCount;
          this.srcHits = this.srcHits.slice(); // 逐行回填上屏
        })
        .catch(() => {
          // 探测失败不影响该行（集数用备注兜底、清晰度留空）
        })
        .then(() => {
          this.hitProbeActive--;
          this.pumpHitProbes();
        });
    }
  }

  /** 换源行集数文案：先集数后完结态（用户 2026-11-13 定稿）；单集（电影）不显示集数 */
  private hitEpLine(h: SourceHit): string {
    const n = h.epCount > 0 ? h.epCount : h.epUpdated;
    if (n > 1) {
      return h.done ? `第${n}集 · 已完结` : `更新至第${n}集`;
    }
    if (h.done) {
      return '已完结';
    }
    return ''; // 电影/单集：没有"更新到第几集"的概念
  }

  private hitLatencyText(h: SourceHit): string {
    if (h.probeMs === -2) {
      return '检测…';
    }
    if (h.probeMs < 0) {
      return '无响应';
    }
    return `${h.probeMs} ms`;
  }

  private hitLatencyColor(h: SourceHit): ResourceStr {
    if (h.probeMs === -2) {
      return $r('app.color.tv_text_faint');
    }
    if (h.probeMs < 0) {
      return $r('app.color.tv_red');
    }
    if (h.probeMs <= 500) {
      return $r('app.color.tv_green');
    }
    if (h.probeMs <= 1500) {
      return $r('app.color.tv_yellow');
    }
    return $r('app.color.tv_red');
  }

  // 片名归一化：全角转半角、去除空白与常见标点（跨源片名的括号/间隔符差异极大）
  private static normName(s: string): string {
    const puncts: string[] = [' ', '\t', '\r', '\n', '(', ')', '[', ']', '{', '}', '<', '>',
      '《', '》', '「', '」', '【', '】', '·', '•', '-', '_', '—', '.', ',', '!', '?', ';', ':',
      '\'', '"', '|', '/', '\\', '~', '`', '@', '#', '$', '%', '^', '&', '*', '+', '=',
      '，', '。', '！', '？', '；', '：', '、', '“', '”', '‘', '’', '…'];
    let out = '';
    for (let i = 0; i < s.length; i++) {
      const code = s.charCodeAt(i);
      let ch = s.charAt(i);
      if (code >= 0xFF01 && code <= 0xFF5E) {
        ch = String.fromCharCode(code - 0xFEE0); // 全角 ASCII → 半角
      } else if (code === 0x3000) {
        ch = ' ';
      }
      if (puncts.indexOf(ch) >= 0) {
        continue;
      }
      out += ch;
    }
    return out.toLowerCase();
  }

  // 片名匹配：归一化后相等，或双向包含（子串需 ≥4 字符，避免短名泛匹配）
  private static matchName(query: string, result: string): boolean {
    const q = Detail.normName(query);
    const r = Detail.normName(result);
    if (q.length === 0 || r.length === 0) {
      return false;
    }
    if (q === r) {
      return true;
    }
    if (r.indexOf(q) >= 0 || q.indexOf(r) >= 0) {
      return Math.min(q.length, r.length) >= 4;
    }
    return false;
  }

  // 搜索状态文案（面板头部）
  srcStatusText(): string {
    const skip: string = this.srcSkipped > 0 ? `，跳过 ${this.srcSkipped} 个不可用源` : '';
    if (this.srcSearching) {
      return `已搜 ${this.srcDone}/${this.srcTotal} 源，找到 ${this.srcHits.length} 个${skip}`;
    }
    if (this.srcTotal === 0) {
      return '没有可搜索的其他可用源';
    }
    return `搜索完成：${this.srcTotal} 个源中 ${this.srcHits.length} 个有片${skip}`;
  }

  // 应用换源：原页就地重载
  switchSource(hit: SourceHit): void {
    this.showSrcSheet = false;
    this.similar = [];
    this.params.siteKey = hit.site.key;
    this.params.vodId = hit.vodId;
    const nm = new Movie();
    nm.vodId = hit.vodId;
    nm.name = hit.name;
    nm.siteKey = hit.site.key;
    this.movie = Detail.toMovie(nm, 'switch');
    this.groups = [];
    this.syncEpDs();
    this.fetchDetail(true); // 换源：绕过 CMS 缓存，拿目标源的真实详情
  }

  // 收藏点亮：星标弹性放大 + 8 光点散射
  private fireStarBurst(): void {
    if (this.burstTimer >= 0) {
      clearTimeout(this.burstTimer);
    }
    this.burstP = 0;
    this.burstOn = true;
    this.getUIContext().animateTo({ duration: 480, curve: Curve.EaseOut }, () => {
      this.burstP = 1;
    });
    this.burstTimer = setTimeout(() => {
      this.burstOn = false;
      this.burstTimer = -1;
    }, 560);
  }

  play(idx: number): void {
    Haptic.light();
    if (this.curGroup < 0 || this.curGroup >= this.groups.length) {
      return;
    }
    const group = this.groups[this.curGroup];
    if (idx < 0 || idx >= group.episodes.length) {
      return;
    }
    const p = new PlayerParams();
    p.title = `${this.movie.name} · ${group.episodes[idx].name}`;
    p.url = group.episodes[idx].url;
    p.episodeIndex = idx;
    p.episodes = group.episodes;
    p.siteKey = this.movie.siteKey;
    p.vodId = this.movie.vodId;
    p.vodName = this.movie.name;
    p.groups = this.groups;
    p.groupIndex = this.curGroup;
    p.playFlag = group.from;
    p.poster = this.posterSrc(); // 系统播控媒体卡海报（源海报 → 豆瓣 → 百科）
    AppState.addHistory(this.movie);
    NavStack.push('Player', p);
  }

  // 续播提示：该片是否有观看记录（取时间戳最新的那一集，与集数圆点门槛一致）
  resumeText(): string {
    let total = 0;
    for (let g = 0; g < this.groups.length; g++) {
      total += this.groups[g].episodes.length;
    }
    // 电影（或单集内容）没有"第几集"概念：只提示进度，不提示集数
    const single: boolean = total <= 1 || MovieMeta.isMovieCategory(this.movie.typeName);
    const spot = AppState.getLatestResume(this.movie.siteKey, this.movie.vodId);
    if (spot === null || spot.positionMs < 5000) {
      return '';
    }
    return single
      ? `上次看到 ${fmtPos(spot.positionMs)}，点击继续播放`
      : `上次看到 第${spot.episodeIndex + 1}集 ${fmtPos(spot.positionMs)}，点击对应集继续`;
  }

  // 该集是否已有观看记录（与存储门槛一致，5 秒起存）：选集按钮右上角小圆点
  epHasProgress(idx: number): boolean {
    const key = `${this.movie.siteKey}_${this.movie.vodId}_${idx}`;
    return AppState.getResume(key) >= 5000;
  }

  // 当前集选中态：该片最新续播点对应的集（5 秒门槛与圆点一致；无记录返回 -1）
  curEpIdx(): number {
    const spot = AppState.getLatestResume(this.movie.siteKey, this.movie.vodId);
    if (spot === null || spot.positionMs < 5000) {
      return -1;
    }
    return spot.episodeIndex;
  }

  // 注意：不能用 get 访问器——ArkTS 转换会丢弃 struct 内的自定义 getter，运行时取到 undefined
  metaLine(): string {
    const parts: string[] = [];
    const t = Safe.str(this.movie.typeName);
    if (t.length > 0) {
      parts.push(t);
    }
    const y = Safe.str(this.movie.year);
    if (y.length > 0) {
      parts.push(y);
    }
    const a = Safe.str(this.movie.area);
    if (a.length > 0) {
      parts.push(a);
    }
    return parts.join(' / ');
  }

  // ---------- 集数一行（2026-11-13 用户定稿）：总集数 + 当前更新集数合并展示 ----------
  // 口径继承既有逻辑：总数优先豆瓣 episodesCount、其次源备注（全/共N集）；更新集数从
  // 源备注解析（更新至N集）；完结态并入同一行。非集数类备注（HD/TC）仍单独显示。

  /** 备注里的「更新至 N 集」；无则 0（解析统一走 MovieMeta） */
  private remarkUpdated(): number {
    return MovieMeta.epUpdatedFromRemark(this.movie.remarks);
  }

  /** 备注里的「全/共 N 集」或「N 集全」；无则 0（解析统一走 MovieMeta） */
  private remarkTotal(): number {
    return MovieMeta.epTotalFromRemark(this.movie.remarks);
  }

  /** 备注是否属于集数/完结类（这类不再单独占一行，统一并入集数行） */
  private remarkIsEpisodic(): boolean {
    return /[集话話期]|完结|连载|更新/.test(this.movie.remarks);
  }

  /** 集数行是否属于"状态类"（更新至/完结）：这类沿用旧备注样式（橙色 12fp） */
  private episodeIsStatus(): boolean {
    return this.remarkUpdated() > 0 || /已完结|完结/.test(this.movie.remarks);
  }

  /**
   * 集数一行文案：
   *   更新至 12 集 · 全 30 集（连载中，总数来自豆瓣或备注）
   *   全 30 集 · 已完结 / 全 30 集（完结或只有总数）
   *   更新至 8 集（只有更新数）/ 已完结（只有完结标记）
   * 空串 = 无任何集数信息，不渲染。
   */
  episodeLine(): string {
    const r = this.movie.remarks;
    const upd = this.remarkUpdated();
    let total = this.douban !== null ? this.douban.episodesCount : 0;
    if (total <= 0) {
      total = this.remarkTotal();
    }
    const done = /已完结|完结/.test(r);
    if (upd > 0) {
      if (total > 0 && upd < total) {
        return `更新至 ${upd} 集 · 全 ${total} 集`;
      }
      if (total > 0) {
        return `全 ${total} 集`;
      }
      return `更新至 ${upd} 集`;
    }
    if (total > 0) {
      return done ? `全 ${total} 集 · 已完结` : `全 ${total} 集`;
    }
    return done ? '已完结' : '';
  }

  // 演职人员拆分为独立名字（豆瓣补全的「、」与源方「,/，」都能拆），用于 chip 排版。
  // 部分源用空格分隔中文名（"张三 李四"）：逗号系拆完仍是单段且中日韩字符过半时，
  // 再按空格二次拆分——西文名（Tom Hanks）拉丁字符为主则保持完整
  private personList(raw: string): string[] {
    const out: string[] = [];
    if (raw.trim().length === 0) {
      return out;
    }
    const addName = (t: string): void => {
      const v = t.trim();
      if (v.length > 0 && out.indexOf(v) < 0 && out.length < 12) {
        out.push(v);
      }
    };
    const parts = raw.split(/[,，、;；/]+/);
    for (let i = 0; i < parts.length; i++) {
      const part = parts[i].trim();
      if (part.length === 0) {
        continue;
      }
      if (part.indexOf(' ') >= 0 && Detail.cjkRatio(part) > 0.5) {
        const subs = part.split(/\s+/);
        for (let j = 0; j < subs.length; j++) {
          addName(subs[j]);
        }
      } else {
        addName(part);
      }
    }
    return out;
  }

  private actorList(): string[] {
    return this.personList(this.movie.actor);
  }

  // 中日韩字符占"文字类字符"的比例（判空格分隔是否为中文名场景）
  private static cjkRatio(text: string): number {
    let cjk = 0;
    let total = 0;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i);
      const isCjk = (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)
        || (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF);
      const isLetter = isCjk || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
      if (isLetter) {
        total++;
        if (isCjk) {
          cjk++;
        }
      }
    }
    return total > 0 ? cjk / total : 0;
  }

  // 非中文标题检测：含假名/谚文，或汉字占文字比 <0.5（西文标题）→ 需要翻译
  private static nameNeedsTranslate(name: string): boolean {
    let han = 0;
    let kana = 0;
    let hangul = 0;
    let total = 0;
    for (let i = 0; i < name.length; i++) {
      const c = name.charCodeAt(i);
      const isHan = (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF);
      const isKana = (c >= 0x3040 && c <= 0x30FF) || (c >= 0x31F0 && c <= 0x31FF);
      const isHangul = c >= 0xAC00 && c <= 0xD7AF;
      const isLatin = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
      if (isHan || isKana || isHangul || isLatin) {
        total++;
        if (isHan) {
          han++;
        }
        if (isKana) {
          kana++;
        }
        if (isHangul) {
          hangul++;
        }
      }
    }
    if (total === 0) {
      return false; // 纯符号/数字：不翻
    }
    if (kana > 0 || hangul > 0) {
      return true; // 日/韩文标题
    }
    return han / total < 0.5;
  }

  // 非中文标题翻译：译文以小字显示在原名下方（不改动原标题的显示）
  async tryTranslateName(): Promise<void> {
    const seq = ++this.nameSeq;
    this.nameTrans = '';
    if (!AppState.introTranslate()) {
      return; // 与简介翻译共用开关
    }
    const name = Safe.str(this.movie.name);
    if (name.length === 0 || !Detail.nameNeedsTranslate(name)) {
      return;
    }
    const out = await TranslateApi.translate(name, MovieMeta.langOf(name));
    if (seq !== this.nameSeq || out.length === 0 || out === name) {
      return;
    }
    this.nameTrans = out;
  }

  @Builder
  SrcSheetBuilder() {
    Column({ space: 10 }) {
      if (this.douban !== null && this.douban.rating > 0) {
        // 影片级豆瓣信息（各源相同，供换源时参考质量）
        Row({ space: 8 }) {
          Text('豆瓣')
            .fontSize(10)
            .fontColor($r('app.color.tv_primary'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor('#26FF6A00')
            .borderRadius(6)
          Text(`${this.douban.rating.toFixed(1)}`)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.tv_primary'))
          Text(this.douban.ratingCount >= 10000
            ? `${(this.douban.ratingCount / 10000).toFixed(1)}万人评过`
            : `${this.douban.ratingCount}人评过`)
            .fontSize(11)
            .fontColor($r('app.color.tv_text_sub'))
        }
        .width('100%')
      }
      // 搜索进度/完成态行：让"全量搜索"的预期可见；完成后可显式重新搜索
      Row({ space: 8 }) {
        if (this.srcSearching) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color($r('app.color.tv_primary'))
        }
        Text(this.srcStatusText())
          .fontSize(11)
          .fontColor($r('app.color.tv_text_sub'))
          .layoutWeight(1)
          .maxLines(2)
        if (!this.srcSearching && (this.srcDone > 0 || this.srcHits.length > 0)) {
          Text('重新搜索')
            .fontSize(11)
            .fontColor($r('app.color.tv_primary'))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .backgroundColor($r('app.color.tv_bg_card'))
            .borderRadius(11)
            .onClick(() => {
              this.startSrcSearch();
            })
        }
      }
      .width('100%')

      // ★当前正在使用的源（常显 + 勾选标识）：搜索会跳过当前源，因此它不依赖搜索结果，
      //   独立成行置于候选列表上方——打开面板即可确认"现在用的是哪个源"
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(this.curSiteName())
              .fontSize(14)
              .fontColor($r('app.color.tv_primary'))
              .maxLines(1)
            Text('当前使用')
              .fontSize(9)
              .fontColor($r('app.color.tv_primary'))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .backgroundColor('#26FF6A00')
              .borderRadius(7)
          }
          Text(this.movie.name.length > 0 ? this.movie.name : '正在使用')
            .fontSize(11)
            .fontColor($r('app.color.tv_text_sub'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Image($r('app.media.ic_check'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.tv_primary'))
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(Theme.RADIUS_SM)
      .backgroundColor('#1AFF6A00')
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
      .accessibilityText('收藏')
      .onClick(() => {
        this.showSrcSheet = false; // 点击自身：收起面板（已是当前源，无切换动作）
      })

      if (this.srcSearching && this.srcHits.length === 0) {
        Column({ space: 10 }) {
          LoadingProgress().width(36).height(36).color($r('app.color.tv_primary'))
          Text('正在逐个搜索其他源…').fontSize(13).fontColor($r('app.color.tv_text_sub'))
        }
        .width('100%')
        .padding({ top: 40 })
      } else if (this.srcHits.length === 0) {
        Text(this.srcTotal === 0 ? '没有可搜索的其他可用源' : `已在 ${this.srcTotal} 个源中搜索，未找到片名匹配`)
          .fontSize(13)
          .fontColor($r('app.color.tv_text_sub'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 50 })
      } else {
        List({ space: 6 }) {
          ForEach(this.srcHitsShown(), (h: SourceHit) => {
            ListItem() {
              Row({ space: 10 }) {
                Column({ space: 3 }) {
                  Text(h.site.name)
                    .fontSize(14)
                    .fontColor($r('app.color.tv_primary'))
                    .maxLines(1)
                  Text(h.name + (this.hitEpLine(h).length > 0 ? ` · ${this.hitEpLine(h)}` : ''))
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_sub'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                // 实测分辨率（m3u8 master 的 RESOLUTION，宽×高原样显示；未知则不显示，绝不按备注猜）
                if (h.width > 0 && h.height > 0) {
                  Text(`${h.width}×${h.height}`)
                    .fontSize(10)
                    .fontColor($r('app.color.tv_text_sub'))
                    .maxLines(1)
                }

                Text(this.hitLatencyText(h))
                  .fontSize(11)
                  .fontColor(this.hitLatencyColor(h))
                  .maxLines(1)

                Image($r('app.media.ic_chevron_down'))
                  .width(14)
                  .height(14)
                  .rotate({ angle: -90 })
                  .fillColor($r('app.color.tv_text_faint'))
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .borderRadius(Theme.RADIUS_SM)
              .backgroundColor($r('app.color.tv_bg'))
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
              .accessibilityText('展开简介')
              .onClick(() => {
                this.switchSource(h);
              })
            }
          }, (h: SourceHit) => `${h.site.key}_${h.vodId}_${h.probeMs}_${h.width}x${h.height}_${h.epCount}`)
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .height('100%')
    .padding(16)
  }

  build() {
    NavDestination() {
    Stack() {
      // 氛围背景：海报模糊放大层（固定不动——视差上移会让下缘露出版面底色，用户实测反馈；
      // 滚动只调透明度，不调位置 + 渐变融入页面色）
      if (this.backdropSrc().length > 0) {
        Column() {
          Image(this.backdropSrc())
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .blur(70)
        }
        .width('100%')
        .height('100%')
        .clip(true)
        .opacity(this.scrollY > 500 ? 0.1 : 0.3)

        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 180,
            colors: [[$r('app.color.tv_bg_alpha0'), 0], [$r('app.color.tv_bg'), 0.5]]
          })
      }

      // ★顶部渐隐遮罩已按用户要求**移除**（2026-10-16："整个 APP 顶部盖在海报上的遮罩不需要"）：
      //   顶栏按钮自带毛玻璃托底，无需整条面纱压暗海报。
      Column() {
      // 顶栏
      Row({ space: 6 }) {
        Button() {
          Image($r('app.media.ic_back'))
            // ★去底色、保持纯 icon 样式（用户 2026-10-16）；字形 24/框架 44 与换源、收藏对齐
            .width(24)
            .height(24)
            .fillColor($r('app.color.tv_glass_txt'))
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .width(44)
        .height(44)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText('返回')
        .onClick(() => {
          NavStack.pop();
        })

        Text(this.movie.name.length > 0 ? this.movie.name : '详情')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.tv_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        // ★顶部"当前源"胶囊已按用户要求移除（2026-10-16：详情页上方不需要展示当前源）；
        //   换源入口保留为右侧的「换源」按钮（打开同一个换源面板），面板内可见各源与命中延迟。

        // ★「换源」改为**图标钮**（用户 2026-10-16；⇄ 双向箭头）：框架 44×44、字形 24×24，
        //   与返回/收藏完全对齐；★颜色与另两个图标一致（用户："换源的按钮应该是白色"）——
        //   用同一个自适应前景色：深色主题=纯白、浅色主题=深色
        Button() {
          Image($r('app.media.ic_switch_source'))
            .width(24)
            .height(24)
            .fillColor($r('app.color.tv_glass_txt'))
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .width(44)
        .height(44)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText('换源')
        .onClick(() => {
          this.openSrcSheet();
        })

        Button() {
          Stack() {
            // ★两态都用**实心五角星**（用户 2026-10-16）：未选中=白、选中=主色橙，只变色不变形
            Image($r('app.media.ic_star_filled'))
              .width(24)
              .height(24)
              .fillColor(this.fav ? $r('app.color.tv_primary') : $r('app.color.tv_glass_txt'))
              .scale(this.fav ? { x: 1.12, y: 1.12 } : { x: 1, y: 1 })
              .animation({ curve: curves.springMotion(0.4, 0.8) })
            if (this.burstOn) {
              ForEach([0, 1, 2, 3, 4, 5, 6, 7], (i: number) => {
                Circle()
                  .width(5)
                  .height(5)
                  .fill($r('app.color.tv_primary'))
                  .opacity(1 - this.burstP)
                  .translate({
                    x: Math.cos(Math.PI * 2 * i / 8) * 26 * this.burstP,
                    y: Math.sin(Math.PI * 2 * i / 8) * 26 * this.burstP
                  })
              }, (i: number) => `${i}`)
            }
          }
        }
        .type(ButtonType.Circle)
        // ★去底色、保持纯 icon 样式（用户 2026-10-16）
        .backgroundColor(Color.Transparent)
        .width(44)
        .height(44)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText(this.fav ? '取消收藏' : '收藏')
        .onClick(() => {
          // ★防御性加固（2026-10-16 用户报"取消收藏后闪退"）：收藏读写/震动/动画任何一步出异常
          //   都只记日志 + 轻提示，绝不把异常抛到 UI 线程导致闪退；异常信息留给 hilog 定位。
          try {
            this.fav = AppState.toggleFavorite(this.movie,
              this.douban !== null ? this.douban.rating : 0);
            Haptic.medium();
            if (this.fav) {
              this.fireStarBurst();
            }
          } catch (e) {
            Logger.error('Detail', `toggleFavorite fail: ${(e as Error).message}`);
            Toast.info(this.fav ? '取消收藏失败' : '收藏失败');
          }
        })
      }
      .width('100%')
      .height(50)
      .padding({ left: 8, right: 8 })

      if (this.loading) {
        SkeletonDetail()
      } else if (this.error.length > 0) {
        StatusView({
          icon: $r('app.media.ic_warning'),
          title: '加载失败',
          detail: this.error,
          actionLabel: '重试',
          onAction: () => {
            this.fetchDetail();
          }
        })
      } else {
        Scroll() {
          Column({ space: 14 }) {
            // 头部信息
            Row({ space: 14 }) {
              if (this.posterSrc().length > 0) {
                Image(this.posterSrc())
                  .width(112)
                  .height(152)
                  .borderRadius(Theme.RADIUS)
                  .objectFit(ImageFit.Cover)
                  .backgroundColor($r('app.color.tv_bg_card'))
                  .scale({ x: this.headerIn ? 1 : 1.15, y: this.headerIn ? 1 : 1.15 })
                  .opacity(this.headerIn ? 1 : 0)
                  .animation({ duration: 460, curve: Curve.Friction })
              } else {
                // ★占位图（2026-10-17 换）：ic_movie 看着像"播放键"，见 PosterImage 同处注释
                Image($r('app.media.ic_poster_ph'))
                  .width(44)
                  .height(44)
                  .fillColor($r('app.color.tv_text_faint'))
                  .width(112)
                  .height(152)
                  .borderRadius(Theme.RADIUS)
                  .backgroundColor($r('app.color.tv_bg_card'))
              }

              Column({ space: 7 }) {
                // ★节目名已删（用户 2026-10-16：与顶栏标题重复，保留顶栏即可）；
                //   译文行保留（它是另一种语言的片名，不是重复信息）
                // 非中文标题的译文：小字显示，不改动原标题
                if (this.nameTrans.length > 0) {
                  Text(this.nameTrans)
                    .fontSize(12)
                    .fontColor($r('app.color.tv_text_faint'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                if (this.metaLine().length > 0) {
                  Text(this.metaLine())
                    .fontSize(12)
                    .fontColor($r('app.color.tv_text_sub'))
                }
                // 备注：只保留非集数类（如画质标记 HD/TC）——集数/完结信息统一并入下方「集数行」
                if (this.movie.remarks.length > 0 && !this.remarkIsEpisodic()) {
                  Text(this.movie.remarks)
                    .fontSize(12)
                    .fontColor($r('app.color.tv_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                // ★多评分渠道融入头部（用户 2026-11-13 定稿）：替换原「豆瓣 8.7 · N人评过」行——
                //   不单独开板块、不加药丸底色，直接 icon+分数；有就显示没有不显示，全空整行不渲染。
                if (this.ratings.hasAny()) {
                  Flex({ wrap: FlexWrap.Wrap }) {
                    if (this.ratings.douban.length > 0) {
                      this.RatingChip($r('app.media.ic_rate_douban'), this.ratings.douban, '豆瓣', 18);
                    }
                    if (this.ratings.imdb.length > 0) {
                      this.RatingChip($r('app.media.ic_rate_imdb'), this.ratings.imdb, 'IMDb', 39.6);
                    }
                    if (this.ratings.trakt.length > 0) {
                      this.RatingChip($r('app.media.ic_rate_trakt'), this.ratings.trakt, 'Trakt', 18);
                    }
                    if (this.ratings.rtCritics.length > 0) {
                      this.RatingChip($r('app.media.ic_rate_tomato'), this.ratings.rtCritics, '烂番茄影评人', 17.3);
                    }
                    if (this.ratings.rtAudience.length > 0) {
                      this.RatingChip($r('app.media.ic_rate_popcorn'), this.ratings.rtAudience, '烂番茄观众', 15);
                    }
                  }
                  .width('100%')
                }
                if (this.douban !== null && this.douban.pubdateText.length > 0) {
                  Text(`上映/首播：${this.douban.pubdateText}`)
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_sub'))
                }
                // ★集数一行（用户 2026-11-13 定稿）：总集数 + 当前更新集数合并、样式统一。
                //   口径继承既有逻辑：总数优先豆瓣 episodesCount，其次源备注（全/共N集）；
                //   更新集数从源备注解析（更新至N集）；完结态并入同一行。
                if (this.episodeLine().length > 0) {
                  Text(this.episodeLine())
                    .fontSize(this.episodeIsStatus() ? 12 : 11)
                    .fontColor(this.episodeIsStatus() ? $r('app.color.tv_primary') : $r('app.color.tv_text_sub'))
                }
                if (this.movie.director.length > 0) {
                  Text(`导演：${this.movie.director}`)
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_sub'))
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                // ★匹配度（用户 2026-11-13）：海报右侧信息的**最后一栏**；
                //   完全匹配（matchLevel=2）不显示，其余显示「匹配度：高/低」。
                if (this.douban !== null && this.douban.matchLevel < 2) {
                  Text(`匹配度：${this.douban.matchLevel >= 1 ? '高' : '低'}`)
                    .fontSize(9)
                    .fontColor($r('app.color.tv_text_faint'))
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: 14, right: 14 })
            .transition(EnterAnim.rise(50))

            // 主演：chip 流（横向空间大，名字独立成块易区分）；无数据时板块常驻并说明
            Column({ space: 6 }) {
              Text('主演')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.tv_text'))
              if (this.actorList().length > 0) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.actorList(), (name: string) => {
                    Text(name)
                      .fontSize(11)
                      .fontColor($r('app.color.tv_text_sub'))
                      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                      .backgroundColor($r('app.color.tv_bg_card'))
                      .borderRadius(11)
                      .margin({ right: 8, bottom: 8 })
                  }, (name: string) => name)
                }
                .width('100%')
              } else {
                Text('该视频暂无主演信息')
                  .fontSize(12)
                  .fontColor($r('app.color.tv_text_faint'))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding({ left: 14, right: 14 })
            .transition(EnterAnim.rise(120))

            // 简介（无内容时板块常驻并说明）
            // ★间距（用户 2026-10-16）：主演 chip 自身带 8vp 底距 + 父 Column space 14 已足够，
            //   原先额外加的 `margin({top: 10})` 让"最后一行主演 → 简介"出现 ~32vp 的大缝，
            //   已去掉，恢复为正常板块间距。
            Column({ space: 6 }) {
              Text('简介')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.tv_text'))
              if (this.introDisplay().length > 0) {
                Text(this.introDisplay())
                  .fontSize(12)
                  .fontColor($r('app.color.tv_text_sub'))
                  .lineHeight(18)
                  .maxLines(this.briefOpen ? 100 : 3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.introSource.length > 0) {
                  Text(this.introSource)
                    .fontSize(10)
                    .fontColor($r('app.color.tv_text_faint'))
                }
                if (this.briefOverflow) {
                  Text(this.briefOpen ? '收起 ▴' : '展开 ▾')
                    .fontSize(11)
                    // ★用户 2026-10-16：改白色（用自适应前景色：深色主题=白、浅色主题=深）
                    .fontColor($r('app.color.tv_text'))
                    // ★不要加内边距（用户 2026-10-16 反馈）：
                    //   加了上下 6vp 后，"简介末行→展开"= 6(Column space)+6 = 12vp、
                    //   "展开→选集"= 6+14(父 space) = 20vp，两处都显得空。
                    //   去掉后由 Column 的 space(6) 与父 Column 的 space(14) 自然决定，节奏与其他区块一致。
                    .padding({ bottom: 0 })
                    .onClick(() => {
                      this.briefOpen = !this.briefOpen;
                    })
                }
              } else {
                Text('该视频暂无简介内容')
                  .fontSize(12)
                  .fontColor($r('app.color.tv_text_faint'))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding({ left: 14, right: 14 })
            .transition(EnterAnim.rise(180))

            // 续播提示（选集菜单上方）
            if (this.resumeText().length > 0) {
              Text(this.resumeText())
                .fontSize(12)
                .fontColor($r('app.color.tv_primary'))
                .width('100%')
                .padding({ left: 14, right: 14 })
                .transition(EnterAnim.rise(210)) // 与相邻区块（180/240）错峰一致
            }

            // 播放列表
            if (this.groups.length === 0) {
              Text('该影片没有可播放的剧集')
                .fontSize(13)
                .fontColor($r('app.color.tv_text_sub'))
                .padding({ left: 14, top: 10 })
            } else {
              Column({ space: 10 }) {
                // 季切换（仅多季时显示）：由聚合首页带入，或后台跨源搜索补齐
                if (this.seasons.length > 1) {
                  Scroll() {
                    // ★width('100%') + justifyContent(FlexAlign.Start)：Scroll 的内容
                    // 默认按视口居中，整行 chip 会被推到偏右（实测从 x=483 起，应为 42）
                    Row({ space: 8 }) {
                      ForEach(this.seasons, (s: SeasonRef) => {
                        Text(s.label)
                          .fontSize(12)
                          .fontColor(this.isCurSeason(s) ? $r('app.color.tv_primary') : $r('app.color.tv_text_sub'))
                          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                          .backgroundColor(this.isCurSeason(s)
                            ? $r('app.color.tv_bg_card_hover') : $r('app.color.tv_bg_card'))
                          .borderRadius(14)
                          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                          .animation({ duration: 180, curve: Curve.EaseInOut })
                          .onClick(() => {
                            this.switchSeason(s);
                          })
                      }, (s: SeasonRef) => `season_${s.season}`)
                    }
                    .width('100%')
                    .justifyContent(FlexAlign.Start)
                    .padding({ left: 14, right: 14 })
                    .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .width('100%')
                }

                if (this.groups.length > 1) {
                  Scroll() {
                    // 与季切换同样处理：占满 + 左对齐，避免线路名整行偏右
                    Row({ space: 8 }) {
                      ForEach(this.groups, (g: PlayGroup, gi: number) => {
                        Text(g.from)
                          .fontSize(12)
                          .fontColor(this.curGroup === gi ? $r('app.color.tv_primary') : $r('app.color.tv_text_sub'))
                          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                          .backgroundColor(this.curGroup === gi ? $r('app.color.tv_bg_card_hover') : $r('app.color.tv_bg_card'))
                          .borderRadius(14)
                          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                          .animation({ duration: 180, curve: Curve.EaseInOut })
                          .onClick(() => {
                            this.curGroup = gi;
                            this.syncEpDs();
                          })
                      }, (g: PlayGroup) => g.from)
                    }
                    .width('100%')
                    .justifyContent(FlexAlign.Start)
                    .padding({ left: 14, right: 14 })
                    .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .width('100%')
                }

                // 选集网格：与播放页选集面板一致——一行 4 列（等分、间距 8、圆角/选中态对齐）。
                // 早前做过「≤2 个选项放大居中」，实测不如统一 4 列好认，已撤回（用户要求还原）。
                Grid() {
                  LazyForEach(this.epDs, (ep: Episode, idx: number) => {
                    GridItem() {
                      Stack({ alignContent: Alignment.TopEnd }) {
                        Text(ep.name)
                          .fontSize(12)
                          .fontWeight(idx === this.curEpIdx() ? FontWeight.Medium : FontWeight.Normal)
                          .fontColor(idx === this.curEpIdx()
                            ? $r('app.color.tv_primary') : $r('app.color.tv_text'))
                          .textAlign(TextAlign.Center)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width('100%')
                          .height(36)
                          .backgroundColor(idx === this.curEpIdx()
                            ? $r('app.color.tv_bg_card_hover') : $r('app.color.tv_bg_card'))
                          .borderRadius(Theme.RADIUS_SM)
                          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
                          .onClick(() => {
                            this.play(idx);
                          })
                        // "看过的集"标记：右上角小圆点
                        if (this.epHasProgress(idx)) {
                          Circle()
                            .width(6)
                            .height(6)
                            .fill('#FF8A3D')
                            .margin({ top: 5, right: 5 })
                        }
                      }
                    }
                  }, (ep: Episode, idx: number) => `${idx}_${ep.url}_${idx === this.curEpIdx() ? 1 : 0}_${this.epHasProgress(idx) ? 1 : 0}`)
                }
                .width('100%')
                .columnsTemplate(this.epColumns()) // 单集 → 单列拉满；多集 → 一行 4 列
                .columnsGap(8)
                .rowsGap(8)
                .padding({ left: 14, right: 14 })
              }
              // ★占满 + 左对齐（这才是根因）：Column 默认宽度包裹内容、子元素水平居中，
              // 会把「季切换 / 线路切换 / 选集网格」整体推到中间 ——
              // 用户报障「季数切换要居左」；注意集数网格有 width('100%') 才没被带偏
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              // ★与下方"相似推荐"多留 10vp（用户 2026-10-16：选集按钮离标题太近）
              //   —— 网格单元的底色让 14vp 看起来更挤；合计 24vp 与整页节奏相称
              .margin({ bottom: 10 })
              .transition(EnterAnim.rise(240))
            }

            // 相似推荐
            if (this.similar.length > 0) {
              Column({ space: 8 }) {
                Text('相似推荐')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.tv_text'))
                  .width('100%')
                  .padding({ left: 14 })
                Scroll() {
                  Row({ space: 10 }) {
                    ForEach(this.similar, (m: Movie) => {
                      Column() {
                        if (m.pic.length > 0) {
                          Image(m.pic)
                            .width(100)
                            .height(134)
                            .borderRadius(Theme.RADIUS)
                            .objectFit(ImageFit.Cover)
                            .backgroundColor($r('app.color.tv_bg_card'))
                        } else {
                          // ★占位图（2026-10-17 换）：ic_movie 看着像"播放键"，见 PosterImage 同处注释
                          Image($r('app.media.ic_poster_ph'))
                            .width(30)
                            .height(30)
                            .fillColor($r('app.color.tv_text_faint'))
                            .width(100)
                            .height(134)
                            .borderRadius(Theme.RADIUS)
                            .backgroundColor($r('app.color.tv_bg_card'))
                        }
                        Text(m.name)
                          .fontSize(11)
                          .fontColor($r('app.color.tv_text'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .margin({ top: 5 })
                          .width(100)
                      }
                      .onClick(() => {
                        const nm = Detail.toMovie(m, 'similar');
                        this.params.siteKey = nm.siteKey;
                        this.params.vodId = nm.vodId;
                        this.movie = nm;
                        this.groups = [];
                        this.syncEpDs();
                        this.similar = [];
                        this.fetchDetail();
                      })
                    }, (m: Movie) => `${m.siteKey}_${m.vodId}`)
                  }
                  .padding({ left: 14, right: 14 })
                  .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
                .width('100%')
              }
              .width('100%')
              .transition(EnterAnim.rise(300))
            }
          }
          .padding({ top: 8, bottom: 12 + this.safeBottom })
          .constraintSize({ minHeight: '100%' }) // 内容不足一屏时也占满，避免 Scroll 垂直居中（对齐 Mine 页同款修法）
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .onScroll((x: number, y: number) => {
          this.scrollY = y;
        })
      }
      }
      // 沉浸式：海报虚化层铺到状态栏下方，内容列自行避让状态栏
      // （safeTop padding 原先挂在 Stack 上，会把氛围背景裁出状态栏纯色块）
      // ★必须撑满（勿删）：主列缺 height 时，内容不足一屏（换源/加载中的骨架屏较矮）会被
      //   Stack（默认垂直居中）整体居中——顶栏与返回按钮闪现到屏幕中部，加载完成后才"跳"回顶部
      //   （用户报障"换源时标题/返回从中间跳向上方"的根因）
      .width('100%')
      .height('100%')
      .padding({ top: this.safeTop })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.tv_bg'))
    .bindSheet($$this.showSrcSheet, this.SrcSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      showClose: true,
      backgroundColor: $r('app.color.tv_bg'),
      title: { title: '换源（按片名匹配）' }
    })
    }
    .hideTitleBar(true)
    // 全局对话框打开时，返回键只关对话框（宿主挂在 Index 顶层，收不到 NavDestination 返回事件）
    .onBackPressed(() => {
      if (DialogCenter.isOpen()) {
        DialogCenter.close();
        return true;
      }
      return false;
    })
    .onReady((ctx: NavDestinationContext) => {
      this.navParam = ctx.pathInfo.param as DetailParams;
    })
    .onShown(() => {
      this.onEnter();
    })
  }
}
