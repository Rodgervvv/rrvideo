import { NavStack } from '../common/NavStack';
import { Haptic } from '../common/Haptic';
import { AppState } from '../model/AppState';
import { Site, Movie, DetailParams } from '../model/Models';
import { CmsApi } from '../api/CmsApi';
import { MovieCard } from '../components/MovieCard';
import { StatusView } from '../components/StatusView';
import { Theme } from '../common/Theme';
import { Logger } from '../common/Logger';
import { Safe } from '../common/Safe';
import { DoubanApi } from '../api/DoubanApi';
import { EnterAnim } from '../common/EnterAnim';
import { PosterImage } from '../components/PosterImage';
import { SkeletonSearchRows } from '../components/Skeleton';
import { SearchCache } from '../common/SearchCache';
import { TitleKey } from '../common/TitleKey';
import { ArrayDataSource } from '../common/ArrayDataSource';
import { AggEngine, SourceBucket } from '../common/AggEngine';
import { DialogCenter } from '../common/DialogCenter';

const TAG: string = 'Search';
// 聚合搜索并发槽位：与探测并发对齐；18 个源从 3 波降到 2 波
const SEARCH_CONCURRENCY: number = 10;

class SiteResult {
  seq: number = 0; // 搜索代次：编进 ForEach key，防止两次搜索间 key 碰撞导致节点复用不刷新
  site: Site = new Site();
  movies: Movie[] = [];
  error: string = '';
  searching: boolean = false;
  page: number = 1;      // 已加载到第几页（P1-3 加载更多）
  pageCount: number = 1; // 源声明的总页数
}

/** 聚合后的「同一部片」：跨源合并，源数作为可选性信息 */
class AggItem {
  key: string = '';
  name: string = '';
  pic: string = '';
  remarks: string = '';
  rating: number = 0;   // 取各源中最高（豆瓣缓存）
  movies: Movie[] = []; // 每个命中源一条
  sources: string[] = []; // 与 movies 一一对应的源名
}

@Component
export struct SearchPage {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winWidth') winWidth: number = 360;
  @State keyword: string = '';
  // ★聚合搜索**恒开启、不再对外暴露开关**（用户 2026-10-18："默认勾选且不需要支持关闭，
  //   这个选项可以直接去除"）。保留字段是为了不改动 collectSites 的调用签名与搜索范围逻辑。
  private readonly modeAll: boolean = true;
  @State results: SiteResult[] = [];
  private resultDs: ArrayDataSource<SiteResult> = new ArrayDataSource<SiteResult>(); // LazyForEach 数据源
  // 无结果/失败的源不再静默丢弃：折叠在列表末尾，可展开查看（否则用户分不清"没搜到"还是"源挂了"）
  @State missed: SiteResult[] = [];
  @State showMissed: boolean = false;
  // 默认「按片聚合」：同一部片跨源合并成一张卡，解决"同片在多个源重复出现"的问题
  @State viewMode: string = 'agg';      // 'agg' = 按片聚合 / 'source' = 按源查看
  @State sortBy: string = 'relevance';  // relevance | rating | sources
  @State agg: AggItem[] = [];
  // LazyForEach 数据源同步：this.results 供条件渲染/计数，resultDs 供实际渲染，二者保持一致
  private syncResultDs(): void {
    this.resultDs.replaceAll(this.results);
  }

  private aggDs: ArrayDataSource<AggItem> = new ArrayDataSource<AggItem>();
  @State searching: boolean = false;
  @State searched: boolean = false;
  @State totalFound: number = 0;
  @State suggestions: string[] = []; // 本地联想（收藏/历史/当前结果）
  @State suggestOpen: boolean = false; // 联想浮层是否展开（★独立图层；手动选择/点空白才关闭）
  private searchSeq: number = 0;
  private searchTimer: number = -1;  // 边打边搜 debounce
  private textController: TextInputController = new TextInputController();

  /** 响应式列数：与首页保持一致，手机 3 列 / 平板 4 列 / 2in1 6 列 */
  private gridColumns(): string {
    const w = this.winWidth;
    if (w >= 1000) {
      return '1fr 1fr 1fr 1fr 1fr 1fr';
    }
    if (w >= 720) {
      return '1fr 1fr 1fr 1fr';
    }
    return '1fr 1fr 1fr';
  }

  // 页面销毁时清掉待触发的防抖定时器，避免回调打到已销毁的组件上
  aboutToDisappear(): void {
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
  }

  async doSearch(): Promise<void> {
    const wd = this.keyword.trim();
    if (wd.length === 0) {
      return;
    }
    // 显式搜索必须取消待触发的「边打边搜」，否则它稍后会把聚合结果覆盖成单源结果
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    Haptic.light();
    this.textController.stopEditing(); // 收起键盘
    this.suggestions = [];
    this.suggestOpen = false; // 主动搜索 → 收起浮层
    await this.runSearch(this.collectSites(this.modeAll), wd);
  }

  /** 组装搜索范围：聚合 = 全部可搜索源（当前源排最前）；否则仅当前源 */
  private collectSites(all: boolean): Site[] {
    const out: Site[] = [];
    const cur = AppState.currentSite;
    if (all) {
      // 当前源排在最前：保证首屏必然包含用户正在用的源
      if (cur !== null && cur.searchable && cur.runnable) {
        out.push(cur);
      }
      for (let i = 0; i < AppState.sites.length; i++) {
        const s = AppState.sites[i];
        // 本端跑不了的源（csp_* Java 类）不参与聚合搜索，避免无谓等待
        if (!s.searchable || !s.runnable) {
          continue;
        }
        if (cur !== null && s.key === cur.key) {
          continue;
        }
        out.push(s);
      }
    } else if (cur !== null && cur.searchable && cur.runnable) {
      out.push(cur);
    }
    return out;
  }

  /**
   * 边打边搜：停止输入 600ms 后自动搜。
   * 与显式搜索**用同样的范围**（聚合时搜全部源，当前源排最前先出结果）——
   * 早期版本这里只搜当前源，用户看到"第一次结果少、第二次才多"，误以为搜索不完整。
   * 区别只在于不收键盘（正在打字）。
   */
  private autoSearch(): void {
    const wd = this.keyword.trim();
    if (wd.length < 2) {
      return;
    }
    // ★不再清空联想（用户 2026-10-16：联想应保持到"手动选择 / 点空白"为止）；
    //   去抖只负责把结果刷新出来，浮层照旧挂着
    this.runSearch(this.collectSites(this.modeAll), wd);
  }

  private onKeywordChanged(): void {
    this.updateSuggestions();
    if (this.searchTimer !== -1) {
      clearTimeout(this.searchTimer);
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      this.autoSearch();
    }, 600);
  }

  /** 本地联想：从收藏 / 历史 / 当前结果里做子串匹配（零网络成本） */
  private updateSuggestions(): void {
    const wd = this.keyword.trim().toLowerCase();
    if (wd.length === 0) {
      this.suggestions = [];
      this.suggestOpen = false; // 清空关键词 → 收起浮层
      return;
    }
    const out: string[] = [];
    const seen = new Set<string>();
    const favs = AppState.getFavorites();
    for (let i = 0; i < favs.length && out.length < 8; i++) {
      this.tryPushSuggestion(favs[i].movie.name, wd, out, seen);
    }
    const hist = AppState.getHistory();
    for (let i = 0; i < hist.length && out.length < 8; i++) {
      this.tryPushSuggestion(hist[i].movie.name, wd, out, seen);
    }
    for (let i = 0; i < this.results.length && out.length < 8; i++) {
      const ms = this.results[i].movies;
      for (let j = 0; j < ms.length && out.length < 8; j++) {
        this.tryPushSuggestion(ms[j].name, wd, out, seen);
      }
    }
    this.suggestions = out;
    this.suggestOpen = out.length > 0; // 有内容就展开浮层（关闭只由用户操作触发）
  }

  private tryPushSuggestion(name: string, wd: string, out: string[], seen: Set<string>): void {
    if (name.length === 0) {
      return;
    }
    const k = name.toLowerCase();
    if (k.indexOf(wd) < 0 || seen.has(k)) {
      return;
    }
    seen.add(k);
    out.push(name);
  }

  /** 失败原因归类：把底层报错收敛成人能看懂的一类（P1-4） */
  private errLabel(msg: string): string {
    const m = msg.toLowerCase();
    if (m.indexOf('timeout') >= 0 || m.indexOf('超时') >= 0) {
      return '超时';
    }
    if (m.indexOf('json') >= 0 || m.indexOf('parse') >= 0 || m.indexOf('解析') >= 0) {
      return '解析失败';
    }
    if (m.indexOf('网页') >= 0 || m.indexOf('html') >= 0) {
      return '返回网页非数据';
    }
    if (m.indexOf('network') >= 0 || m.indexOf('connect') >= 0
      || m.indexOf('unreachable') >= 0 || m.indexOf('reset') >= 0) {
      return '网络错误';
    }
    return msg;
  }

  private async runSearch(sites: Site[], wd: string): Promise<void> {
    // 允许搜索进行中重新搜索：递增代次让旧回调全部作废
    this.searching = true;
    this.searched = true;
    this.totalFound = 0;
    const seq = ++this.searchSeq;
    this.results = [];
    this.syncResultDs();
    this.agg = [];
    this.aggDs.replaceAll([]);
    this.missed = [];
    this.showMissed = false;
    if (sites.length === 0) {
      this.searching = false;
      return;
    }

    const batch: number = Math.min(SEARCH_CONCURRENCY, sites.length);
    let start = 0;
    while (start < sites.length) {
      if (seq !== this.searchSeq) {
        break;
      }
      const end = Math.min(start + batch, sites.length);
      const batchItems: SiteResult[] = [];
      const tasks: Promise<void>[] = [];
      for (let i = start; i < end; i++) {
        const r = new SiteResult();
        r.seq = seq;
        r.site = sites[i];
        r.searching = true;
        batchItems.push(r);
        tasks.push(this.searchOne(r, wd, seq));
      }
      // 整批一次性并入（新数组赋值，不原地 push），确保 ForEach 感知
      this.results = this.results.concat(batchItems);
      this.syncResultDs();
      await Promise.all(tasks);
      start = end;
    }
    if (seq === this.searchSeq) {
      this.searching = false;
    }
  }

  async searchOne(r: SiteResult, wd: string, seq: number): Promise<void> {
    let hasData = false;
    try {
      const cached = SearchCache.get(r.site.key, wd);
      if (cached !== null) {
        // 命中会话缓存：不再打网络
        if (seq !== this.searchSeq) {
          return;
        }
        if (cached.length > 0) {
          r.movies = cached;
          hasData = true;
          this.totalFound += cached.length;
        }
      } else {
        const vp = await CmsApi.search(r.site, wd, 1);
        if (seq !== this.searchSeq) {
          return;
        }
        // 空结果不写缓存：多半是该源临时超时/抽风，缓存 5 分钟会让这个源一直缺席
        if (vp.list.length > 0) {
          SearchCache.put(r.site.key, wd, vp.list);
        }
        r.page = vp.page > 0 ? vp.page : 1;
        r.pageCount = vp.pageCount > 0 ? vp.pageCount : 1;
        if (vp.list.length > 0) {
          r.movies = vp.list;
          hasData = true;
          this.totalFound += vp.list.length;
        }
      }
    } catch (e) {
      if (seq !== this.searchSeq) {
        return;
      }
      r.error = Safe.errMsg(e, '失败');
    }
    if (seq !== this.searchSeq) {
      return;
    }
    r.searching = false;
    if (hasData) {
      this.results = this.results.slice();
      this.syncResultDs();
      this.rebuildAgg();
    } else {
      // 不再静默丢弃：挪到「无结果/失败」折叠区，让用户知道该源被搜过
      const kept: SiteResult[] = [];
      for (let i = 0; i < this.results.length; i++) {
        if (this.results[i] !== r) {
          kept.push(this.results[i]);
        }
      }
      this.results = kept;
      this.syncResultDs();
      this.missed = this.missed.concat([r]);
    }
  }

  /** 顶部汇总：命中条数 + 有结果源数 + 无结果/失败源数（失败不再静默）。文案已精简（用户 2026-10-16） */
  /**
   * 结果概要 + 无结果条数（合并成一行）。
   * ★用户 2026-10-18："顶部那行直接去除，把这句提示融入下方"——
   *   原来是两处各说半句（顶部"命中 X 部 · N 源有结果"，下方"N 源无结果"），现在合成一句。
   */
  missedSummaryText(): string {
    const bad = this.missed.length;
    const base = `命中 ${this.totalFound} 部 · ${this.results.length} 源有结果`;
    const tail = bad > 0 ? `${base} · ${bad} 源无结果` : base;
    // 搜索进行中加"搜索中…"前缀：此时数字还在涨，单看"命中 0 部"会像"没结果"
    return this.searching ? `搜索中… ${tail}` : tail;
  }

  /**
   * 重建「按片聚合」列表。
   *
   * Phase 5：合并逻辑已统一到 `AggEngine.merge(buckets, false)`——
   * 传 `false` 表示**按季独立**（同一部剧的各季各占一张卡），保持搜索页既有行为不变。
   * `AggItem` 保留为纯视图模型（UI 只关心单季的 movies/sources）。
   */
  private rebuildAgg(): void {
    const buckets: SourceBucket[] = [];
    for (let i = 0; i < this.results.length; i++) {
      const r = this.results[i];
      if (r.movies.length === 0) {
        continue;
      }
      const b = new SourceBucket();
      b.siteName = r.site.name;
      b.movies = r.movies;
      buckets.push(b);
    }
    const merged = AggEngine.merge(buckets, false, this.sortBy);
    const list: AggItem[] = [];
    for (let i = 0; i < merged.length; i++) {
      const it = merged[i];
      if (it.seasons.length === 0) {
        continue;
      }
      const se = it.seasons[0];
      const a = new AggItem();
      a.key = it.key;
      a.name = it.name;
      a.pic = it.pic;
      a.remarks = it.remarks;
      a.rating = it.rating;
      a.movies = se.movies;
      a.sources = se.sources;
      list.push(a);
    }
    this.agg = list;
    this.aggDs.replaceAll(list);
  }

  sortLabel(): string {
    if (this.sortBy === 'rating') {
      return '排序：豆瓣评分';
    }
    if (this.sortBy === 'sources') {
      return '排序：源数量';
    }
    return '排序：相关度';
  }

  cycleSort(): void {
    Haptic.light();
    if (this.sortBy === 'relevance') {
      this.sortBy = 'sources';
    } else if (this.sortBy === 'sources') {
      this.sortBy = 'rating';
    } else {
      this.sortBy = 'relevance';
    }
    this.rebuildAgg();
  }

  /** 打开聚合卡片：代表条目优先取当前源，其次第一条 */
  private openAgg(it: AggItem): void {
    if (it.movies.length === 0) {
      return;
    }
    Haptic.light();
    let pick = it.movies[0];
    const cur = AppState.currentSite;
    if (cur !== null) {
      for (let i = 0; i < it.movies.length; i++) {
        if (it.movies[i].siteKey === cur.key) {
          pick = it.movies[i];
          break;
        }
      }
    }
    const p = new DetailParams();
    p.siteKey = pick.siteKey;
    p.vodId = pick.vodId;
    p.movie = pick;
    NavStack.push('Detail', p);
  }

  /** P1-3 单源加载更多：拉下一页并去重追加 */
  async loadMore(r: SiteResult): Promise<void> {
    if (r.searching || r.page >= r.pageCount) {
      return;
    }
    Haptic.light();
    r.searching = true;
    this.results = this.results.slice();
    this.syncResultDs();
    const wd = this.keyword.trim();
    try {
      const vp = await CmsApi.search(r.site, wd, r.page + 1);
      const exist = new Set<string>();
      for (let i = 0; i < r.movies.length; i++) {
        exist.add(`${r.movies[i].siteKey}_${r.movies[i].vodId}`);
      }
      const added: Movie[] = [];
      for (let i = 0; i < vp.list.length; i++) {
        const k = `${vp.list[i].siteKey}_${vp.list[i].vodId}`;
        if (!exist.has(k)) {
          exist.add(k);
          added.push(vp.list[i]);
        }
      }
      if (added.length > 0) {
        r.movies = r.movies.concat(added);
        this.totalFound += added.length;
      }
      r.page = vp.page > 0 ? vp.page : r.page + 1;
      if (vp.pageCount > 0) {
        r.pageCount = vp.pageCount;
      }
    } catch (e) {
      r.error = Safe.errMsg(e, '加载失败');
    }
    r.searching = false;
    this.results = this.results.slice();
    this.syncResultDs();
    this.rebuildAgg();
  }

  /** P1-3 聚合视图「加载更多」：所有还有下一页的源统一 +1 页 */
  async loadMoreAll(): Promise<void> {
    const targets: SiteResult[] = [];
    for (let i = 0; i < this.results.length; i++) {
      const r = this.results[i];
      if (!r.searching && r.page < r.pageCount) {
        targets.push(r);
      }
    }
    if (targets.length === 0) {
      return;
    }
    Haptic.light();
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < targets.length; i++) {
      tasks.push(this.loadMore(targets[i]));
    }
    await Promise.all(tasks);
  }

  /** 触底自动加载进行中（防重入：滚动会连续触发 onReachEnd） */
  private autoLoading: boolean = false;

  /**
   * ★触底自动加载（用户 2026-10-18："加载更多不需要用户主动触发，滑到列表下方就该自动加载"）。
   * 为什么不用按钮那套 `loadMoreAll()` 直接挂上去：滚动到底会**连续多次**触发 onReachEnd，
   * 不加闸会出现同一页被并发拉好几遍（重复请求 + 结果重复）。这里用 autoLoading 串行化。
   */
  private async maybeAutoLoadMore(): Promise<void> {
    if (this.autoLoading || this.searching || !this.searched || !this.hasMoreAny()) {
      return;
    }
    this.autoLoading = true;
    try {
      await this.loadMoreAll();
    } finally {
      this.autoLoading = false;
    }
  }

  /** 聚合视图是否还有可加载的下一页 */
  private hasMoreAny(): boolean {
    for (let i = 0; i < this.results.length; i++) {
      if (this.results[i].page < this.results[i].pageCount) {
        return true;
      }
    }
    return false;
  }

  @Builder
  AggList() {
    Grid() {
      LazyForEach(this.aggDs, (it: AggItem) => {
        GridItem() {
          Column() {
            // 角标层：Column + Row 定位（不用 .align()，见 SeriesCard 的说明）
            Stack() {
              PosterImage({ url: it.pic, radius: Theme.RADIUS, fallbackSize: 30 })
                .width('100%')
                .height('100%')

              Column() {
                Row() {
                  if (it.movies.length > 1) {
                    Text(`${it.movies.length} 源`)
                      .fontSize(9)
                      .fontColor('#FFFFFF')
                      .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                      .backgroundColor('#CCFF6A00')
                      .borderRadius(5)
                  }
                  Blank()
                }
                .width('100%')

                Blank()

                Row() {
                  Blank()
                  if (it.remarks.length > 0) {
                    Text(it.remarks)
                      .fontSize(10)
                      .fontColor('#FFFFFF')
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                      .backgroundColor('#CC000000')
                      .borderRadius(5)
                      .constraintSize({ maxWidth: '80%' })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height('100%')
              .padding(4)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .aspectRatio(0.72)

            Text(it.name)
              .fontSize(12)
              .fontColor($r('app.color.tv_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 6 })
            if (it.rating > 0) {
              Text(`豆瓣 ${it.rating.toFixed(1)}`)
                .fontSize(10)
                .fontColor($r('app.color.tv_primary'))
                .width('100%')
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_CARD })
          .onClick(() => {
            this.openAgg(it);
          })
        }
      }, (it: AggItem) => it.key)
    }
    .columnsTemplate(this.gridColumns())
    .columnsGap(10)
    .rowsGap(12)
    .cachedCount(8)
    .padding({ left: 14, right: 14, bottom: 16 })
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    // 触底即自动加载下一页（无需点"加载更多"）
    .onReachEnd(() => {
      this.maybeAutoLoadMore();
    })
  }

  @Builder
  MissedBar() {
    Column({ space: 8 }) {
      // 折叠态：整行做成一张卡片（与结果卡同款底色/圆角/间距），右侧箭头随展开旋转
      Row({ space: 8 }) {
        // ★原来顶部那行概要已删除，并入这里（用户 2026-10-18："把提示融入下方，上方那行直接去掉"）：
        //   一行里先说命中概况，再接无结果条数；点开可看具体是哪些源。
        Text(this.missedSummaryText())
          .fontSize(12)
          .fontColor($r('app.color.tv_text_sub'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Blank()
        // 只有真的存在"无结果源"时才显示展开箭头（否则这行只是个纯概要，点了也没东西展开）
        if (this.missed.length > 0) {
          Image($r('app.media.ic_chevron_down'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.tv_text_faint'))
            .rotate({ angle: this.showMissed ? 180 : 0 })
            .animation({ duration: 200, curve: Curve.EaseInOut })
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 11, bottom: 11 })
      .backgroundColor($r('app.color.tv_bg_card'))
      .borderRadius(Theme.RADIUS)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
      .accessibilityText(`${this.missed.length} 源无结果，点击${this.showMissed ? '收起' : '展开'}`)
      .onClick(() => {
        if (this.missed.length > 0) {
          this.showMissed = !this.showMissed;
        }
      })

      // 展开态：每个源一张小卡，行距与内边距按现行卡片规范统一
      if (this.showMissed) {
        Column({ space: 8 }) {
          ForEach(this.missed, (r: SiteResult) => {
            Row({ space: 8 }) {
              Text(r.site.name)
                .fontSize(12)
                .fontColor($r('app.color.tv_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 150 })
              Blank()
              Text(r.error.length > 0 ? `× ${this.errLabel(r.error)}` : '无结果')
                .fontSize(11)
                .fontColor($r('app.color.tv_text_faint'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 9, bottom: 9 })
            .backgroundColor($r('app.color.tv_bg_card'))
            .borderRadius(Theme.RADIUS)
          }, (r: SiteResult) => `m_${r.seq}_${r.site.key}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .transition(TransitionEffect.asymmetric(
          TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -8 }))
            .animation({ duration: 220, curve: Curve.Friction }),
          TransitionEffect.OPACITY
            .animation({ duration: 160, curve: Curve.EaseIn })
        ))
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 2, bottom: 6 })
  }

  @Builder
  ResultList() {
    List({ space: 12 }) {
      LazyForEach(this.resultDs, (r: SiteResult) => {  // 虚拟化：只构建可见项（结果列表含大量海报节点）
        ListItem() {
          Column({ space: 10 }) {
            Row({ space: 8 }) {
              Text(r.site.name)
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.tv_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 220 })
              Text(`${r.movies.length} 个结果`)
                .fontSize(11)
                .fontColor($r('app.color.tv_text_sub'))
              Blank()
              if (r.searching) {
                LoadingProgress().width(16).height(16).color($r('app.color.tv_primary'))
              }
            }
            .width('100%')

            if (r.error.length > 0 && r.movies.length === 0) {
              Text(`× ${r.error}`)
                .fontSize(11)
                .fontColor($r('app.color.tv_text_faint'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            } else if (r.movies.length > 0) {
              Scroll() {
                Row({ space: 10 }) {
                  ForEach(r.movies, (m: Movie) => {
                    Column() {
                      Stack({ alignContent: Alignment.BottomEnd }) {
                        PosterImage({
                          url: m.pic,
                          radius: Theme.RADIUS,
                          fallbackSize: 30
                        })
                          .width(106)
                          .height(142)

                        if (m.remarks.length > 0) {
                          Text(m.remarks)
                            .fontSize(10)
                            .fontColor('#FFFFFF')
                            .maxLines(1)
                            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                            .backgroundColor('#CC000000')
                            .borderRadius(5)
                            .margin(4)
                        }
                      }
                      // ★不能设 width('100%')：横向 Scroll 里百分比会解析成整屏宽，
                      // 海报（BottomEnd 对齐）被推到最右、与下方 106 宽的片名错位

                      Text(m.name)
                        .fontSize(12)
                        .fontColor($r('app.color.tv_text'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .margin({ top: 6 })
                        .width(106)
                      if (DoubanApi.cachedRating(m.siteKey, m.vodId) > 0) {
                        Text(`豆瓣 ${DoubanApi.cachedRating(m.siteKey, m.vodId).toFixed(1)}`)
                          .fontSize(10)
                          .fontColor($r('app.color.tv_primary'))
                          .width(106)
                      }
                    }
                    .width(106) // 卡片定宽：海报与文字上下对齐
                    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_CARD })
                    .onClick(() => {
                      const p = new DetailParams();
                      p.siteKey = m.siteKey;
                      p.vodId = m.vodId;
                      p.movie = m;
                      NavStack.push('Detail', p);
                    })
                  }, (m: Movie) => m.vodId)

                  // ★手动"加载更多"卡片已移除（用户 2026-10-18：不需要用户主动触发）。
                  //   该视图是「按源查看」的横向行，整页纵向滚动到底会由 ResultList.onReachEnd
                  //   统一触发 loadMoreAll()，各源一起补下一页 —— 不再需要每个源单独一个 + 号卡。
                }
              }
              .constraintSize({ minWidth: '100%' }) // 内容窄于视口时撑满左对齐（Scroll 会默认居中子组件）
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }
          }
          .width('100%')
          .padding(12)
          .borderRadius(Theme.RADIUS)
          .backgroundColor($r('app.color.tv_bg_card'))
        }
      }, (r: SiteResult) => `${r.seq}_${r.site.key}_${r.searching ? 's' : 'd'}_${r.movies.length}_${r.error.length}`)
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .padding({ left: 14, right: 14, bottom: 16 })
    .transition(EnterAnim.rise(0)) // 首批结果到达、列表挂载时入场
    // 触底即自动加载下一页（按源视图同样不需要手动点）
    .onReachEnd(() => {
      this.maybeAutoLoadMore();
    })
  }

  // 搜索联想浮层（独立图层，挂在搜索框下方；照 Google/Baidu 的形态：竖向列表 + 卡片阴影）
  @Builder
  SuggestLayer() {
    // ★父容器用 Stack（不是 Column）：遮罩与卡片是**叠放**关系；卡片用 position 绝对定位，
    //   与搜索框位置解耦（Column 会让 100% 高的遮罩把卡片挤下去）
    Stack({ alignContent: Alignment.TopStart }) {
      // 空白点击层：点浮层以外任何地方 → 关闭（不压暗，结果仍可见）
      Column()
        .width('100%')
        .height('100%')
        .onClick(() => {
          this.suggestOpen = false;
        })

      // 卡片：贴在搜索框（高 54，位于 safeTop 之下）下方 6vp
      // ★外层容器负责"横向内缩 + 纵向定位"，内层 Scroll 才是卡片本体（底色/圆角/阴影）——
      //   ArkUI 的 backgroundColor 会连 padding 一起铺满，所以内缩必须放在外层。
      Column() {
      Scroll() {
        Column() {
          ForEach(this.suggestions, (s: string, i: number) => {
            Row({ space: 10 }) {
              Image($r('app.media.ic_search'))
                .width(15)
                .height(15)
                .fillColor($r('app.color.tv_text_faint'))
              Text(s)
                .fontSize(14)
                .fontColor($r('app.color.tv_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
            .accessibilityText(`搜索 ${s}`)
            .onClick(() => {
              // 选中：填词 + 立即搜索 + 关闭浮层
              this.keyword = s;
              this.suggestOpen = false;
              this.doSearch();
            })
            if (i < this.suggestions.length - 1) {
              Row()
                .width('100%')
                .height(1)
                .backgroundColor($r('app.color.tv_divider'))
                .margin({ left: 14, right: 14 })
            }
          }, (s: string) => s)
        }
        .width('100%')
      }
      .scrollable(ScrollDirection.Vertical)
      .scrollBar(BarState.Off)
      .constraintSize({ maxHeight: 320 })
      .width('100%')
      // ★卡片表面：不透明卡片色 + 圆角 + 投影，才像"挂在搜索框下的下拉面板"
      .backgroundColor($r('app.color.tv_bg_card'))
      .borderRadius(14)
      .shadow({ radius: 24, color: '#40000000', offsetY: 8 })
      }
      .width('100%')
      .padding({ left: 14, right: 14 })
      .position({ x: 0, y: this.safeTop + 54 + 6 })
    }
    .width('100%')
    .height('100%')
    .zIndex(40)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 }))
      .animation({ duration: 180, curve: Curve.Friction }))
  }

  build() {
    NavDestination() {
    Stack({ alignContent: Alignment.Top }) {
    Column() {
      Row({ space: 8 }) {
        Button() {
          Image($r('app.media.ic_back'))
            .width(20)
            .height(20)
            .fillColor($r('app.color.tv_text'))
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .width(38)
        .height(38)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText('返回')
        .onClick(() => {
          NavStack.pop();
        })

        TextInput({ placeholder: '输入影视名称搜索', text: this.keyword, controller: this.textController })
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor($r('app.color.tv_text'))
          .placeholderColor($r('app.color.tv_text_faint'))
          .backgroundColor($r('app.color.tv_bg_card'))
          .borderRadius(20)
          .onSubmit(() => {
            this.doSearch();
          })
          .onChange((v: string) => {
            this.keyword = v;
            this.onKeywordChanged();
          })

        Button('搜索')
          .height(34)
          .fontSize(13)
          // 主色实底上的文字统一用白色（与全 App 其它主色按钮一致；原来套的是 tv_text，
          // 深色主题下白、浅色主题下变深色，压在橙底上又暗又脏）
          .fontColor('#FFFFFF')
          .backgroundColor($r('app.color.tv_primary'))
          .borderRadius(17)
          .padding({ left: 14, right: 14 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      .height(54)
      .padding({ left: 8, right: 12 })

      // 视图与排序：**搜索一开始就出现**（与占位骨架同步），不再等第一批结果到位。
      // ★用户 2026-10-18："搜完之后才冒出来很突兀"——它与下面的概览栏、骨架要同一拍进入。
      if (this.searched) {
        Row({ space: 10 }) {
          Text('按片聚合')
            .fontSize(12)
            .fontColor(this.viewMode === 'agg' ? $r('app.color.tv_primary') : $r('app.color.tv_text_sub'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .backgroundColor(this.viewMode === 'agg' ? '#26FF6A00' : $r('app.color.tv_bg_card'))
            .borderRadius(13)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
            .onClick(() => {
              this.viewMode = 'agg';
            })
          Text('按源查看')
            .fontSize(12)
            .fontColor(this.viewMode === 'source' ? $r('app.color.tv_primary') : $r('app.color.tv_text_sub'))
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .backgroundColor(this.viewMode === 'source' ? '#26FF6A00' : $r('app.color.tv_bg_card'))
            .borderRadius(13)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
            .onClick(() => {
              this.viewMode = 'source';
            })
          Blank()
          if (this.viewMode === 'agg') {
            Text(this.sortLabel())
              .fontSize(12)
              .fontColor($r('app.color.tv_text_sub'))
              .padding({ left: 12, right: 12, top: 5, bottom: 5 })
              .backgroundColor($r('app.color.tv_bg_card'))
              .borderRadius(13)
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
              .onClick(() => {
                this.cycleSort();
              })
            // 已改为触底自动加载（见 maybeAutoLoadMore / onReachEnd），不再提供手动按钮
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 10 })
      }

      // 概要与无结果栏合一：**搜索开始就出现**，数字随后续批次到达实时跳动。
      // ★用户 2026-10-18："要跟随占位图和选项一起出现，数字实时动态变化，
      //   而不是搜完之后再出现，很突兀"。所以这里只看 `searched`，不再拦 `!searching`。
      //   无结果源为 0 时不显示展开箭头（见 MissedBar 内部），点击也不会误展开。
      if (this.searched) {
        this.MissedBar()
      }

      // 未搜索态：不再显示画面中间的空态图标与说明文案（用户 2026-10-16 要求）
      if (!this.searched) {
        Blank()
      } else if (this.results.length === 0 && this.searching) {
        SkeletonSearchRows()
      } else if (this.results.length === 0 && !this.searching) {
        StatusView({ icon: $r('app.media.ic_empty'), title: '没有找到相关内容', detail: '换个关键词，或切换/添加其他源再试' })
      } else {
        if (this.viewMode === 'agg') {
          this.AggList()
        } else {
          this.ResultList()
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.tv_bg'))
    .padding({ top: this.safeTop })

      // 联想浮层（独立图层，不占布局）
      if (this.suggestOpen && this.suggestions.length > 0) {
        this.SuggestLayer()
      }
    }
    .width('100%')
    .height('100%')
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
  }
}
