import { Haptic } from '../common/Haptic';
import { LengthMetrics } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppState } from '../model/AppState';
import { Site, TypeClass, Movie, DetailParams, FilterGroup, FilterValue, SeriesItem, SeasonRef, VideoPage } from '../model/Models';
import { CmsApi } from '../api/CmsApi';
import { SeriesCard } from '../components/SeriesCard';
import { SkeletonGrid } from '../components/Skeleton';
import { StatusView } from '../components/StatusView';
import { Theme } from '../common/Theme';
import { Logger } from '../common/Logger';
import { ArrayDataSource } from '../common/ArrayDataSource';
import { NavStack } from '../common/NavStack';
import { ClassTree } from '../common/ClassTree';
import { AggEngine, SourceBucket } from '../common/AggEngine';
import { AggCache } from '../common/AggCache';
import { GridLayout } from '../common/GridLayout';
import { GlassHeader } from '../components/GlassHeader';
import { CategoryAlign } from '../common/CategoryAlign';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';

const TAG: string = 'NewHome';

/** 与内置「推荐」语义重复的源侧分类名，需从 chip 行剔除 */
const RECOMMEND_ALIASES: string[] = ['推荐', '精选', '首页', '精选推荐', '热门推荐', '最新推荐'];

/** 父类「薄」的阈值：条数低于此值且存在子分类时，改用子类聚合补齐 */
const PARENT_THIN_MAX: number = 8;
/** 子类聚合上限（与 HomeView.listViaChildren 一致） */
const CHILD_MERGE_MAX: number = 60;
/** 聚合并发槽位（与 PROBE_CONCURRENCY 对齐） */
const AGG_CONCURRENCY: number = 10;

/** 单个源在本轮聚合中的状态 */
class SourceState {
  site: Site = new Site();
  catTid: string = '';      // 该源对应分类的 typeId（'' = 推荐流）
  matched: boolean = true;  // 是否匹配到当前分类（false = 该源无此分类，跳过）
  movies: Movie[] = [];
  page: number = 1;
  pageCount: number = 1;
  failed: boolean = false;
}

/**
 * 新版聚合首页。
 *
 * 与旧 HomeView 的根本区别：**不再以片源为中心**。
 *   - 顶栏没有片源切换入口（节目级换源走详情页的「换源」）
 *   - 打开即显示类型筛选 chip + 节目列表
 *   - 列表是 SeriesItem：一张卡 = 一部剧（可含多季），跨全部源聚合
 *
 * 首屏策略（渐进式）：先出当前源结果 → 再并发补齐其它源 → 每源到达即重新合并。
 */
@Component
export struct NewHomeView {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winWidth') winWidth: number = 360;
  @StorageProp('winHeight') winHeight: number = 720;
  @StorageProp('aggSeasonOn') @Watch('onSeasonChange') aggSeasonOn: boolean = true;
  @Prop @Watch('onTick') tick: number = 0;

  @State booted: boolean = false;
  @State bootError: string = '';
  @State hasSite: boolean = false;

  @State classes: TypeClass[] = [];
  @State curTid: string = '';
  @State curTname: string = '推荐';
  @State topTab: string = '';

  @State series: SeriesItem[] = [];
  private ds: ArrayDataSource<SeriesItem> = new ArrayDataSource<SeriesItem>();

  @State listLoading: boolean = false;
  @State listError: string = '';
  @State refreshing: boolean = false;

  @State filterGroups: FilterGroup[] = [];
  @State picked: Record<string, string> = {};
  @State showFilter: boolean = false;

  /** 聚合进度 */
  @State aggDone: number = 0;
  @State aggTotal: number = 0;

  /** 各源本轮状态（非 @State：只在合并时读取，不直接驱动 UI） */
  private states: SourceState[] = [];
  private aggSeq: number = 0;         // 竞态代次：切分类/切范围/刷新时递增，旧回调作废
  private lastConfigVersion: number = -1;
  private booting: boolean = false;   // boot 防重入（boot 是异步的，booted 要等 init 完才置位）
  private disposed: boolean = false;  // 组件已销毁：worker 取下一个源之前就退出
  private bootAt: number = 0;         // boot 完成时刻：用于区分「启动期配置异步落定」与「用户真的换了配置源」
  private lastLoadKey: string = '';   // 上次加载的 分类|筛选|范围 组合
  private lastLoadAt: number = 0;     // 上次加载时刻（短时间内同 key 重复触发视为重复，跳过）

  onTick(): void {
    this.aboutToAppear();
  }

  // 多季聚合开关变化（设置页切换即时生效）：仅失效合并结果缓存并重算，
  // 不重拉源数据（每源原始数据缓存仍有效，重合并很快）
  onSeasonChange(): void {
    AggCache.clearMerged();
    if (!this.booted) {
      return;
    }
    Logger.info(TAG, `season merge -> ${this.aggSeasonOn}`);
    this.loadHome();
  }

  aboutToAppear(): void {
    if (!this.booted) {
      if (!this.booting) {
        this.booting = true;
        this.boot();
      }
      return;
    }
    if (AppState.version !== this.lastConfigVersion) {
      // ★启动期配置是异步落定的：init() 返回后 version 可能还会跳变一次。
      // 那不是「用户切换了配置源」，若当成切换处理会重复 loadHome（还会清缓存），
      // 导致两轮聚合同时跑、首页明显变慢。这里直接吸收掉。
      if (Date.now() - this.bootAt < 3000) {
        this.lastConfigVersion = AppState.version;
        return;
      }
      this.lastConfigVersion = AppState.version;
      AggCache.clear(); // 配置源变了：缓存的源数据全部失效
      Logger.info(TAG, `config switched -> reload (v${AppState.version})`);
      this.loadHome();
    }
  }

  async boot(): Promise<void> {
    const t0 = Date.now();
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await AppState.init(ctx);
      this.booted = true;
      this.booting = false;
      this.bootAt = Date.now();
      this.lastConfigVersion = AppState.version;
      Logger.info(TAG, `boot done in ${Date.now() - t0}ms`);
      this.loadHome();
    } catch (e) {
      this.booting = false;
      const err = e as Error;
      Logger.error(TAG, `boot: ${err.message}`);
      this.bootError = err.message;
    }
  }

  aboutToDisappear(): void {
    this.aggSeq++;      // 作废在途回调（遵守「交互路径核对」第 6 条）
    this.disposed = true; // 让 worker 在取下一个源之前就退出
    Logger.info(TAG, 'disposed');
  }

  // ===== 缓存键 =====

  /** 分类键（含配置代次，切配置即自然失效） */
  private catKey(): string {
    return `${AppState.version}#${this.topTab}#${this.curTid}`;
  }

  private filtersKey(): string {
    const keys = Object.keys(this.picked).sort();
    let s = '';
    for (let i = 0; i < keys.length; i++) {
      if (this.picked[keys[i]].length > 0) {
        s += `${keys[i]}=${this.picked[keys[i]]};`;
      }
    }
    return s;
  }

  private scopeKey(): string {
    const mode = AppState.aggregateScope();
    if (mode !== 'whitelist') {
      return mode;
    }
    return `wl:${AppState.aggregateWhitelist().sort().join(',')}`;
  }

  private setSeries(list: SeriesItem[]): void {
    this.series = list;
    this.ds.replaceAll(list);
  }

  // ===== 主流程 =====

  async loadHome(): Promise<void> {
    const t0 = Date.now();
    this.aggSeq++;
    this.classes = [];
    this.curTid = '';
    this.curTname = '推荐';
    this.topTab = '';
    this.filterGroups = [];
    this.picked = {};
    this.showFilter = false;
    this.setSeries([]);
    this.states = [];
    this.aggDone = 0;
    this.aggTotal = 0;
    this.hasSite = AppState.currentSite !== null;
    if (!this.hasSite) {
      return;
    }
    await this.loadClasses();
    await this.reload();
    Logger.info(TAG, `loadHome done in ${Date.now() - t0}ms`);
  }

  /** 只拉「当前源」的分类表，供顶部 chip 行使用（其它源的分类表在聚合时按需拉取） */
  private async loadClasses(): Promise<void> {
    const site = AppState.currentSite;
    if (site === null) {
      return;
    }
    const seq = ++this.aggSeq;
    try {
      let cls = AggCache.getClasses(site.key);
      if (cls === null) {
        cls = await CmsApi.fetchClasses(site);
        if (seq !== this.aggSeq) {
          return;
        }
        if (cls.length > 0) {
          AggCache.putClasses(site.key, cls);
        }
      }
      ClassTree.inferFlatHierarchy(cls); // 幂等：已推断过的表直接返回
      this.classes = cls;
    } catch (e) {
      if (seq !== this.aggSeq) {
        return;
      }
      Logger.error(TAG, `classes: ${(e as Error).message}`);
      this.classes = [];
    }
  }

  /** 重新加载当前分类：先读合并缓存秒出，再启动渐进聚合刷新 */
  private async reload(force: boolean = false): Promise<void> {
    if (AppState.currentSite === null) {
      return;
    }
    // 第二道防线：同一「分类|筛选|范围」在 1.5 秒内重复触发 → 判为重复（boot/onTick 竞态），跳过。
    // 真正切换分类/筛选/范围时 key 会变，不受影响；下拉刷新传 force=true 强制刷新。
    const loadKey = `${this.catKey()}|${this.filtersKey()}|${this.scopeKey()}`;
    if (!force && loadKey === this.lastLoadKey && Date.now() - this.lastLoadAt < 1500) {
      Logger.info(TAG, 'reload skipped (duplicate)');
      return;
    }
    this.lastLoadKey = loadKey;
    this.lastLoadAt = Date.now();

    const t0 = Date.now();
    const seq = ++this.aggSeq;
    this.states = [];
    this.aggDone = 0;
    this.aggTotal = 0;
    this.listError = '';
    const catKey = this.catKey();
    const filtersKey = this.filtersKey();
    const scopeKey = this.scopeKey();

    const cached = AggCache.getAgg(catKey, filtersKey, scopeKey);
    if (cached !== null) {
      this.setSeries(cached); // 秒出
      Logger.info(TAG, `agg cache hit: ${cached.length} 张卡`);
    } else {
      this.setSeries([]);
    }
    this.listLoading = cached === null;
    Logger.info(TAG, `reload start (cache=${cached !== null ? cached.length : 'miss'})`);
    await this.aggregate(seq, catKey, filtersKey, scopeKey);
    if (seq === this.aggSeq) {
      this.listLoading = false;
    }
    Logger.info(TAG, `reload done in ${Date.now() - t0}ms`);
  }

  /**
   * 渐进式聚合：滑动窗口并发，每源完成即重新合并。
   * 当前源排在最前，保证首屏必然包含用户正在用的源。
   */
  private async aggregate(seq: number, catKey: string, filtersKey: string,
                          scopeKey: string): Promise<void> {
    let sites = AppState.aggregateSites();
    if (sites.length === 0) {
      return;
    }
    const cur = AppState.currentSite;
    if (cur !== null) {
      const ordered: Site[] = [cur];
      for (let i = 0; i < sites.length; i++) {
        if (sites[i].key !== cur.key) {
          ordered.push(sites[i]);
        }
      }
      sites = ordered;
    }
    this.aggTotal = sites.length;
    const isHome = this.topTab === '';
    const catName = this.curTname;

    let next = 0;
    const t0 = Date.now();
    const worker = async (): Promise<void> => {
      while (true) {
        if (seq !== this.aggSeq || this.disposed) {
          return; // 组件已销毁 / 已被新一轮取代：不再发新请求
        }
        const i = next;
        next++;
        if (i >= sites.length) {
          return;
        }
        await this.loadOneSource(sites[i], isHome, catName, catKey, filtersKey, scopeKey, seq);
      }
    };
    const n = Math.min(AGG_CONCURRENCY, sites.length);
    const ws: Promise<void>[] = [];
    for (let i = 0; i < n; i++) {
      ws.push(worker());
    }
    await Promise.all(ws);
    Logger.info(TAG, `aggregate done in ${Date.now() - t0}ms (${sites.length} 源)`);
  }

  /** 单源加载：分类对齐 → 取第一页 → 父类薄则子类聚合 → 写入缓存 → 重新合并 */
  private async loadOneSource(site: Site, isHome: boolean, catName: string,
                              catKey: string, filtersKey: string, scopeKey: string,
                              seq: number): Promise<void> {
    const st = new SourceState();
    st.site = site;
    this.states.push(st);

    const params: Record<string, string> = {};
    const pk = Object.keys(this.picked);
    for (let i = 0; i < pk.length; i++) {
      if (pk[i] !== 't' && this.picked[pk[i]].length > 0) {
        params[pk[i]] = this.picked[pk[i]];
      }
    }
    const hasParams = Object.keys(params).length > 0;

    try {
      const cached = AggCache.getCategory(site.key, catKey, filtersKey);
      if (cached !== null) {
        st.movies = cached;
      } else {
        let tid = '';
        let cls: TypeClass[] = [];
        if (!isHome) {
          // 分类对齐：把「当前分类名」映射到该源自己的 typeId
          let c = AggCache.getClasses(site.key);
          if (c === null) {
            c = await CmsApi.fetchClasses(site);
            if (seq !== this.aggSeq) {
              return;
            }
            if (c.length > 0) {
              AggCache.putClasses(site.key, c);
            }
          }
          cls = c;
          ClassTree.inferFlatHierarchy(cls);
          tid = CategoryAlign.matchTypeId(cls, catName);
          if (tid.length === 0) {
            // 该源没有这个分类 → 跳过（不用 home() 兜底，避免混入不相关内容）
            st.matched = false;
            this.onSourceDone(seq, catKey, filtersKey, scopeKey);
            return;
          }
        }
        st.catTid = tid;
        const vp = await CmsApi.list(site, tid, 1, hasParams ? params : null);
        if (seq !== this.aggSeq) {
          return;
        }
        st.page = vp.page > 0 ? vp.page : 1;
        st.pageCount = vp.pageCount > 0 ? vp.pageCount : 1;
        let list: Movie[] = vp.list;
        // 父类「薄」→ 子类聚合补齐（不做这一步，切到「电影」这类父类会几乎空白）
        const children: TypeClass[] = tid.length > 0
          ? cls.filter((c2: TypeClass) => c2.typePid === tid)
          : [];
        if (list.length < PARENT_THIN_MAX && children.length >= 1) {
          const merged = await this.listViaChildren(site, children, 1, hasParams ? params : null);
          if (seq !== this.aggSeq) {
            return;
          }
          if (merged.length > 0) {
            list = merged;
          }
        }
        st.movies = list;
        AggCache.putCategory(site.key, catKey, filtersKey, list);
      }
    } catch (e) {
      st.failed = true;
      Logger.info(TAG, `source ${site.name} failed: ${(e as Error).message}`);
    }
    this.onSourceDone(seq, catKey, filtersKey, scopeKey);
  }

  private onSourceDone(seq: number, catKey: string, filtersKey: string, scopeKey: string): void {
    if (seq !== this.aggSeq) {
      return;
    }
    this.aggDone++;
    this.mergeNow(catKey, filtersKey, scopeKey);
  }

  /** 用当前所有源结果重新合并（每源到达都调用一次，实现"边看边长"） */
  private mergeNow(catKey: string, filtersKey: string, scopeKey: string): void {
    const buckets: SourceBucket[] = [];
    for (let i = 0; i < this.states.length; i++) {
      const st = this.states[i];
      if (st.movies.length > 0) {
        const b = new SourceBucket();
        b.siteName = st.site.name;
        b.movies = st.movies;
        buckets.push(b);
      }
    }
    const list = AggEngine.merge(buckets, AppState.aggSeason());
    this.setSeries(list);
    AggCache.putAgg(catKey, filtersKey, scopeKey, list);
  }

  /** 父类为空/薄时并发拉各子类，轮转交错合并（与 HomeView 同款策略） */
  private async listViaChildren(site: Site, children: TypeClass[], page: number,
                                params: Record<string, string> | null): Promise<Movie[]> {
    const kids = children.slice(0, 10);
    const tasks: Promise<Movie[]>[] = [];
    for (let i = 0; i < kids.length; i++) {
      tasks.push(this.oneChild(site, kids[i].typeId, page, params));
    }
    const parts = await Promise.all(tasks);
    const lists: Movie[][] = [];
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].length > 0) {
        lists.push(parts[i]);
      }
    }
    if (lists.length === 0) {
      return [];
    }
    const out: Movie[] = [];
    const seen = new Set<string>();
    let idx = 0;
    while (out.length < CHILD_MERGE_MAX && idx < CHILD_MERGE_MAX) {
      let added = false;
      for (let li = 0; li < lists.length; li++) {
        const l = lists[li];
        if (idx < l.length) {
          const item = l[idx];
          const k = `${item.siteKey}_${item.vodId}`;
          if (!seen.has(k)) {
            seen.add(k);
            out.push(item);
          }
          added = true;
        }
      }
      if (!added) {
        break;
      }
      idx++;
    }
    return out;
  }

  private async oneChild(site: Site, tid: string, page: number,
                         params: Record<string, string> | null): Promise<Movie[]> {
    try {
      const vp: VideoPage = await CmsApi.list(site, tid, page, params);
      return vp.list;
    } catch (e) {
      return [];
    }
  }

  /** 各源独立分页：所有还有下一页的源统一 +1 页，去重后重新合并 */
  async fetchMore(): Promise<void> {
    if (this.listLoading) {
      return;
    }
    const targets: SourceState[] = [];
    for (let i = 0; i < this.states.length; i++) {
      const st = this.states[i];
      if (st.matched && !st.failed && st.page < st.pageCount) {
        targets.push(st);
      }
    }
    if (targets.length === 0) {
      return;
    }
    const seq = ++this.aggSeq;
    this.listLoading = true;
    const catKey = this.catKey();
    const filtersKey = this.filtersKey();
    const scopeKey = this.scopeKey();
    const tasks: Promise<void>[] = [];
    for (let i = 0; i < targets.length; i++) {
      tasks.push(this.moreOne(targets[i], filtersKey, seq));
    }
    await Promise.all(tasks);
    if (seq === this.aggSeq) {
      this.mergeNow(catKey, filtersKey, scopeKey);
      this.listLoading = false;
    }
  }

  private async moreOne(st: SourceState, filtersKey: string, seq: number): Promise<void> {
    const params: Record<string, string> = {};
    const pk = Object.keys(this.picked);
    for (let i = 0; i < pk.length; i++) {
      if (pk[i] !== 't' && this.picked[pk[i]].length > 0) {
        params[pk[i]] = this.picked[pk[i]];
      }
    }
    const hasParams = Object.keys(params).length > 0;
    try {
      const vp = await CmsApi.list(st.site, st.catTid, st.page + 1, hasParams ? params : null);
      if (seq !== this.aggSeq) {
        return;
      }
      const exist = new Set<string>();
      for (let i = 0; i < st.movies.length; i++) {
        exist.add(`${st.movies[i].siteKey}_${st.movies[i].vodId}`);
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
        st.movies = st.movies.concat(added);
      }
      st.page = vp.page > 0 ? vp.page : st.page + 1;
      if (vp.pageCount > 0) {
        st.pageCount = vp.pageCount;
      }
    } catch (e) {
      st.failed = true;
    }
  }

  private hasMoreAny(): boolean {
    for (let i = 0; i < this.states.length; i++) {
      const st = this.states[i];
      if (st.matched && !st.failed && st.page < st.pageCount) {
        return true;
      }
    }
    return false;
  }

  async onPullRefresh(): Promise<void> {
    if (this.refreshing) {
      return;
    }
    this.refreshing = true;
    AggCache.clearCategory(this.catKey());
    await this.reload(true);
    this.refreshing = false;
  }

  // ===== 交互 =====

  async pickTopClass(c: TypeClass): Promise<void> {
    Haptic.light();
    this.topTab = c.typeId;
    this.curTid = c.typeId;
    this.curTname = c.typeName;
    const children: TypeClass[] = this.classes.filter((cc: TypeClass) => cc.typePid === c.typeId);
    const groups: FilterGroup[] = [];
    if (children.length >= 2) {
      const tg = new FilterGroup('t', '类型');
      for (let i = 0; i < children.length; i++) {
        tg.values.push(new FilterValue(children[i].typeId, children[i].typeName));
      }
      groups.push(tg);
    }
    groups.push(this.defaultBy());
    groups.push(this.defaultYear());
    groups.push(this.defaultArea());
    this.filterGroups = groups;
    this.picked = {};
    this.picked['by'] = 'time'; // 默认按更新时间
    this.showFilter = false;
    await this.reload();
  }

  async pickTopTab(tid: string, tname: string): Promise<void> {
    Haptic.light();
    this.topTab = tid;
    this.curTid = tid;
    this.curTname = tname;
    this.filterGroups = [];
    this.picked = {};
    this.showFilter = false;
    await this.reload();
  }

  async pickFilter(key: string, v: string): Promise<void> {
    this.picked[key] = v;
    if (key === 't') {
      this.curTid = v; // t 参数走 curTid，不进 params
    }
    await this.reload();
  }

  /** 打开系列卡：代表条目优先取当前源（保证与收藏/历史/续播的 siteKey+vodId 一致） */
  private openSeries(it: SeriesItem): void {
    if (it.seasons.length === 0 || it.seasons[0].movies.length === 0) {
      return;
    }
    let pick: Movie = it.seasons[0].movies[0];
    const cur = AppState.currentSite;
    if (cur !== null) {
      let hit = false;
      for (let i = 0; i < it.seasons.length && !hit; i++) {
        const se = it.seasons[i];
        for (let j = 0; j < se.movies.length; j++) {
          if (se.movies[j].siteKey === cur.key) {
            pick = se.movies[j];
            hit = true;
            break;
          }
        }
      }
    }
    Haptic.light();
    const p = new DetailParams();
    p.siteKey = pick.siteKey;
    p.vodId = pick.vodId;
    p.movie = pick;
    // 同系列各季一并带上，详情页可直接显示季切换（快路径，无需再跨源搜索）
    p.series = this.seasonRefsOf(it, cur);
    NavStack.push('Detail', p);
  }

  /** 把系列卡的各季转成 SeasonRef[]；每季取代表条目（优先当前源） */
  private seasonRefsOf(it: SeriesItem, cur: Site | null): SeasonRef[] {
    const refs: SeasonRef[] = [];
    for (let i = 0; i < it.seasons.length; i++) {
      const se = it.seasons[i];
      if (se.movies.length === 0) {
        continue;
      }
      let rep: Movie = se.movies[0];
      if (cur !== null) {
        for (let j = 0; j < se.movies.length; j++) {
          if (se.movies[j].siteKey === cur.key) {
            rep = se.movies[j];
            break;
          }
        }
      }
      const r = new SeasonRef();
      r.season = se.season;
      r.label = se.label.length > 0 ? se.label : `第${se.season}季`;
      r.siteKey = rep.siteKey;
      r.vodId = rep.vodId;
      r.name = rep.name;
      r.remarks = rep.remarks;
      refs.push(r);
    }
    return refs;
  }

  // ===== 分类 chip =====

  private isRecommendAlias(name: string): boolean {
    const n = name.trim();
    for (let i = 0; i < RECOMMEND_ALIASES.length; i++) {
      if (n === RECOMMEND_ALIASES[i]) {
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
    const out: TypeClass[] = [];
    for (let i = 0; i < src.length; i++) {
      if (!this.isRecommendAlias(src[i].typeName)) {
        out.push(src[i]);
      }
    }
    return out;
  }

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

  // 顶部 chip 配色：**与首页（HomeView）同一套**——头部样式在所有页面保持一致（用户要求）。
  // 未选中：半透明深色玻璃底 + 纯白字（不用灰字）；选中：主色实底（选中态允许改底色）
  private chipTextColor(sel: boolean): ResourceColor {
    // 选中：主色实底上保持纯白；未选中：玻璃前景色（浅色模式深字、深色模式纯白）
    return sel ? '#FFFFFF' : $r('app.color.tv_glass_txt');
  }

  private chipBgColor(sel: boolean): ResourceColor {
    return sel ? $r('app.color.tv_primary') : $r('app.color.tv_glass_bg');
  }

  // 筛选钮前景色：展开=主色底上的纯白；有筛选生效=主色；其余=玻璃前景色（与首页同一套）
  private filterTint(): ResourceColor {
    if (this.showFilter) {
      return '#FFFFFF';
    }
    return this.hasActiveFilter() ? $r('app.color.tv_primary') : $r('app.color.tv_glass_txt');
  }

  // 面板选项胶囊：选中=主色实底+白字；未选中=卡片上浮一层的浅底 + 常规文字（不用灰字）
  private optBg(sel: boolean): ResourceColor {
    return sel ? $r('app.color.tv_primary') : $r('app.color.tv_bg_card_hover');
  }

  private optTx(sel: boolean): ResourceColor {
    return sel ? '#FFFFFF' : $r('app.color.tv_text');
  }

  defaultBy(): FilterGroup {
    const by = new FilterGroup('by', '排序');
    by.values.push(new FilterValue('time', '最新'));
    by.values.push(new FilterValue('hits', '最热'));
    by.values.push(new FilterValue('score', '评分'));
    return by;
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
    const areas: string[] = ['大陆', '中国香港', '中国台湾', '美国', '韩国', '日本', '泰国', '英国', '法国', '其他'];
    for (let i = 0; i < areas.length; i++) {
      area.values.push(new FilterValue(areas[i], areas[i]));
    }
    return area;
  }

  // ===== UI =====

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
    .margin({ left: 14, right: 14, bottom: 16 })
    // 入场：淡入 + 轻微缩拢 + 自上滑入；与首页 HomeView 同一套
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
      .combine(TransitionEffect.translate({ y: -8 }))
      .animation({ duration: 260, curve: Curve.Friction }))
  }

  /** 网格列数（与 GridLayout.columns 同一组断点，占位项要跨全列） */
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

  /** 悬浮页头总高（含状态栏避让），与 HomeView 的 headBandH 同一套算法：顶栏 46 + 分类条 10/30/18|10 */
  private headBandH(): number {
    const chips: boolean = this.hasSite && this.classes.length > 0;
    // ★与 HomeView 同一口径：玻璃底边 = 分类条底边 + GLASS_TAIL_VP
    return this.safeTop + 46 + (chips ? 10 + 30 : 0) + GLASS_TAIL_VP;
  }

  /**
   * 页头内容：顶栏 + 分类条（与 HomeView.HeaderStack **同一套规格**）。
   * 用户 2026-11-05："把非聚合状态下的首页头部的设计风格同步到聚合模式下"，
   * 并移除「已聚合 N 个源」计数（收进数据层，不再占页头）。
   */
  @Builder
  HeaderBlock() {
    // 顶栏（高 46 / space 6 / padding 14·6，与 HomeView 一致）
    Row({ space: 6 }) {
      Text('RR影视')
        .fontSize(21)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_primary'))
        // ★不加文字投影（用户 2026-11-07 定稿，与 HomeView 同步）

      Blank()

      // 搜索：圆底图标按钮（tv_glass_thin + 1px 描边，与 HomeView 完全同规格）
      Row() {
        Image($r('app.media.ic_search'))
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
      .accessibilityText('搜索')
      .onClick(() => {
        NavStack.pushPage('Search');
      })

      // 我的：同上
      Row() {
        Image($r('app.media.ic_tab_mine_off'))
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
      .accessibilityText('我的')
      .onClick(() => {
        NavStack.pushPage('Mine');
      })
    }
    .width('100%')
    .height(46)
    // ★左右留白对称（与 HomeView 顶栏同规格，用户 2026-11-07）：right 6 → 14
    .padding({ left: 14, right: 14 })

    // 分类 chip 行（与 HomeView 同规格：高 30 / 圆角 15 / 1px 描边 / 未选中加投影）
    if (this.hasSite && this.classes.length > 0) {
      Row({ space: 8 }) {
        Scroll() {
          Row({ space: 8 }) {
            Text('推荐')
              .fontSize(13)
              .fontColor(this.chipTextColor(this.topTab === ''))
              .height(30)
              .padding({ left: 12, right: 12 })
              .backgroundColor(this.chipBgColor(this.topTab === ''))
              .backgroundBlurStyle(this.topTab === '' ? BlurStyle.NONE : BlurStyle.COMPONENT_THICK,
                { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
              .border({ width: 1, color: $r('app.color.tv_glass_line') })
              .borderRadius(15)
              .onClick(() => {
                this.pickTopTab('', '推荐');
              })
            ForEach(this.topLevelClasses(), (c: TypeClass) => {
              Text(c.typeName)
                .fontSize(13)
                .fontColor(this.chipTextColor(this.topTab === c.typeId))
                .height(30)
                .padding({ left: 12, right: 12 })
                .backgroundColor(this.chipBgColor(this.topTab === c.typeId))
                .backgroundBlurStyle(this.topTab === c.typeId ? BlurStyle.NONE : BlurStyle.COMPONENT_THICK,
                  { colorMode: ThemeColorMode.SYSTEM, scale: Theme.GLASS_BLUR_SCALE })
                .border({ width: 1, color: $r('app.color.tv_glass_line') })
                .borderRadius(15)
                .onClick(() => {
                  this.pickTopClass(c);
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
        // ★右端淡出：与右侧固定的筛选钮交界处渐隐，避免最后一颗 chip 被硬切/压住
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(24) })
        .layoutWeight(1)

        if (this.topTab !== '' && this.filterGroups.length > 0) {
          // 筛选钮：分类 chip 同族胶囊（三态配色与 HomeView 一致）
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
      .width('100%')
      // 与 HomeView 对齐：上 10；下 18（筛选展开时 10，面板贴着分类条）
      .margin({ top: 10, bottom: this.showFilter ? 10 : 18 })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
      // 主体
      if (this.bootError.length > 0) {
        StatusView({
          icon: $r('app.media.ic_warning'),
          title: '配置加载失败',
          detail: this.bootError,
          actionLabel: '重试',
          onAction: () => {
            this.booted = false;
            this.bootError = '';
            this.boot();
          }
        })
      } else if (this.booted && !this.hasSite) {
        StatusView({
          icon: $r('app.media.ic_tv'),
          title: '欢迎使用 RR影视',
          detail: '还没有配置源。先到设置页添加一个 TVBox 配置地址，才能浏览影片',
          actionLabel: '去设置',
          onAction: () => {
            NavStack.pushPage('Settings');
          }
        })
      } else if (this.series.length === 0 && this.listLoading) {
        SkeletonGrid()
      } else if (this.series.length === 0 && this.listError.length > 0) {
        StatusView({
          icon: $r('app.media.ic_warning'),
          title: '加载失败',
          detail: this.listError,
          actionLabel: '重新加载',
          onAction: () => {
            this.loadHome();
          }
        })
      } else if (this.series.length === 0 && !this.listLoading) {
        StatusView({
          icon: $r('app.media.ic_empty'),
          title: '暂无内容',
          detail: '换个分类或筛选条件试试'
        })
      } else {
        Refresh({ refreshing: $$this.refreshing }) {
          Grid() {
            // ★首项占位（悬浮玻璃页头）：让第一排从页头下方开始，同时保留"滚上去能穿过页头"。
            //   `- rowsGap` 抵消行间距，保证与页头底边的视觉间距与改版前一致。
            GridItem() {
              Row().width('100%').height(Math.max(0, this.headBandH() - 12))
            }
            .columnStart(0)
            .columnEnd(this.gridColumnCount() - 1)

            LazyForEach(this.ds, (it: SeriesItem) => {
              GridItem() {
                SeriesCard({
                  item: it,
                  onSelect: (s: SeriesItem) => {
                    this.openSeries(s);
                  }
                })
              }
            }, (it: SeriesItem) => it.key)
          }
          .columnsTemplate(GridLayout.columns(this.winWidth))
          .columnsGap(10)
          .rowsGap(12)
          .cachedCount(8)
          // 开始滑动节目列表即立即收起筛选面板（用户 2026-10-16 要求；同样走隐式动画平滑过渡）
          .onScroll((offset: number, state: ScrollState) => {
            if (this.showFilter) {
              this.getUIContext().animateTo({ duration: 240, curve: Curve.Friction }, () => {
                this.showFilter = false;
              });
            }
          })
          .padding({ left: 14, right: 14, bottom: 16 })
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          .onScrollIndex((first: number, last: number) => {
            // 距末尾 6 张时预取下一页（各源独立 +1 页）
            // ★悬浮页头时第 0 项是占位，真实卡片索引要减 1
            const lastCard: number = last - 1;
            if (this.series.length > 0 && lastCard >= this.series.length - 6 && this.hasMoreAny()) {
              this.fetchMore();
            }
          })
        }
        .layoutWeight(1)
        .width('100%')
        .onRefreshing(() => {
          this.onPullRefresh();
        })
        // ★页头变半径模糊：挂在 Refresh 上（不是 Grid）——下拉刷新会把 Grid 整体下移，
        //   挂在 Grid 上模糊带会跟着走，页头下方会露出一条清晰硬条。
        .linearGradientBlur(
          vp2px(GLASS_RADIUS_VP),
          glassBlurOptions(this.headBandH(), this.winHeight)
        )
      }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.tv_bg'))
      // 内容从 y=0 起滚：海报才能穿到毛玻璃页头下面（页头高度由首项占位让出）
      .padding({ top: 0 })

      // ★页头浮层：与非聚合首页（HomeView.HeaderGlass）同一套
      GlassHeader({ bandH: this.headBandH() - this.safeTop }) {
        this.HeaderBlock()
      }

      // 筛选面板：浮层覆盖（**用 margin 顶到页头下方，不能用 padding** —— padding 会让整块变触摸目标，
      // 页头按钮全部点不动，HomeView 已踩过）
      if (this.showFilter && this.topTab !== '' && this.filterGroups.length > 0) {
        Column() {
          this.FilterPanel()
        }
        .width('100%')
        .margin({ top: this.headBandH() })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.tv_bg'))
  }
}
