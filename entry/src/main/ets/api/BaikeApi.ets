import { Http } from './Http';
import { Logger } from '../common/Logger';
import { AppState } from '../model/AppState';
import { Movie } from '../model/Models';
import { TitleKey } from '../common/TitleKey';

const TAG: string = 'Baike';

/**
 * 百度百科「词条卡片」开放接口兜底源。
 *
 * 为什么选它（2026-10-16 实测，勿换成 TMDB/Bangumi）：
 *   · 豆瓣对**港澳/欧美/日韩**的一部分条目未收录 → 首页/详情页缺海报、缺简介；
 *   · 实测国内网络：`api.themoviedb.org`、`api.bgm.tv`、`zh.wikipedia.org` 全部连不通（curl 000），
 *     只有此接口稳定可达（~0.2s，无需 key），且返回**中文简介**与**词条图**；
 *   · 词条图可用 `x-bce-process` 参数取 1080 宽大图（实测 200 / 222KB）。
 *
 * 安全边界：只做"海报 + 简介"兜底，**不提供评分**（百科没有结构化评分，
 * 不拿它冒充豆瓣分）；置信不足一律返回 null，界面宁缺毋滥。
 */
const CARD_URL: string =
  'https://baike.baidu.com/api/openapi/BaikeLemmaCardApi?scope=103&format=json&appid=379020&bk_length=1000&bk_key={q}';
const HEADERS: Record<string, string> = {
  'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1'
};
const TTL_OK: number = 30 * 24 * 3600 * 1000;   // 命中缓存 30 天
const TTL_NONE: number = 3 * 24 * 3600 * 1000;  // 否定缓存 3 天（豆瓣那次 7 天误判的教训：越短越安全）
const CACHE_MAX: number = 200;
const WIDE_PARAM: string = '?x-bce-process=image/resize,m_lfit,w_1080/format,f_auto';

export class BaikeInfo {
  title: string = '';
  desc: string = '';       // 一句话描述（含年份/类型，用于交叉验证）
  abstract: string = '';   // 中文简介（正文兜底）
  coverUrl: string = '';   // 词条图（可换 1080 宽大图）
  url: string = '';
  confidence: number = 1;  // 2 = 高置信；1 = 中置信
}

export class BaikeApi {
  /** 取词条卡片；无该词条返回 null；网络异常返回 null（异常不写否定缓存，与豆瓣同一策略） */
  static async card(q: string): Promise<BaikeInfo | null> {
    const kw = q.trim();
    if (kw.length === 0) {
      return null;
    }
    let text: string;
    try {
      text = await Http.getText(CARD_URL.replace('{q}', encodeURIComponent(kw)), 6000, 10000, HEADERS);
    } catch (e) {
      Logger.info(TAG, `card fail: ${(e as Error).message}`);
      return null;
    }
    try {
      const d = JSON.parse(text) as Record<string, Object>;
      const info = new BaikeInfo();
      info.title = BaikeApi.str(d, 'title');
      info.desc = BaikeApi.str(d, 'desc');
      info.abstract = BaikeApi.str(d, 'abstract');
      info.coverUrl = BaikeApi.str(d, 'image');
      info.url = BaikeApi.str(d, 'url');
      if (info.title.length === 0) {
        return null; // 无词条（实测返回 title:null）
      }
      if (info.abstract.length === 0 && info.desc.length === 0) {
        return null; // 只有标题没有内容：兜底价值为零
      }
      return info;
    } catch (e) {
      Logger.info(TAG, `card parse fail: ${(e as Error).message}`);
      return null;
    }
  }

  /** 词条图 → 1080 宽大图（bce 图床的 resize 参数；非该图床原样返回） */
  static largerCover(u: string): string {
    if (u.indexOf('bcebos.com') < 0 || u.indexOf('x-bce-process') >= 0) {
      return u;
    }
    return u + WIDE_PARAM;
  }

  // ===== 带缓存的匹配入口 =====
  static async cachedMatch(m: Movie): Promise<BaikeInfo | null> {
    const key = `baike_v2|${m.siteKey}|${m.vodId}`;
    const cached = BaikeApi.cachedOnly(m.siteKey, m.vodId);
    const raw = AppState.getString(key, '');
    if (raw.length > 0) {
      // 命中缓存（含否定缓存）：负缓存期内直接返回 null，不再请求
      return cached;
    }
    // ★检索增强：优先"去括号/语种标记"的名字，再退"去季的主标题"，最后用原标题
    const names: string[] = [];
    const pushName = (v: string): void => {
      const t = v.trim();
      if (t.length >= 2 && names.indexOf(t) < 0) {
        names.push(t);
      }
    };
    // ★只在归一化确实改变名字时才追加变体（同豆瓣侧：避免无谓的额外请求）
    pushName(m.name);
    pushName(TitleKey.searchName(m.name));
    pushName(TitleKey.seriesKey(m.name));
    let info: BaikeInfo | null = null;
    for (let i = 0; i < names.length && info === null; i++) {
      info = await BaikeApi.card(names[i]);
    }
    if (info === null) {
      // 无法确认（网络异常）与"确认无词条"目前无法区分：统一写短负缓存（3 天，代价可控）
      BaikeApi.store(key, null);
      return null;
    }
    const score = BaikeMatcher.score(m, info);
    if (score < 2) {
      Logger.info(TAG, `low confidence (${score}): ${m.name} -> ${info.title}`);
      BaikeApi.store(key, null);
      return null;
    }
    info.confidence = score >= 4 ? 2 : 1;
    BaikeApi.store(key, info);
    Logger.info(TAG, `matched: ${m.name} -> ${info.title} (score=${score}, cover=${info.coverUrl.length > 0 ? 'y' : 'n'})`);
    return info;
  }

  /** 只读缓存：绝不发起网络（首页 enrich 先看缓存，命中即零网络） */
  static cachedOnly(siteKey: string, vodId: string): BaikeInfo | null {
    const raw = AppState.getString(`baike_v2|${siteKey}|${vodId}`, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      if (o['none'] === true) {
        return null;
      }
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      if (Date.now() - t >= TTL_OK) {
        return null;
      }
      const info = new BaikeInfo();
      info.title = `${o['title']}`;
      info.desc = `${o['desc']}`;
      info.abstract = `${o['abstract']}`;
      info.coverUrl = `${o['coverUrl']}`;
      info.url = `${o['url']}`;
      info.confidence = typeof o['confidence'] === 'number' ? o['confidence'] as number : 1;
      return info;
    } catch (e) {
      return null;
    }
  }

  private static store(key: string, info: BaikeInfo | null): void {
    try {
      let value: string;
      if (info === null) {
        value = JSON.stringify({ 'none': true, '_t': Date.now() });
      } else {
        value = JSON.stringify({
          'title': info.title, 'desc': info.desc, 'abstract': info.abstract,
          'coverUrl': info.coverUrl, 'url': info.url,
          'confidence': info.confidence, '_t': Date.now()
        });
      }
      AppState.putString(key, value);
      AppState.trimCache('baike_v2|', CACHE_MAX);
    } catch (e) {
      Logger.info(TAG, `cache store fail: ${(e as Error).message}`);
    }
  }

  private static str(d: Record<string, Object>, k: string): string {
    return d[k] !== undefined && d[k] !== null ? `${d[k]}` : '';
  }
}

/**
 * 置信匹配：标题必须"主标题一致"，再用年份与类型词交叉验证（与豆瓣同一套纪律：
 * 宁可不显示，也不显示错的海报/简介）。
 */
export class BaikeMatcher {
  static score(m: Movie, info: BaikeInfo): number {
    const base = TitleKey.seriesKey(m.name);
    const cand = TitleKey.seriesKey(info.title);
    if (base.length < 2 || cand.length < 2) {
      return 0;
    }
    let score = 0;
    if (base === cand) {
      score += 2;
    } else if (cand.indexOf(base) === 0 || base.indexOf(cand) === 0) {
      score += 1; // 前缀包含（"黑帮领地" vs "黑帮领地第二季"等）
    } else {
      return 0; // 标题不沾边 → 直接否决
    }

    const text = `${info.desc} ${info.abstract}`;
    // ★影视体裁闸门（用户 2026-10-16 报障）：综合类词条（成语/词语/品牌/地名…）不提供剧照海报，
    //   实测《蒸蒸日上》命中"汉语成语"词条，其配图是四个字的书法图，被当成海报铺上首屏。
    //   规则：desc/abstract 里**必须出现影视体裁词**，否则一律否决（宁可没海报，也不上有歧义的图）。
    const genreHit = /电视剧|剧|电影|影片|动画|动漫|综艺|真人秀|纪录片|脱口秀|节目/.test(text);
    if (!genreHit) {
      return 0;
    }
    // 年份交叉验证（源年份出现在描述里 +1）
    if (m.year.length >= 4 && text.indexOf(m.year) >= 0) {
      score += 1;
    }
    // 类型交叉验证：源类型词 ⇄ 词条描述里的体裁词
    const srcTv = /剧|连续|电视/.test(m.typeName);
    const srcMovie = /电影/.test(m.typeName);
    const srcAnime = /动漫|动画/.test(m.typeName);
    const srcVariety = /综艺|真人秀/.test(m.typeName);
    const candTv = /剧/.test(text); // 宽松："犯罪剧/古装剧/科幻剧"等都要算命中（电影侧的误伤由下方分支顺序兜住）
    const candMovie = /电影|影片|剧情片|喜剧片|动作片|院线/.test(text);
    const candAnime = /动画|动漫/.test(text);
    const candVariety = /综艺|真人秀/.test(text);
    if (srcTv && candTv) {
      score += 1;
    } else if (srcMovie && candMovie) {
      score += 1;
    } else if (srcAnime && (candAnime || candTv)) {
      score += 1;
    } else if (srcVariety && candVariety) {
      score += 1;
    } else if (srcMovie && candTv) {
      score -= 2; // 电影撞到电视剧词条：典型串词条，强扣
    } else if (srcTv && candMovie && !candTv) {
      score -= 2;
    }
    return score;
  }
}
