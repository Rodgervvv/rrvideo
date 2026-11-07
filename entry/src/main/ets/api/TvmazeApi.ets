import { Http } from './Http';
import { Logger } from '../common/Logger';
import { TitleKey } from '../common/TitleKey';
import { AppState } from '../model/AppState';
import { Movie } from '../model/Models';

const TAG: string = 'Tvmaze';

/**
 * TVmaze 备用封面源（**无需 key**，2026-11-06 实测）。
 *
 * 为什么选它：
 *   · 豆瓣对一部分港台/日韩/欧美条目未收录，百科也可能没有词条；
 *   · 实测国内直连 `api.tvmaze.com` 200 / ~900ms，中文片名命中率高
 *     （庆余年→Joy of Life、隐秘的角落→The Bad Kids、三体、漫长的季节、狂飙 5/6）；
 *   · 海报 `image.original` 实测 1250×1800 / 400KB，**比豆瓣 l_ratio 的 1080×1620 还大**。
 *
 * 排除项（实测不可达，勿再试）：`zh.wikipedia.org` / `www.wikidata.org` 连接被重置，
 * `api.bgm.tv` 24s 超时；TMDB 需要 API key 且要新增设置项。
 *
 * ★中文查询返回的 `score` 只有 ~0.5，完全没有区分度，**不参与判定**。
 *   只用可验证的结构化信号（年份 / 语种 / 制片国家 / 节目类型）加权，
 *   并要求「唯一候选」——宁可低清，也绝不把别人的海报铺满全屏。
 */
const SEARCH_URL: string = 'https://api.tvmaze.com/search/shows?q=';
const HEADERS: Record<string, string> = {
  'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36',
  'Accept': 'application/json'
};
const TTL_NEG: number = 7 * 24 * 3600 * 1000; // 否定缓存 7 天（不可达/无此剧都走这条）
const NEG_PREFIX: string = 'covern_tvmaze_v1|';
const NEG_MAX: number = 200;
/** 接受阈值：年份精确 + 中文语种 + 类型同族 = 6 起步 */
const ACCEPT_SCORE: number = 5;

export class TvmazeShow {
  id: number = 0;
  name: string = '';
  language: string = '';
  premiered: string = ''; // "2019-11-26"
  type: string = '';      // Scripted / Animation / Reality / Documentary
  country: string = '';   // ISO 国家码（network.country.code）
  image: string = '';     // image.original（拒绝 210 宽的 medium）
  searchScore: number = 0; // 仅日志，不参与判定
  score: number = 0;       // 交叉校验得分
}

export class TvmazeApi {
  /** 该条目是否已被确定性否定（无此剧 / 不可达），命中即零请求 */
  static negCached(siteKey: string, vodId: string): boolean {
    const key = `${NEG_PREFIX}${siteKey}|${vodId}`;
    const raw = AppState.getString(key, '');
    if (raw.length === 0) {
      return false;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      return Date.now() - t < TTL_NEG;
    } catch (e) {
      return false;
    }
  }

  private static storeNeg(siteKey: string, vodId: string): void {
    try {
      AppState.putString(`${NEG_PREFIX}${siteKey}|${vodId}`,
        JSON.stringify({ '_t': Date.now() }));
      AppState.trimCache(NEG_PREFIX, NEG_MAX);
    } catch (e) {
      // 静默：否定缓存只是省请求
    }
  }

  /**
   * 匹配一部剧的封面。返回 null 表示「无可信结果」（含网络失败）。
   * 只有**唯一**一个候选通过阈值时才返回；多个候选一律拒绝。
   */
  static async match(m: Movie): Promise<TvmazeShow | null> {
    if (TvmazeApi.negCached(m.siteKey, m.vodId)) {
      return null;
    }
    // 电影在 TVmaze 里没有条目（它只有剧集），直接放弃，省一次请求
    if (TvmazeApi.isMovie(m)) {
      TvmazeApi.storeNeg(m.siteKey, m.vodId);
      return null;
    }
    const names: string[] = [];
    const push = (v: string): void => {
      const t = v.trim();
      if (t.length >= 2 && names.indexOf(t) < 0) {
        names.push(t);
      }
    };
    push(m.name);
    push(TitleKey.searchName(m.name));
    push(TitleKey.seriesKey(m.name));

    for (let i = 0; i < names.length && i < 2; i++) {
      const list = await TvmazeApi.search(names[i]);
      if (list === null) {
        return null; // 网络/解析失败：不写否定，下次还会试
      }
      const best = TvmazeApi.pick(m, list);
      if (best !== null) {
        Logger.info(TAG,
          `matched: ${m.name} -> ${best.name} (${best.premiered}, ${best.country}/${best.language}, score=${best.score})`);
        return best;
      }
    }
    TvmazeApi.storeNeg(m.siteKey, m.vodId);
    return null;
  }

  /** 搜索一次；网络失败返回 null（调用方据此不写否定缓存） */
  private static async search(q: string): Promise<TvmazeShow[] | null> {
    const url = `${SEARCH_URL}${encodeURIComponent(q)}`;
    let text: string;
    try {
      text = await Http.getText(url, 6000, 8000, HEADERS);
    } catch (e) {
      Logger.info(TAG, `search fail: ${(e as Error).message}`);
      return null;
    }
    const out: TvmazeShow[] = [];
    try {
      const arr = JSON.parse(text) as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length && out.length < 10; i++) {
        const hit = arr[i];
        const raw = hit['show'];
        if (raw === null || raw === undefined) {
          continue;
        }
        const s = TvmazeApi.toShow(raw as Record<string, Object>);
        s.searchScore = typeof hit['score'] === 'number' ? hit['score'] as number : 0;
        out.push(s);
      }
    } catch (e) {
      Logger.info(TAG, `parse fail: ${(e as Error).message}`);
      return null;
    }
    return out;
  }

  private static toShow(d: Record<string, Object>): TvmazeShow {
    const s = new TvmazeShow();
    s.id = typeof d['id'] === 'number' ? d['id'] as number : 0;
    s.name = `${d['name']}` === 'undefined' ? '' : `${d['name']}`;
    s.language = `${d['language']}` === 'undefined' ? '' : `${d['language']}`;
    s.premiered = `${d['premiered']}` === 'undefined' ? '' : `${d['premiered']}`;
    s.type = `${d['type']}` === 'undefined' ? '' : `${d['type']}`;
    // 只取 original：medium 只有 210 宽，比源站 270 还糊
    const img = d['image'];
    if (img !== null && img !== undefined) {
      const im = img as Record<string, Object>;
      s.image = `${im['original']}` === 'undefined' ? '' : `${im['original']}`;
    }
    const net = d['network'];
    if (net !== null && net !== undefined) {
      const n = net as Record<string, Object>;
      const c = n['country'];
      if (c !== null && c !== undefined) {
        s.country = `${(c as Record<string, Object>)['code']}` === 'undefined'
          ? '' : `${(c as Record<string, Object>)['code']}`;
      }
    }
    return s;
  }

  private static isMovie(m: Movie): boolean {
    return m.typeName.indexOf('电影') >= 0 || m.typeName.indexOf('片') === m.typeName.length - 1;
  }

  /**
   * 交叉校验打分（**弃用 TVmaze 自带的 score**）。
   *   +3 首播年份精确相同（最强信号）
   *   +2 中文语种或制片国家 CN/TW/HK
   *   +1 节目类型与源类型同族
   *   −3 年份差 >1（同名不同版）
   *   −2 源是剧、TVmaze 却标 Reality（多半撞到综艺）
   *   −99 源是电影（TVmaze 无电影条目）
   */
  static scoreOf(m: Movie, s: TvmazeShow): number {
    if (TvmazeApi.isMovie(m)) {
      return -99;
    }
    let sc = 0;
    const yr = s.premiered.length >= 4 ? s.premiered.substring(0, 4) : '';
    if (m.year.length >= 4 && yr.length === 4) {
      if (yr === m.year) {
        sc += 3;
      } else if (Math.abs(Number(yr) - Number(m.year)) > 1) {
        sc -= 3;
      }
    }
    if (s.language === 'Chinese' || s.country === 'CN' || s.country === 'TW' || s.country === 'HK') {
      sc += 2;
    }
    const srcTv = m.typeName.indexOf('剧') >= 0 || m.typeName.indexOf('连续') >= 0
      || m.typeName.indexOf('电视') >= 0;
    const srcAnime = m.typeName.indexOf('动漫') >= 0 || m.typeName.indexOf('动画') >= 0;
    const srcVariety = m.typeName.indexOf('综艺') >= 0 || m.typeName.indexOf('真人秀') >= 0;
    if (srcTv && (s.type === 'Scripted' || s.type === 'Documentary')) {
      sc += 1;
    }
    if (srcAnime && s.type === 'Animation') {
      sc += 1;
    }
    if (srcVariety && s.type === 'Reality') {
      sc += 1;
    }
    if (srcTv && s.type === 'Reality') {
      sc -= 2;
    }
    return sc;
  }

  /** 选唯一过阈值者；多个并列 → 全拒绝（宁可低清，不可张冠李戴） */
  private static pick(m: Movie, list: TvmazeShow[]): TvmazeShow | null {
    let best: TvmazeShow | null = null;
    let pass = 0;
    for (let i = 0; i < list.length; i++) {
      const s = list[i];
      s.score = TvmazeApi.scoreOf(m, s);
      if (s.score < ACCEPT_SCORE || s.image.length === 0) {
        continue;
      }
      pass++;
      if (best === null || s.score > best.score) {
        best = s;
      }
    }
    if (pass === 0) {
      return null;
    }
    if (pass > 1) {
      Logger.info(TAG, `reject ambiguous: ${m.name} (${pass} candidates >= ${ACCEPT_SCORE})`);
      return null;
    }
    return best;
  }
}
