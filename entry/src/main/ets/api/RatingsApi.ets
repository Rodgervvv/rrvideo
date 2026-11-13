import { Http, HttpReply } from './Http';
import { Logger } from '../common/Logger';
import { AppState } from '../model/AppState';
import { Movie } from '../model/Models';
import { DoubanApi, DoubanInfo } from './DoubanApi';
import { TitleMeta } from '../common/TitleMeta';

const TAG: string = 'Ratings';

/**
 * 详情页多评分渠道（2026-11-13 第五十六批）。
 *
 * 全部走**直连公开数据**，不依赖任何内置源/第三方 SDK：
 *  · 豆瓣   —— 复用 DoubanApi 的既有结果，由调用方把分数传进来（不重复请求）。
 *  · IMDb   —— 联想接口按片名（中文亦可）拿 tt ID + 英文片名 + 年份，
 *             再用站内 GraphQL 取 ratingsSummary.aggregateRating。
 *  · 烂番茄 —— 用上一步拿到的英文片名搜站内搜索页 → 影片页内嵌 JSON 里的
 *             criticsScore.scorePercent / audienceScore.scorePercent（影评人 / 观众两项）。
 *  · Trakt  —— 官方 API 需要 client_id，属**可选凭据**（设置页填了才请求，没填则该项不显示）。
 *
 * 设计准则（与 CoverApi 一致）：
 *  1. 任一渠道失败/超时/无条目 → 该项留空，UI 自动不渲染，绝不显示占位或猜测值；
 *  2. 结果整体缓存 7 天（部分缺失时缩短到 6 小时，便于下次自愈）；
 *  3. 所有网络异常吞掉，只记日志，不影响详情页其它内容。
 *
 * ⚠️ IMDb GraphQL 是 IMDb 网站自用接口，返回体附带「非商业/受限使用」声明。
 *    本工程是个人技术资产、不上架不商用；若将来对外发布，需换成 OMDb/TMDB 等有许可的 API。
 */

const IMDB_SUGGEST: string = 'https://v3.sg.media-imdb.com/suggests/{p}/{q}.json';
const IMDB_GQL: string = 'https://api.graphql.imdb.com/';
const RT_SEARCH: string = 'https://www.rottentomatoes.com/search?search={q}';
const TRAKT_RATINGS: string = 'https://api.trakt.tv/{kind}/{id}/ratings';

const DESKTOP_UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const RT_HEADERS: Record<string, string> = {
  'User-Agent': DESKTOP_UA,
  'Accept': 'text/html,application/xhtml+xml'
};
const GQL_HEADERS: Record<string, string> = {
  'Content-Type': 'application/json',
  'Origin': 'https://www.imdb.com',
  'x-imdb-client-name': 'imdb-web-next',
  'User-Agent': DESKTOP_UA
};

const CACHE_PREFIX: string = 'ratings_v6|';
const CACHE_TTL_FULL: number = 7 * 24 * 3600 * 1000;
const CACHE_TTL_PARTIAL: number = 3600 * 1000;
// 全空结果（五个渠道都没拿到）只短存 30 分钟：多半是临时限流/超时，
// 存 6 小时会让「豆瓣软限流一次 → 这部片一整天没评分」（2026-11-13 实测踩坑）
const CACHE_TTL_EMPTY: number = 30 * 60 * 1000;
const CACHE_MAX: number = 200;

/** 五个渠道的展示值：空串 = 无数据 = 不渲染。 */
export class RatingsInfo {
  douban: string = '';
  imdb: string = '';
  trakt: string = '';
  rtCritics: string = '';
  rtAudience: string = '';
  imdbId: string = '';
  enTitle: string = '';
  isTv: boolean = false;

  hasAny(): boolean {
    return this.douban.length > 0 || this.imdb.length > 0 || this.trakt.length > 0
      || this.rtCritics.length > 0 || this.rtAudience.length > 0;
  }

  /** 是否所有渠道都拿到了（决定缓存用长 TTL 还是短 TTL） */
  isComplete(): boolean {
    return this.douban.length > 0 && this.imdb.length > 0
      && this.trakt.length > 0 && this.rtCritics.length > 0 && this.rtAudience.length > 0;
  }
}

/** IMDb 联想命中的一条（同时作为后续三家的定位依据）。 */
class ImdbHit {
  id: string = '';
  title: string = '';
  year: number = 0;
  isTv: boolean = false;
}

export class RatingsApi {
  /**
   * @param m 当前影片（用 siteKey+vodId 作缓存键，用 name/year 做匹配）
   * @param db 已匹配的豆瓣信息（评分 + 外文名兜底；可为 null）
   */
  static async lookup(m: Movie, db: DoubanInfo | null): Promise<RatingsInfo> {
    Logger.info(TAG, `lookup start: ${m.name} | ${m.siteKey}|${m.vodId}`);
    const key: string = CACHE_PREFIX + m.siteKey + '_' + m.vodId;
    const hitCache = RatingsApi.readCache(key);
    if (hitCache !== null) {
      // 豆瓣由既有链路提供，取最新值覆盖（豆瓣缓存刷新后这里同步跟上）
      hitCache.douban = db !== null && db.rating > 0 ? db.rating.toFixed(1) : '';
      return hitCache;
    }

    const out = new RatingsInfo();
    out.douban = db !== null && db.rating > 0 ? db.rating.toFixed(1) : '';
    Logger.info(TAG, `probe: cache miss, try suggest by source name`);
    // ★身份识别三层兜底（第五十八批）：
    //   ① 片名元数据学习缓存（一次识别过就长期记住，豆瓣限流也不受影响）
    //   ② 源站标题直连 IMDb 联想（欧美片源名常为英文，此步即命中）
    //   ③ 豆瓣外文名（suggest 的 sub_title / aka）
    let hit: ImdbHit | null = null;
    const meta = TitleMeta.get(m.siteKey, m.vodId);
    if (meta !== null && meta.imdbId.length > 0) {
      hit = new ImdbHit();
      hit.id = meta.imdbId;
      hit.title = meta.enTitle;
      hit.isTv = meta.isTv;
      hit.year = meta.year;
      Logger.info(TAG, `identity by learned meta: ${meta.imdbId} '${meta.enTitle}'`);
    }
    if (hit === null) {
      hit = await RatingsApi.trySuggest(m, m.name);
      Logger.info(TAG, `probe: suggest1 done hit=${hit !== null}`);
    }
    if (hit === null) {
      let ft = db !== null ? db.foreignTitle : '';
      if (ft.length === 0) {
        // 豆瓣缓存是加字段前写的 / 豆瓣未匹配上 → 独立补查一次外文名
        ft = await DoubanApi.foreignTitleOf(m);
        Logger.info(TAG, `foreign title by suggest: '${ft}' for ${m.name}`);
      }
      if (ft.length > 0) {
        hit = await RatingsApi.trySuggest(m, ft);
        if (hit !== null) {
          Logger.info(TAG, `suggest hit by foreign title: ${ft}`);
        }
      }
    }
    if (hit !== null) {
      out.imdbId = hit.id;
      out.enTitle = hit.title;
      out.isTv = hit.isTv;
      // 学习：下次打开（含豆瓣故障期）直接用，不再走识别链路
      TitleMeta.put(m.siteKey, m.vodId, hit.id, hit.title, hit.isTv, hit.year);
      // 三条链路互不依赖（RT 只用英文名、Trakt 只用 tt ID），并发发出
      const jobs: Promise<void>[] = [
        RatingsApi.fillImdb(hit, out),
        RatingsApi.fillRotten(hit, m, out),
        RatingsApi.fillTrakt(hit, out)
      ];
      await Promise.all(jobs);
    }
    RatingsApi.writeCache(key, out);
    Logger.info(TAG, `lookup ${m.name}: douban=${out.douban} imdb=${out.imdb} ` +
      `rt=${out.rtCritics}/${out.rtAudience} trakt=${out.trakt}`);
    return out;
  }

  // ---------- ① IMDb 联想：拿 tt ID + 英文片名 + 年份 ----------

  private static cleanName(name: string): string {
    // 去掉常见季/版本噪声，避免联想接口被「(第二季)」「国语」带偏
    let s = name.replace(/\([^)]*\)/g, '').replace(/（[^）]*）/g, '');
    s = s.replace(/第[一二三四五六七八九十0-9]+季/g, '');
    s = s.replace(/(国语|粤语|中字|双语|原声|HD|蓝光|完整版|全集)/g, '');
    return s.trim();
  }

  private static async trySuggest(m: Movie, rawName: string): Promise<ImdbHit | null> {
    const q = RatingsApi.cleanName(rawName);
    if (q.length === 0) {
      return null;
    }
    const lower = q.toLowerCase();
    const first = lower.substring(0, 1);
    // 非拉丁首字符统一走 q 桶（实测中文片名可命中，服务端按 query 检索）
    const bucket = /^[a-z0-9]$/.test(first) ? first : 'q';
    const url = IMDB_SUGGEST.replace('{p}', bucket).replace('{q}', encodeURIComponent(lower));
    try {
      const r: HttpReply = await Http.requestText('GET', url, '', null, 5000, 8000);
      if (r.code !== 200 || r.text.length === 0) {
        Logger.info(TAG, `suggest http ${r.code} len=${r.text.length} err=${r.err} q=${q}`);
        return null;
      }
      // 返回是 JSONP：imdb$xxx({...}) → 剥壳再解析
      const l = r.text.indexOf('(');
      const rr = r.text.lastIndexOf(')');
      if (l < 0 || rr <= l) {
        Logger.info(TAG, `suggest not jsonp: ${r.text.substring(0, 80)}`);
        return null;
      }
      const obj = JSON.parse(r.text.substring(l + 1, rr)) as Record<string, Object>;
      const arr = obj['d'] as Array<Record<string, Object>>;
      if (arr === null || arr === undefined || arr.length === 0) {
        Logger.info(TAG, `suggest empty: ${q}`);
        return null;
      }
      const wantYear = Number(m.year);
      // 源类型已知（剧/电影）时作硬护栏：类型不符宁可不显示，绝不显示错分
      // （2026-11-13 "幻视任务"实测：2025 同名短片年份差 1 过旧护栏，排在 2026 正主剧集前）
      const srcIsTvKnown = /剧|连续/.test(m.typeName) || /电影/.test(m.typeName);
      const srcIsTv = /剧|连续/.test(m.typeName);
      const normQ = lower.replace(/[^a-z0-9]/g, '');
      let best: ImdbHit | null = null;
      let bestScore = -100;
      for (let i = 0; i < arr.length && i < 8; i++) {
        const d = arr[i];
        const id = typeof d['id'] === 'string' ? d['id'] as string : '';
        const title = typeof d['l'] === 'string' ? d['l'] as string : '';
        const year = typeof d['y'] === 'number' ? d['y'] as number : 0;
        const qid = typeof d['qid'] === 'string' ? d['qid'] as string : '';
        if (id.indexOf('tt') !== 0 || title.length === 0) {
          continue;
        }
        const isTv = qid === 'tvSeries' || qid === 'tvMiniSeries';
        if (srcIsTvKnown && isTv !== srcIsTv) {
          continue;
        }
        // 年份硬护栏：源站年份有效且与候选差 >1 年就跳过（同名/翻拍多）
        if (wantYear > 1900 && year > 1900 && Math.abs(wantYear - year) > 1) {
          continue;
        }
        let score = i === 0 ? 1 : 0; // 联想排序本身有相关性，首条微加权
        if (wantYear > 1900 && year > 1900) {
          score += Math.abs(wantYear - year) === 0 ? 3 : 1;
        }
        const normT = title.toLowerCase().replace(/[^a-z0-9]/g, '');
        if (normT.length > 0 && normT === normQ) {
          score += 1; // 归一化后同名
        }
        if (score > bestScore) {
          bestScore = score;
          const h = new ImdbHit();
          h.id = id;
          h.title = title;
          h.year = year;
          h.isTv = isTv;
          best = h;
        }
      }
      if (best === null) {
        Logger.info(TAG, `suggest no candidate: ${q} (hits=${arr.length} typeKnown=${srcIsTvKnown})`);
      }
      return best;
    } catch (e) {
      Logger.info(TAG, `imdb suggest failed: ${(e as Error).message}`);
    }
    return null;
  }

  // ---------- ② IMDb 评分 ----------

  private static async fillImdb(hit: ImdbHit, out: RatingsInfo): Promise<void> {
    try {
      const body = '{"query":"query { title(id: \\"' + hit.id +
        '\\") { ratingsSummary { aggregateRating voteCount } } }"}';
      const r: HttpReply = await Http.requestText('POST', IMDB_GQL, body, GQL_HEADERS, 6000, 9000);
      if (r.code !== 200 || r.text.length === 0) {
        Logger.info(TAG, `imdb gql http ${r.code} len=${r.text.length} err=${r.err}`);
        return;
      }
      const root = JSON.parse(r.text) as Record<string, Object>;
      const data = root['data'] as Record<string, Object>;
      const title = data['title'] as Record<string, Object>;
      if (title === null || title === undefined) {
        Logger.info(TAG, `imdb gql no title node: ${r.text.substring(0, 120)}`);
        return;
      }
      const summary = title['ratingsSummary'] as Record<string, Object>;
      const v = summary['aggregateRating'];
      if (typeof v === 'number' && (v as number) > 0) {
        out.imdb = (v as number).toFixed(1);
      } else {
        Logger.info(TAG, `imdb gql no rating for ${hit.id}`);
      }
    } catch (e) {
      Logger.info(TAG, `imdb rating failed: ${(e as Error).message}`);
    }
  }

  // ---------- ③ 烂番茄：影评人新鲜度 + 观众爆米花 ----------

  private static async fillRotten(hit: ImdbHit, m: Movie, out: RatingsInfo): Promise<void> {
    try {
      const searchUrl = RT_SEARCH.replace('{q}', encodeURIComponent(hit.title));
      const s: HttpReply = await Http.requestText('GET', searchUrl, '', RT_HEADERS, 6000, 10000);
      if (s.code !== 200 || s.text.length === 0) {
        Logger.info(TAG, `rt search http ${s.code} err=${s.err}`);
        return;
      }
      // 搜索页列出多个同名条目：全部收集（去重、上限 12），类型匹配（剧→/tv/、电影→/m/）排前，
      // 再逐个用年份护栏筛，最多试 3 个页面。
      // 背景（2026-11-13 实测）：搜 MobLand 首个链接是 2023 年同名电影，被年份拒绝后
      // 旧逻辑直接放弃，而正确的 2026 剧集页其实排在后面。
      const allRe = new RegExp('https://www\\.rottentomatoes\\.com/(m|tv)/[a-z0-9_]+', 'g');
      const links: string[] = [];
      let lm = allRe.exec(s.text);
      while (lm !== null && links.length < 12) {
        if (links.indexOf(lm[0]) < 0) {
          links.push(lm[0]);
        }
        lm = allRe.exec(s.text);
      }
      if (links.length === 0) {
        Logger.info(TAG, `rt no link for ${hit.title}`);
        return;
      }
      const wantKind = hit.isTv ? '/tv/' : '/m/';
      const ordered: string[] = [];
      for (let i = 0; i < links.length; i++) {
        if (links[i].indexOf(wantKind) >= 0) {
          ordered.push(links[i]);
        }
      }
      for (let i = 0; i < links.length; i++) {
        if (links[i].indexOf(wantKind) < 0) {
          ordered.push(links[i]);
        }
      }
      const wantYear = Number(m.year);
      // 实测页面有两种年份字段："dateCreated":"2010-07-16" 与 "releaseYear":"2010"
      const dateRe = new RegExp('"dateCreated":"([0-9]{4})');
      const yearRe = new RegExp('"releaseYear":"([0-9]{4})"');
      const cRe = new RegExp('"criticsScore":\\{[^}]*?"scorePercent":"([0-9]+)%"');
      const aRe = new RegExp('"audienceScore":\\{[^}]*?"scorePercent":"([0-9]+)%"');
      for (let i = 0; i < ordered.length && i < 3; i++) {
        const p: HttpReply = await Http.requestText('GET', ordered[i], '', RT_HEADERS, 6000, 12000);
        if (p.code !== 200 || p.text.length === 0) {
          Logger.info(TAG, `rt page http ${p.code} ${ordered[i]}`);
          continue;
        }
        const text = p.text;
        const dm = dateRe.exec(text);
        const ym = yearRe.exec(text);
        const ymText = dm !== null ? dm[1] : (ym !== null ? ym[1] : '');
        if (wantYear > 1900 && ymText.length === 4) {
          const pageYear = Number(ymText);
          // 同名/翻拍很多，年份是最有效的错片护栏；差 >2 年宁可不显示也不显示错分
          if (Math.abs(wantYear - pageYear) > 2) {
            Logger.info(TAG, `rt year reject: page=${pageYear} src=${wantYear} ${ordered[i]}`);
            continue;
          }
        }
        const cm = cRe.exec(text);
        const am = aRe.exec(text);
        if (cm !== null) {
          out.rtCritics = cm[1] + '%';
        }
        if (am !== null) {
          out.rtAudience = am[1] + '%';
        }
        Logger.info(TAG, `rt ${ordered[i]}: critics=${out.rtCritics} audience=${out.rtAudience}`);
        return;
      }
    } catch (e) {
      Logger.info(TAG, `rotten failed: ${(e as Error).message}`);
    }
  }

  // ---------- ④ Trakt（可选凭据） ----------

  private static async fillTrakt(hit: ImdbHit, out: RatingsInfo): Promise<void> {
    const cid = AppState.traktClientId();
    if (cid.length === 0) {
      return; // 没配 client_id → 该渠道直接不显示
    }
    try {
      const kind = hit.isTv ? 'shows' : 'movies';
      const url = TRAKT_RATINGS.replace('{kind}', kind).replace('{id}', hit.id);
      const headers: Record<string, string> = {
        'trakt-api-key': cid,
        'trakt-api-version': '2',
        'Content-Type': 'application/json',
        'User-Agent': DESKTOP_UA
      };
      const r: HttpReply = await Http.requestText('GET', url, '', headers, 6000, 9000);
      if (r.code !== 200 || r.text.length === 0) {
        Logger.info(TAG, `trakt http ${r.code} err=${r.err}`);
        return;
      }
      const o = JSON.parse(r.text) as Record<string, Object>;
      const v = o['rating'];
      if (typeof v === 'number' && (v as number) > 0) {
        out.trakt = (v as number).toFixed(1);
      }
    } catch (e) {
      Logger.info(TAG, `trakt failed: ${(e as Error).message}`);
    }
  }

  // ---------- 缓存 ----------

  private static readCache(key: string): RatingsInfo | null {
    const raw = AppState.getString(key, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      const full = typeof o['full'] === 'boolean' ? o['full'] as boolean : false;
      const empty = typeof o['empty'] === 'boolean' ? o['empty'] as boolean : false;
      const ttl = full ? CACHE_TTL_FULL : (empty ? CACHE_TTL_EMPTY : CACHE_TTL_PARTIAL);
      if (Date.now() - t > ttl) {
        return null;
      }
      const info = new RatingsInfo();
      info.douban = typeof o['douban'] === 'string' ? o['douban'] as string : '';
      info.imdb = typeof o['imdb'] === 'string' ? o['imdb'] as string : '';
      info.trakt = typeof o['trakt'] === 'string' ? o['trakt'] as string : '';
      info.rtCritics = typeof o['rtCritics'] === 'string' ? o['rtCritics'] as string : '';
      info.rtAudience = typeof o['rtAudience'] === 'string' ? o['rtAudience'] as string : '';
      info.imdbId = typeof o['imdbId'] === 'string' ? o['imdbId'] as string : '';
      info.enTitle = typeof o['enTitle'] === 'string' ? o['enTitle'] as string : '';
      info.isTv = typeof o['isTv'] === 'boolean' ? o['isTv'] as boolean : false;
      return info;
    } catch (e) {
      return null;
    }
  }

  private static writeCache(key: string, info: RatingsInfo): void {
    try {
      const o: Record<string, Object> = {
        'douban': info.douban, 'imdb': info.imdb, 'trakt': info.trakt,
        'rtCritics': info.rtCritics, 'rtAudience': info.rtAudience,
        'imdbId': info.imdbId, 'enTitle': info.enTitle, 'isTv': info.isTv,
        'full': info.isComplete(), 'empty': !info.hasAny(), '_t': Date.now()
      };
      AppState.putString(key, JSON.stringify(o));
      AppState.trimCache(CACHE_PREFIX, CACHE_MAX);
    } catch (e) {
      Logger.info(TAG, `cache write failed: ${(e as Error).message}`);
    }
  }
}
