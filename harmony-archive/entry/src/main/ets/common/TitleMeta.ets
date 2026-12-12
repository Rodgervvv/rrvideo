import { AppState } from '../model/AppState';
import { Logger } from './Logger';

const TAG: string = 'TitleMeta';
const PREFIX: string = 'title_meta_v1|';
const TTL: number = 30 * 24 * 3600 * 1000; // 30 天：识别结果几乎不变，长期复用
const MAX: number = 400;

/**
 * 片名元数据「学习缓存」（2026-11-13 第五十八批）。
 *
 * 为什么需要：多评分渠道的外文名/IMDb ID 原先唯一来源是豆瓣 suggest，
 * 豆瓣一限流（清空缓存后瞬时并发是主因）整条评分链路就熄火。
 * 这里把「源片名 → IMDb ID + 外文名 + 类型/年份」记下来：
 *   · 一部片成功识别一次，之后打开详情直接命中，**不再依赖豆瓣**；
 *   · 跨会话可复用（prefs 持久化）；
 *   · 纳入「清空缓存」清单，算法调整后可强制重新学习。
 *
 * 与 RatingsApi 的分工：本类只管身份（是哪部片），不管分数；
 * 分数仍由 RatingsApi 的 v6 缓存按 TTL 管理。
 *
 * @deprecated 命名说明：这是可持久化的"知识"，不是易变数据，TTL 故意给到 30 天。
 */
export class TitleMeta {
  imdbId: string = '';
  enTitle: string = '';
  isTv: boolean = false;
  year: number = 0;

  /** 命中返回元数据；过期/损坏返回 null（调用方走完整识别链路） */
  static get(siteKey: string, vodId: string): TitleMeta | null {
    const raw = AppState.getString(`${PREFIX}${siteKey}|${vodId}`, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      if (Date.now() - t > TTL) {
        return null;
      }
      const id = typeof o['id'] === 'string' ? o['id'] as string : '';
      if (id.indexOf('tt') !== 0) {
        return null;
      }
      const m = new TitleMeta();
      m.imdbId = id;
      m.enTitle = typeof o['en'] === 'string' ? o['en'] as string : '';
      m.isTv = o['tv'] === true;
      m.year = typeof o['y'] === 'number' ? o['y'] as number : 0;
      return m;
    } catch (e) {
      return null;
    }
  }

  /** 学习：识别成功后写入（同键覆盖，时间戳刷新） */
  static put(siteKey: string, vodId: string, imdbId: string, enTitle: string,
    isTv: boolean, year: number): void {
    if (imdbId.indexOf('tt') !== 0) {
      return;
    }
    try {
      const o: Record<string, Object> = {
        'id': imdbId, 'en': enTitle, 'tv': isTv, 'y': year, '_t': Date.now()
      };
      AppState.putString(`${PREFIX}${siteKey}|${vodId}`, JSON.stringify(o));
      AppState.trimCache(PREFIX, MAX);
      Logger.info(TAG, `learned ${siteKey}|${vodId} -> ${imdbId} '${enTitle}' tv=${isTv}`);
    } catch (e) {
      Logger.info(TAG, `put fail: ${(e as Error).message}`);
    }
  }
}
