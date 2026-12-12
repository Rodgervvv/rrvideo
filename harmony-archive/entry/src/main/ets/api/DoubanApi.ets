import { Http } from './Http';
import { Logger } from '../common/Logger';
import { AppState } from '../model/AppState';
import { Movie } from '../model/Models';
import { TitleKey } from '../common/TitleKey';
import { MovieMeta } from '../common/MovieMeta';

const TAG: string = 'Douban';
// 搜索走网页版联想接口（实测无严格配额；rexxar 的 /search 有按 IP 的匿名配额，惩罚期长）
const SUGGEST_URL: string = 'https://movie.douban.com/j/subject_suggest?q={q}';
const SUBJECT_URL: string = 'https://m.douban.com/rexxar/api/v2/{kind}/{id}';
const DB_HEADERS: Record<string, string> = { 'Referer': 'https://movie.douban.com/' };
const SUB_HEADERS: Record<string, string> = { 'Referer': 'https://m.douban.com/' };
const CACHE_TTL_OK: number = 30 * 24 * 3600 * 1000;   // 命中缓存 30 天
const CACHE_TTL_NONE: number = 6 * 3600 * 1000;  // 否定缓存 6 小时（原 7 天→3 天→6h：限流空响应被误判会锁死整片
                                               //   的豆瓣信息，跨会话必须能自愈）
const CACHE_MAX: number = 200;
const RATE_LIMIT_MS: number = 3 * 60 * 1000;          // 403 后的本进程内静默期（实测匿名配额约 1-2 分钟后恢复）
// 金丝雀：豆瓣必定存在的长青剧。用于区分"软限流空响应"与"真的无此片"——
// 软限流时接口返回 200+空数组，与"确实没有"从响应上完全一致（2026-10-16 "蒸蒸日上"被误锁 6h 的根因）
const CANARY_Q: string = '庆余年';

/**
 * 豆瓣信息（rexxar 移动网页接口，实测字段齐备：评分/评分人数/集数/首播/简介/封面）。
 * confidence：2 = 高置信（自动展示）；1 = 中置信（自动展示，来源标"豆瓣·可能"）。
 */
export class DoubanInfo {
  doubanId: string = '';
  title: string = '';
  // 外文名（2026-11-13 第五十六批）：suggest 的 sub_title / subject 的 aka 提取，
  // 供多评分渠道 IMDb/烂番茄联想兜底（源站多为中文标题，IMDb 联想中文常返回空）。
  foreignTitle: string = '';
  year: string = '';
  isTv: boolean = false;
  episodesCount: number = 0;
  pubdateText: string = '';
  rating: number = 0;
  ratingCount: number = 0;
  coverUrl: string = '';
  intro: string = '';
  directors: string = ''; // 空格连接的人名（元数据缺失补全用）
  actors: string = '';
  confidence: number = 2;
  /**
   * 匹配度三档（2026-11-13 用户定稿）：0 = 低，1 = 高，2 = 完全匹配。
   * 完全匹配 = **所有适用维度全部命中**（标题精确 + 年份相同 + 类型相符 +
   * 集数在适用时相等；电影无集数维度视为通过）；否则按 score ≥4 为高、2-3 为低。
   * UI 显示「匹配度：高/低」，完全匹配不显示。
   */
  matchLevel: number = 1;
  /**
   * 封面专用闸门（与 confidence 分开，2026-11-06）：
   * confidence 2 要求 score≥4（标题+年份+类型+集数都对），但「标题精确 + 年份相同」的
   * score=3 已足以确认是同一部片，只是类型/集数对不上。旧规则把这类片的封面一律丢弃，
   * 导致首屏大图永久停在 270 宽。`coverOk` 只用于「能不能拿这张封面」，不影响评分/简介档位。
   */
  coverOk: boolean = false;
}

/**
 * 豆瓣联动：搜索 → 置信匹配（身份确认是第一原则，置信不足一律返回 null，
 * 界面不出现任何豆瓣信息）→ 结果持久缓存（含否定缓存）+ 限频静默。
 */
export class DoubanApi {
  private static limitedUntil: number = 0;
  // 最近一次 match 是否为"干净结果"（搜索确实执行且拿到响应）：
  // 只有干净结果才允许写否定缓存——限频/网络错误不得污染缓存
  static lastMatchClean: boolean = false;

  // ★请求闸门（2026-11-13）：串行 + 最小间隔。清空缓存后首页多张卡片同时匹配，
  //   瞬时并发正是豆瓣软限流的主因（实测清缓存 1 秒内 6 个词条请求 → 金丝雀探针失败）。
  //   串行化后最坏只是慢一点，远比整站静默 3 分钟好。
  private static queueTail: Promise<void> = Promise.resolve();
  private static lastOpAt: number = 0;
  private static readonly MIN_GAP_MS: number = 380;
  // 单个操作硬超时（真机出现过 Http 层 readTimeout 未生效、连接悬挂）：
  // 没有看门狗时，一个卡死的请求会让整个串行队列永久排队（2026-11-13 实测全站静默）
  private static readonly OP_TIMEOUT_MS: number = 12000;

  static rateLimited(): boolean {
    return Date.now() < DoubanApi.limitedUntil;
  }

  /** 请求闸门：排队执行 fn，两次真实请求之间至少间隔 MIN_GAP_MS */
  private static async withGate<T>(fn: () => Promise<T>): Promise<T> {
    const prev: Promise<void> = DoubanApi.queueTail;
    let done: () => void = (): void => {};
    const slot: Promise<void> = new Promise<void>((resolve) => {
      done = (): void => {
        resolve();
      };
    });
    DoubanApi.queueTail = prev.then((): Promise<void> => slot);
    await prev;
    const gap: number = DoubanApi.MIN_GAP_MS - (Date.now() - DoubanApi.lastOpAt);
    if (gap > 0) {
      await new Promise<void>((resolve) => {
        setTimeout(() => {
          resolve();
        }, gap);
      });
    }
    try {
      // 看门狗：fn 若悬挂，到点强制失败并释放队列（Promise.race 双方都挂监听，
      // 超时后拒绝不会变成 unhandled rejection）
      let timedOut: boolean = false;
      const watchdog: Promise<T> = new Promise<T>((_resolve, reject) => {
        setTimeout(() => {
          timedOut = true;
          reject(new Error('douban op timeout'));
        }, DoubanApi.OP_TIMEOUT_MS);
      });
      const result = await Promise.race<T>([fn(), watchdog]);
      if (timedOut) {
        Logger.info(TAG, 'gate watchdog fired');
      }
      return result;
    } finally {
      DoubanApi.lastOpAt = Date.now();
      done();
    }
  }

  // 软限流标记：接口 200 但返回空（经金丝雀探测判定为限流而非真的无此片）时调用，
  // 进入静默期。与 403 走同一条限流通道，避免继续密集打接口。
  static markSoftLimited(): void {
    const until = Date.now() + RATE_LIMIT_MS;
    if (until > DoubanApi.limitedUntil) {
      DoubanApi.limitedUntil = until;
    }
  }

  // ★一次性迁移（2026-10-16 "蒸蒸日上"被误锁事件）：旧版本可能把软限流的空响应
  //   误判为"确认豆瓣无此片"并写入否定缓存（none:true，锁 6h）。本版本起否定缓存
  //   必须过金丝雀校验；同时把历史遗留的否定条目清掉一次（用标记键保证只跑一次）。
  static purgeStaleNegatives(): void {
    if (AppState.getString('douban_negpurge_v1', '0') === '1') {
      return;
    }
    try {
      const n = AppState.purgeCacheIf('douban_v10|', '"none":true');
      AppState.putString('douban_negpurge_v1', '1');
      Logger.info(TAG, `purge stale negatives: ${n}`);
    } catch (e) {
      Logger.info(TAG, `purge fail: ${(e as Error).message}`);
    }
  }

  /**
   * 多评分渠道兜底（2026-11-13）：独立查一次豆瓣联想，只取外文名。
   * 不依赖豆瓣信息缓存新旧——老缓存没有 foreignTitle 字段时也能补上；
   * 候选必须标题沾边（与 DoubanMatcher 同规则），防止拿到别的片的英文名。
   */
  static async foreignTitleOf(m: Movie): Promise<string> {
    const list = await DoubanApi.search(m.name);
    if (list === null) {
      return '';
    }
    const base = DoubanMatcher.norm(m.name);
    for (let i = 0; i < list.length; i++) {
      const c = list[i];
      if (c.foreignTitle.length === 0) {
        continue;
      }
      const cb = DoubanMatcher.norm(c.title);
      if (cb === base || (cb.length >= 2 && base.length >= 2
        && (cb.indexOf(base) === 0 || base.indexOf(cb) === 0))) {
        return c.foreignTitle;
      }
    }
    return '';
  }

  // 搜索（网页版联想接口）；无法确认（限频/网络错误）返回 null，明确搜到 0 条返回 []
  static async search(q: string): Promise<DoubanInfo[] | null> {
    if (DoubanApi.rateLimited() || q.trim().length === 0) {
      return null;
    }
    const url = SUGGEST_URL.replace('{q}', encodeURIComponent(q));
    let text: string;
    try {
      text = await DoubanApi.withGate<string>(() => Http.getText(url, 6000, 10000, DB_HEADERS));
    } catch (e) {
      const msg = (e as Error).message;
      if (msg.indexOf('403') >= 0) {
        DoubanApi.limitedUntil = Date.now() + RATE_LIMIT_MS;
        Logger.info(TAG, `suggest 403, rate limited for ${RATE_LIMIT_MS / 60000}min`);
      } else {
        Logger.info(TAG, `suggest fail: ${msg}`);
      }
      return null;
    }
    return DoubanApi.parseSuggest(text);
  }

  // 条目详情（补齐评分/集数/首播/简介）；kind 猜错（404）自动换另一种
  static async subject(kind: string, id: string): Promise<DoubanInfo | null> {
    if (kind !== 'tv' && kind !== 'movie') {
      kind = 'movie';
    }
    const first = await DoubanApi.subjectOnce(kind, id);
    if (first !== null) {
      return first;
    }
    const other = kind === 'tv' ? 'movie' : 'tv';
    return DoubanApi.subjectOnce(other, id);
  }

  private static async subjectOnce(kind: string, id: string): Promise<DoubanInfo | null> {
    const url = SUBJECT_URL.replace('{kind}', kind).replace('{id}', id);
    let text: string;
    try {
      text = await DoubanApi.withGate<string>(() => Http.getText(url, 6000, 10000, SUB_HEADERS));
    } catch (e) {
      const msg = (e as Error).message;
      if (msg.indexOf('403') >= 0) {
        DoubanApi.limitedUntil = Date.now() + RATE_LIMIT_MS;
        Logger.info(TAG, `subject 403, rate limited for ${RATE_LIMIT_MS / 60000}min`);
      }
      return null;
    }
    try {
      const d = JSON.parse(text) as Record<string, Object>;
      const info = new DoubanInfo();
      info.doubanId = id;
      info.title = DoubanApi.str(d, 'title');
      info.year = DoubanApi.str(d, 'year');
      info.isTv = kind === 'tv';
      info.episodesCount = DoubanApi.num(d, 'episodes_count');
      const pub = d['pubdate'];
      if (Array.isArray(pub) && pub.length > 0) {
        // "2019-11-26(中国大陆)" → "2019-11-26"
        info.pubdateText = `${pub[0]}`.replace(/\(.*\)/, '').trim();
      }
      const rating = d['rating'] as Record<string, Object> | null;
      if (rating !== null && rating !== undefined && typeof rating['value'] === 'number') {
        info.rating = rating['value'] as number;
        info.ratingCount = typeof rating['count'] === 'number' ? rating['count'] as number : 0;
      }
      info.coverUrl = DoubanApi.str(d, 'cover_url');
      info.intro = DoubanApi.str(d, 'intro');
      info.foreignTitle = DoubanApi.pickForeign(d);
      info.directors = DoubanApi.names(d, 'directors');
      info.actors = DoubanApi.names(d, 'actors');
      return info;
    } catch (e) {
      Logger.info(TAG, `subject parse fail: ${(e as Error).message}`);
      return null;
    }
  }

  // ===== 置信匹配 =====

  // 带缓存的匹配入口（Detail 调用）。sourceEpCount = 源解析出的总集数（未知传 0）
  static async cachedMatch(m: Movie, sourceEpCount: number): Promise<DoubanInfo | null> {
    DoubanApi.purgeStaleNegatives(); // 一次性迁移：清掉历史误判的否定缓存（有标记键，只跑一次）
    // ★集数兜底（2026-11-13）：首页角标等调用方没有播出列表（传 0），此时匹配器拿不到
    //   集数维度 → 连载剧会被误判成"完全匹配"并写入缓存。统一用备注里的集数补上。
    if (sourceEpCount <= 0 && m.remarks.length > 0) {
      sourceEpCount = MovieMeta.epFromRemark(m.remarks);
    }
    const key = `douban_v10|${m.siteKey}|${m.vodId}`;
    const raw = AppState.getString(key, '');
    if (raw.length > 0) {
      try {
        const o = JSON.parse(raw) as Record<string, Object>;
        const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
        if (Date.now() - t < (o['none'] === true ? CACHE_TTL_NONE : CACHE_TTL_OK)) {
          if (o['none'] === true) {
            Logger.info(TAG, `negative cache hit: ${m.name}`);
            return null;
          }
          const info = new DoubanInfo();
          info.doubanId = `${o['doubanId']}`;
          info.title = `${o['title']}`;
          info.year = `${o['year']}`;
          info.isTv = o['isTv'] === true;
          info.episodesCount = typeof o['episodesCount'] === 'number' ? o['episodesCount'] as number : 0;
          info.pubdateText = `${o['pubdateText']}`;
          info.rating = typeof o['rating'] === 'number' ? o['rating'] as number : 0;
          info.ratingCount = typeof o['ratingCount'] === 'number' ? o['ratingCount'] as number : 0;
          info.intro = `${o['intro']}`;
          info.coverUrl = `${o['coverUrl']}` === 'undefined' ? '' : `${o['coverUrl']}`;
          info.foreignTitle = `${o['foreignTitle']}` === 'undefined' ? '' : `${o['foreignTitle']}`;
          info.directors = `${o['directors']}`;
          info.actors = `${o['actors']}`;
          info.confidence = typeof o['confidence'] === 'number' ? o['confidence'] as number : 1;
          // 老缓存无 matchLevel → 按 confidence 回落（高/低），绝不误判成"完全匹配"
          info.matchLevel = typeof o['matchLevel'] === 'number'
            ? o['matchLevel'] as number
            : (info.confidence >= 2 ? 1 : 0);
          info.coverOk = typeof o['coverOk'] === 'boolean'
            ? o['coverOk'] as boolean
            : (info.confidence >= 2);
          return info;
        }
      } catch (e) {
        // 缓存损坏：重新匹配
      }
    }
    const info = await DoubanMatcher.match(m, sourceEpCount);
    if (info !== null) {
      DoubanApi.storeCache(key, info);
    } else if (DoubanApi.lastMatchClean) {
      // 仅在"确认无匹配"时写否定缓存；限频/网络失败不写，避免瞬时故障污染 7 天
      DoubanApi.storeCache(key, null);
    }
    return info;
  }

  // 只读缓存：取 previously 匹配过的豆瓣信息，绝不发起网络请求（播放器/列表角标用）
  static cachedOnly(siteKey: string, vodId: string): DoubanInfo | null {
    const key = `douban_v10|${siteKey}|${vodId}`;
    const raw = AppState.getString(key, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      if (o['none'] === true) {
        return null;
      }
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      if (Date.now() - t >= CACHE_TTL_OK) {
        return null;
      }
      const info = new DoubanInfo();
      info.doubanId = `${o['doubanId']}`;
      info.title = `${o['title']}`;
      info.year = `${o['year']}`;
      info.isTv = o['isTv'] === true;
      info.episodesCount = typeof o['episodesCount'] === 'number' ? o['episodesCount'] as number : 0;
      info.pubdateText = `${o['pubdateText']}`;
      info.rating = typeof o['rating'] === 'number' ? o['rating'] as number : 0;
      info.ratingCount = typeof o['ratingCount'] === 'number' ? o['ratingCount'] as number : 0;
      info.intro = `${o['intro']}`;
      info.coverUrl = `${o['coverUrl']}` === 'undefined' ? '' : `${o['coverUrl']}`;
      info.foreignTitle = `${o['foreignTitle']}` === 'undefined' ? '' : `${o['foreignTitle']}`;
      info.directors = `${o['directors']}`;
      info.actors = `${o['actors']}`;
      info.confidence = typeof o['confidence'] === 'number' ? o['confidence'] as number : 1;
      // 老缓存无 matchLevel → 按 confidence 回落（高/低），绝不误判成"完全匹配"
      info.matchLevel = typeof o['matchLevel'] === 'number'
        ? o['matchLevel'] as number
        : (info.confidence >= 2 ? 1 : 0);
      // 老缓存无该字段 → 回落旧规则（confidence>=2），不会突然放宽
      info.coverOk = typeof o['coverOk'] === 'boolean'
        ? o['coverOk'] as boolean
        : (info.confidence >= 2);
      return info;
    } catch (e) {
      return null;
    }
  }

  /**
   * 大图封面：豆瓣图床的尺寸段可替换（实测同一张图 s_ratio_poster=270x405、
   * m_ratio=540x810、l_ratio=1080x1620）。首屏海报是全屏显示，而采集站海报普遍只有 270 宽，
   * 直接铺满会放大近 5 倍发虚——所以首屏优先用豆瓣大图（同一张海报，只是分辨率更高）。
   * 非豆瓣图床原样返回。
   */
  static largerCover(url: string): string {
    if (url.indexOf('doubanio.com') < 0) {
      return url;
    }
    return url.replace('/s_ratio_poster/', '/l_ratio_poster/')
      .replace('/m_ratio_poster/', '/l_ratio_poster/');
  }

  // 只读缓存：仅评分（0 = 无）
  static cachedRating(siteKey: string, vodId: string): number {
    const info = DoubanApi.cachedOnly(siteKey, vodId);
    return info !== null ? info.rating : 0;
  }

  private static storeCache(key: string, info: DoubanInfo | null): void {
    try {
      let value: string;
      if (info === null) {
        value = JSON.stringify({ 'none': true, '_t': Date.now() });
      } else {
        value = JSON.stringify({
          'doubanId': info.doubanId, 'title': info.title, 'year': info.year,
          'isTv': info.isTv, 'episodesCount': info.episodesCount,
          'pubdateText': info.pubdateText, 'rating': info.rating,
          'ratingCount': info.ratingCount, 'intro': info.intro,
          'coverUrl': info.coverUrl, 'foreignTitle': info.foreignTitle,
          'directors': info.directors, 'actors': info.actors,
          'confidence': info.confidence, 'coverOk': info.coverOk,
          'matchLevel': info.matchLevel, '_t': Date.now()
        });
      }
      AppState.putString(key, value);
      AppState.trimCache('douban_v10|', CACHE_MAX);
    } catch (e) {
      Logger.info(TAG, `cache store fail: ${(e as Error).message}`);
    }
  }

  private static str(d: Record<string, Object>, k: string): string {
    return d[k] !== undefined && d[k] !== null ? `${d[k]}` : '';
  }

  /** 外文名提取：original_title 优先，aka 里挑第一个含拉丁字母的条目（英文名供 IMDb 联想）。 */
  private static pickForeign(d: Record<string, Object>): string {
    const orig = DoubanApi.str(d, 'original_title');
    if (orig.length > 0 && DoubanApi.hasLatin(orig)) {
      return orig;
    }
    const aka = d['aka'];
    if (Array.isArray(aka)) {
      const items = aka as Array<string>;
      for (let i = 0; i < items.length; i++) {
        const s = `${items[i]}`;
        if (s.length > 0 && DoubanApi.hasLatin(s)) {
          return s;
        }
      }
    }
    return '';
  }

  private static hasLatin(s: string): boolean {
    return /[a-zA-Z]/.test(s);
  }

  private static num(d: Record<string, Object>, k: string): number {
    return typeof d[k] === 'number' ? d[k] as number : 0;
  }

  // [{"name":"张若昀"},...] → "张若昀、李沁"（最多 5 个；与主演 chips 拆分规则配合）
  private static names(d: Record<string, Object>, k: string): string {
    const arr = d[k];
    if (!Array.isArray(arr)) {
      return '';
    }
    const out: string[] = [];
    const items = arr as Array<Record<string, Object>>;
    for (let i = 0; i < items.length && out.length < 5; i++) {
      const name = items[i] !== null && items[i] !== undefined ? `${items[i]['name']}` : '';
      if (name.length > 0) {
        out.push(name);
      }
    }
    return out.join('、');
  }

  // suggest 响应：[{id,title,year,episode,img,type,url}]（type 恒 'movie' 不可信，
  // 剧集带 episode 字段 → 以此判 tv；评分 suggest 不带，由 subject 阶段填充）
  private static parseSuggest(text: string): DoubanInfo[] {
    const out: DoubanInfo[] = [];
    const arr = JSON.parse(text) as Array<Record<string, Object>>;
    for (let i = 0; i < arr.length && out.length < 5; i++) {
      try {
        const it = arr[i];
        const info = new DoubanInfo();
        info.doubanId = DoubanApi.str(it, 'id');
        info.title = DoubanApi.str(it, 'title');
        info.year = DoubanApi.str(it, 'year');
        const ep = DoubanApi.str(it, 'episode');
        info.isTv = ep.length > 0;
        info.episodesCount = Number(ep) || 0;
        info.coverUrl = DoubanApi.str(it, 'img');
        info.foreignTitle = DoubanApi.str(it, 'sub_title');
        if (info.doubanId.length === 0 || info.title.length === 0) {
          continue;
        }
        out.push(info);
      } catch (e) {
        // 单条解析失败不影响其余候选
      }
    }
    return out;
  }
}

/**
 * 身份匹配器：标题归一化（含季标记）+ 年份 + 类型 + 集数交叉验证。
 * 规则：标题必须至少沾边（否则无论元数据多像都不匹配）；
 *       总分 ≥4 高置信、2-3 中置信、其余 null（界面不展示）。
 */
export class DoubanMatcher {
  static async match(m: Movie, sourceEpCount: number): Promise<DoubanInfo | null> {
    DoubanApi.lastMatchClean = false;
    if (m.name.trim().length === 0 || DoubanApi.rateLimited()) {
      return null;
    }
    // ★检索增强：逐个变体尝试（原标题 → 去括号/语种 → 去季主标题），首个有候选的即采用
    const variants = DoubanMatcher.queryVariants(m.name);
    let candidates: DoubanInfo[] | null = null;
    let anyFail = false;
    for (let i = 0; i < variants.length; i++) {
      const r = await DoubanApi.search(variants[i]);
      if (r === null) {
        anyFail = true; // 该变体无法确认（限频/网络）：继续试下一个，但**不可**据此写否定缓存
        continue;
      }
      if (r.length > 0) {
        candidates = r;
        if (i > 0) {
          Logger.info(TAG, `search hit by variant#${i}: ${m.name} -> ${variants[i]}`);
        }
        break;
      }
    }
    if (candidates === null) {
      // 只有"所有变体都干净地返回空"才算确认豆瓣无此片
      if (!anyFail) {
        // ★金丝雀校验（2026-10-16 "蒸蒸日上"被误锁事件）：豆瓣软限流时返回 200+空数组，
        //   与"真的没有这部片"从响应上无法区分。写否定缓存前先探测一个必定存在的片名：
        //   金丝雀也空 → 判定软限流，进入静默期且**不写**否定缓存（否则整片被锁 6h）。
        const canary = await DoubanApi.search(CANARY_Q);
        if (canary === null || canary.length === 0) {
          DoubanApi.markSoftLimited();
          Logger.info(TAG, `canary empty -> soft throttled, skip negative: ${m.name}`);
          return null; // lastMatchClean 保持 false（入口已置 false）
        }
      }
      DoubanApi.lastMatchClean = !anyFail;
      return null;
    }
    DoubanApi.lastMatchClean = true;
    const baseSrc = DoubanMatcher.norm(m.name); // 主标题（已去季/语种/括号）
    if (baseSrc.length < 2) {
      return null;
    }
    const seasonSrc = DoubanMatcher.seasonNum(m.name);
    const srcKind = MovieMeta.kindOf(m.typeName);
    const srcIsTv = srcKind === 1;
    const srcIsMovie = srcKind === 0;
    let best: DoubanInfo | null = null;
    let bestScore = -1;
    for (let i = 0; i < candidates.length; i++) {
      const c = candidates[i];
      const baseC = DoubanMatcher.norm(c.title);
      if (baseC.length < 2) {
        continue;
      }
      const seasonC = DoubanMatcher.seasonNum(c.title);
      // ★季冲突直接否决：双方都标了季且不同 → 是同一部剧的**别的季**，
      //   不能当成同一部（否则会拿到别季的海报/评分）。
      const seasonClash: boolean = seasonSrc > 0 && seasonC > 0 && seasonSrc !== seasonC;
      let score = 0;
      if (baseSrc === baseC) {
        if (seasonClash) {
          continue;
        }
        score += 2;
      } else if (baseSrc.length >= 2 && (baseC.indexOf(baseSrc) === 0 || baseSrc.indexOf(baseC) === 0)) {
        if (seasonClash) {
          continue;
        }
        score += 1;
      } else {
        continue; // 标题必须至少沾边
      }
      if (m.year.length > 0 && c.year.length > 0) {
        const dy = Math.abs(Number(m.year) - Number(c.year));
        if (dy === 0) {
          score += 1;
        } else if (dy > 1) {
          score -= 1;
        }
      }
      if (srcIsTv && c.isTv) {
        score += 1;
      } else if (srcIsMovie && !c.isTv) {
        score += 1;
      } else if ((srcIsTv || srcIsMovie) && ((srcIsTv && !c.isTv) || (srcIsMovie && c.isTv))) {
        score -= 2;
      }
      if (sourceEpCount > 0 && c.episodesCount > 0) {
        if (sourceEpCount === c.episodesCount) {
          score += 1;
        } else if (sourceEpCount > c.episodesCount * 1.5) {
          score -= 1; // 源集数远多于豆瓣：可疑（可能撞到别的季/特别篇）
        }
        // 源少于豆瓣：连载更新中，不罚
      }
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    if (best === null || bestScore < 2) {
      Logger.info(TAG, `match low confidence (${bestScore}): ${m.name}`);
      return null;
    }
    best.confidence = bestScore >= 4 ? 2 : 1;
    // matchLevel（完全/高/低）不在这里定：需等 subject 详情补齐年份/集数后再算，
    // 否则电影/连载剧的「集数维度」判定不准（见下方计算注释）
    // 封面闸门与置信档位分离：标题精确+年份相同即可出封面（见 isTitleYearExact 注释）
    best.coverOk = bestScore >= 4 || DoubanMatcher.isTitleYearExact(m, best);
    // 条目详情：评分/集数/首播/简介/演职人员（suggest 只带身份字段，评分等必须二次拉取）
    const detail = await DoubanApi.subject(best.isTv ? 'tv' : 'movie', best.doubanId);
    if (detail !== null) {
      best.title = detail.title;
      if (detail.year.length > 0) {
        best.year = detail.year; // 详情缺年份时保留 suggest 的年份（匹配度判定要用）
      }
      best.isTv = detail.isTv;
      if (detail.episodesCount > 0) {
        best.episodesCount = detail.episodesCount;
      }
      best.pubdateText = detail.pubdateText;
      best.rating = detail.rating;
      best.ratingCount = detail.ratingCount;
      if (detail.coverUrl.length > 0) {
        best.coverUrl = detail.coverUrl;
      }
      best.intro = detail.intro;
      best.directors = detail.directors;
      best.actors = detail.actors;
      if (detail.foreignTitle.length > 0) {
        best.foreignTitle = detail.foreignTitle; // aka 提取；suggest 的 sub_title 兜底已在 best 上
      }
    } else {
      Logger.info(TAG, `subject fetch failed, candidate-only: ${best.title}`);
    }
    // ---------- 匹配度三档（2026-11-13 修正） ----------
    // 旧定义靠"凑满 5 分"，但电影没有集数维度 → 上限只有 4 分，完全匹配永远不可达。
    // 新定义：**所有适用维度全部命中**才算完全匹配，不适用（电影无集数）即视为通过：
    //   标题精确相等 + 年份双方都有且相同 + 类型双方已知且相符
    //   + 集数（双方都有且有剧集意义时必须相等）
    // 任一维度缺失（如源站无年份/类型未知）都不算完全匹配 —— 宁严勿松，
    // 因为"完全匹配"在 UI 上意味着不显示匹配度，必须真的可信。
    const bBaseC = DoubanMatcher.norm(best.title);
    const titleExact: boolean = baseSrc === bBaseC;
    const yearSame: boolean = m.year.length > 0 && best.year.length > 0
      && Number(m.year) === Number(best.year);
    const typeSame: boolean = srcKind >= 0
      && ((srcIsTv && best.isTv) || (srcIsMovie && !best.isTv));
    const epsApplicable: boolean = sourceEpCount > 0 && best.episodesCount > 0;
    const epsSame: boolean = !epsApplicable || sourceEpCount === best.episodesCount;
    // 剧集必须真的校验过集数才算完全匹配（电影无集数维度，不要求）
    const epsRequired: boolean = !best.isTv || epsApplicable;
    // 年份「明确冲突」才降级：源站缺年份很常见，不能因此打成低
    const yearConflict: boolean = m.year.length > 0 && best.year.length > 0
      && Number(m.year) !== Number(best.year);
    // 三档：全部适用维度命中→完全匹配（不显示）；
    //       标题精确且年份无冲突（类型/集数不确定，如动画类型未知）→高；
    //       标题只有前缀包含关系或年份明确冲突 →低
    best.matchLevel = (titleExact && yearSame && typeSame && epsSame && epsRequired) ? 2
      : ((titleExact && !yearConflict) ? 1 : 0);
    Logger.info(TAG, `matched: ${m.name} -> ${best.title} (id=${best.doubanId}, score=${bestScore}, ` +
      `level=${best.matchLevel}, exact=${titleExact}/${yearSame}/${typeSame}/${epsSame})`);
    return best;
  }

  /**
   * **检索增强**：给出有序的查询变体（用户 2026-10-16 报障「你却爱着一个他(原声)」搜不到）。
   * 源站标题常带尾随描述（(原声)/(国语版)/【粤语】等），整串丢给豆瓣联想会返回空数组；
   * 依次尝试：① 原标题 → ② 去括号与语种标记（保留季）→ ③ 去季的主标题。
   * 首个返回非空候选的变体即采用（见 match）。
   */
  static queryVariants(name: string): string[] {
    const out: string[] = [];
    const push = (v: string): void => {
      const t = v.trim();
      if (t.length > 0 && out.indexOf(t) < 0) {
        out.push(t);
      }
    };
    push(name);
    try {
      const simple = TitleKey.searchName(name);
      const series = TitleKey.seriesKey(name);
      // ★只追加"与原名不同"的变体（2026-10-16 实测教训）：变体把请求量放大 3 倍，
      //   干净标题（如「蒸蒸日上」）连发 3 次会把豆瓣匿名配额打爆 → 空响应被判成"无此片"
      //   → 整片信息缺失。现在：干净标题只发 1 次；只有带括号/语种标记的才追加。
      if (simple.length > 0 && simple !== name.trim()) {
        push(simple);
      }
      if (series.length > 0 && series !== name.trim() && series !== simple) {
        push(series);
      }
    } catch (e) {
      // 归一化异常：至少保留原标题
    }
    return out;
  }

  /**
   * 主标题归一：**与聚合侧共用同一套规则**（TitleKey.seriesKey）——
   * 去括号（别名/年份/括号内的语种与季数标记）、去「国语/粤语/普通话/国配/中字…」
   * （含括号内与中段写法）、去季标记、去标点空白。
   * 这样「诛仙（国语）」「诛仙 粤语版」「诛仙第2季」「诛仙（第二季）」都能对到「诛仙」。
   */
  static norm(s: string): string {
    return TitleKey.seriesKey(s);
  }

  /**
   * 封面专用身份确认：**归一化后标题完全相等 + 年份相同**。
   *
   * 为什么单独一条（2026-11-06 报障「首屏大图永久低清」）：
   *   `confidence` 要求 score≥4，而 score 里含「类型相符 +1」「集数相同 +1」。
   *   源站经常把电影标成「剧情片」、或压根不给集数 → 这两分拿不到，score 只能到 3，
   *   于是 confidence=1，旧规则就把封面丢了 —— 明明标题和年份都精确对上。
   *   这里只放行「标题精确 + 年份精确」这一种最硬的组合（前缀包含、缺年份一律不放行）。
   */
  static isTitleYearExact(m: Movie, c: DoubanInfo): boolean {
    const a = DoubanMatcher.norm(m.name);
    const b = DoubanMatcher.norm(c.title);
    if (a.length < 2 || b.length < 2 || a !== b) {
      return false;
    }
    return m.year.length >= 4 && c.year.length >= 4 && m.year === c.year;
  }

  /** 季号（0 = 无季标记） */
  static seasonNum(n: string): number {
    return TitleKey.seasonOf(n);
  }
}
