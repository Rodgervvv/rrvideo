import { Movie, SeriesItem, SeasonEntry } from '../model/Models';
import { TitleKey } from './TitleKey';
import { DoubanApi } from '../api/DoubanApi';

/** 单个源在某个分类下的条目集合（聚合输入） */
export class SourceBucket {
  siteName: string = '';
  movies: Movie[] = [];
}

/** 排序方式 */
export const SORT_RELEVANCE: string = 'relevance';
export const SORT_RATING: string = 'rating';
export const SORT_SOURCES: string = 'sources';

/**
 * 跨源聚合引擎（首页与搜索页共用）。
 *
 * 同一套合并逻辑支持两种语义，由 mergeSeasons 决定：
 *   - true （首页）：**系列级** —— 同一部剧的各季合并成一条 SeriesItem，季存在 seasons 里
 *   - false（搜索页）：**季级** —— 每季各占一条，仅做跨源合并（保持搜索页既有行为）
 *
 * 保守原则：基名过短（seriesKey 返回空串）的条目直接跳过，宁可少合并也不错合并。
 */
export class AggEngine {
  /**
   * @param buckets 各源条目
   * @param mergeSeasons true=合并季（首页）；false=按季独立（搜索页）
   * @param sortBy SORT_RELEVANCE / SORT_RATING / SORT_SOURCES
   */
  static merge(buckets: SourceBucket[], mergeSeasons: boolean,
               sortBy: string = SORT_RELEVANCE): SeriesItem[] {
    const map: Map<string, SeriesItem> = new Map<string, SeriesItem>();
    for (let b = 0; b < buckets.length; b++) {
      const bucket = buckets[b];
      for (let i = 0; i < bucket.movies.length; i++) {
        const m = bucket.movies[i];
        const sk = TitleKey.seriesKey(m.name);
        if (sk.length === 0) {
          continue; // 不可聚合（基名过短/为空）→ 跳过
        }
        const season = TitleKey.seasonOf(m.name);
        const cardKey = mergeSeasons ? sk : `${sk}#${season}`;
        let item = map.get(cardKey);
        if (item === undefined) {
          item = new SeriesItem();
          item.key = cardKey;
          item.name = m.name;
          map.set(cardKey, item);
        }
        const sn = season > 0 ? season : 1;
        let se = AggEngine.findSeason(item, sn);
        if (se === undefined) {
          se = new SeasonEntry();
          se.season = sn;
          item.seasons.push(se);
        }
        // 同源同 vodId 去重
        let dup = false;
        for (let x = 0; x < se.movies.length; x++) {
          if (se.movies[x].siteKey === m.siteKey && se.movies[x].vodId === m.vodId) {
            dup = true;
            break;
          }
        }
        if (dup) {
          continue;
        }
        se.movies.push(m);
        se.sources.push(bucket.siteName);

        const rt = DoubanApi.cachedRating(m.siteKey, m.vodId);
        if (rt > item.rating) {
          item.rating = rt;
        }
        if (item.pic.length === 0 && m.pic.length > 0) {
          item.pic = m.pic;
        }
        if (AggEngine.betterRemark(m.remarks, item.remarks)) {
          item.remarks = m.remarks;
        }
      }
    }

    const out: SeriesItem[] = [];
    map.forEach((v: SeriesItem) => {
      out.push(v);
    });
    for (let i = 0; i < out.length; i++) {
      AggEngine.finalize(out[i]);
    }
    AggEngine.sort(out, sortBy);
    return out;
  }

  private static findSeason(item: SeriesItem, season: number): SeasonEntry | undefined {
    for (let i = 0; i < item.seasons.length; i++) {
      if (item.seasons[i].season === season) {
        return item.seasons[i];
      }
    }
    return undefined;
  }

  /** 备注择优：优先带"更新"（信息量最大），其次更长 */
  private static betterRemark(a: string, b: string): boolean {
    if (a.length === 0) {
      return false;
    }
    if (b.length === 0) {
      return true;
    }
    const au = a.indexOf('更新') >= 0;
    const bu = b.indexOf('更新') >= 0;
    if (au !== bu) {
      return au;
    }
    return a.length > b.length;
  }

  private static finalize(item: SeriesItem): void {
    item.seasons.sort((a: SeasonEntry, b: SeasonEntry) => a.season - b.season);
    const seen = new Set<string>();
    for (let i = 0; i < item.seasons.length; i++) {
      const se = item.seasons[i];
      for (let j = 0; j < se.movies.length; j++) {
        seen.add(se.movies[j].siteKey);
      }
      // 单季不显示季标签（避免"第1季"噪声）
      se.label = item.seasons.length > 1 ? `第${se.season}季` : '';
    }
    item.sourceCount = seen.size;
    // 展示名用**系列基名**（去掉「第X季」/年份），否则单季条目会显示成「某某第三季」，
    // 用户看到会以为没做合并。注意不能用 seriesKey——那是归一化的内部 key，不适合展示。
    if (item.seasons.length > 0 && item.seasons[0].movies.length > 0) {
      const raw = item.seasons[0].movies[0].name;
      const disp = TitleKey.displayBase(raw);
      item.name = disp.length > 0 ? disp : raw;
    }
  }

  private static sort(list: SeriesItem[], sortBy: string): void {
    if (sortBy === SORT_RATING) {
      list.sort((a: SeriesItem, b: SeriesItem) => b.rating - a.rating);
    } else if (sortBy === SORT_SOURCES) {
      list.sort((a: SeriesItem, b: SeriesItem) => b.sourceCount - a.sourceCount);
    } else {
      list.sort((a: SeriesItem, b: SeriesItem) => {
        const d = b.sourceCount - a.sourceCount;
        return d !== 0 ? d : b.rating - a.rating;
      });
    }
  }

  /**
   * 从 remarks 提取集数文案（"全40集" / "更新至12集" / "40集全"）；无则空串。
   * 列表接口通常不返回 playUrl，集数只能从备注解析——不额外发请求。
   */
  static episodeLabel(m: Movie): string {
    const r = m.remarks;
    if (r.length === 0) {
      return '';
    }
    const m2 = /(全|共|更新至|更新)\s*([0-9]+)\s*集/.exec(r);
    if (m2 !== null) {
      return m2[0].replace(/\s/g, '');
    }
    const m3 = /([0-9]+)\s*集(全)?/.exec(r);
    if (m3 !== null) {
      return m3[0].replace(/\s/g, '');
    }
    return '';
  }

  /** 卡片副标题用：取前 2 个源做"源名 集数"摘要 */
  static sourceSummary(item: SeriesItem, max: number = 2): string {
    const parts: string[] = [];
    for (let i = 0; i < item.seasons.length && parts.length < max; i++) {
      const se = item.seasons[i];
      for (let j = 0; j < se.movies.length && parts.length < max; j++) {
        const ep = AggEngine.episodeLabel(se.movies[j]);
        const nm = j < se.sources.length ? se.sources[j] : '';
        if (ep.length > 0) {
          parts.push(`${nm} ${ep}`);
        }
      }
    }
    return parts.join(' · ');
  }
}
