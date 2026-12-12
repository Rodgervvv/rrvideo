import { Movie, TypeClass, SeriesItem } from '../model/Models';

class MovieEntry {
  movies: Movie[] = [];
  at: number = 0;
}

class AggEntry {
  list: SeriesItem[] = [];
  at: number = 0;
}

class ClassEntry {
  list: TypeClass[] = [];
  at: number = 0;
}

/**
 * 聚合首页的分类级缓存（**仅内存，不持久化**）。
 *
 * 为什么需要：聚合首页要并发请求十几个源，用户在分类间来回切换、
 * 或进详情再返回时会反复触发整轮请求。缓存后重进同一分类可秒出。
 *
 * 不持久化的理由：片源内容变化快，跨会话复用会给出陈旧结果。
 * 空结果一律不写（多半是临时超时/抽风，缓存住会让该源一直缺席）。
 */
export class AggCache {
  static readonly TTL_MS: number = 5 * 60 * 1000; // 5 分钟，与 SearchCache 一致

  private static cat: Map<string, MovieEntry> = new Map<string, MovieEntry>();
  private static agg: Map<string, AggEntry> = new Map<string, AggEntry>();
  private static cls: Map<string, ClassEntry> = new Map<string, ClassEntry>();

  // ===== 每源每分类的原始第一页 =====
  static getCategory(siteKey: string, catKey: string, filtersKey: string): Movie[] | null {
    const k = `${siteKey}|${catKey}|${filtersKey}`;
    const e = AggCache.cat.get(k);
    if (e === undefined) {
      return null;
    }
    if (Date.now() - e.at > AggCache.TTL_MS) {
      AggCache.cat.delete(k);
      return null;
    }
    return e.movies;
  }

  static putCategory(siteKey: string, catKey: string, filtersKey: string, movies: Movie[]): void {
    if (movies.length === 0) {
      return; // 空结果不写
    }
    const e = new MovieEntry();
    e.movies = movies;
    e.at = Date.now();
    AggCache.cat.set(`${siteKey}|${catKey}|${filtersKey}`, e);
  }

  // ===== 合并结果（秒出）=====
  static getAgg(catKey: string, filtersKey: string, scopeKey: string): SeriesItem[] | null {
    const k = `${catKey}|${filtersKey}|${scopeKey}`;
    const e = AggCache.agg.get(k);
    if (e === undefined) {
      return null;
    }
    if (Date.now() - e.at > AggCache.TTL_MS) {
      AggCache.agg.delete(k);
      return null;
    }
    return e.list;
  }

  static putAgg(catKey: string, filtersKey: string, scopeKey: string, list: SeriesItem[]): void {
    if (list.length === 0) {
      return;
    }
    const e = new AggEntry();
    e.list = list;
    e.at = Date.now();
    AggCache.agg.set(`${catKey}|${filtersKey}|${scopeKey}`, e);
  }

  // ===== 源分类表（跨源分类对齐用）=====
  static getClasses(siteKey: string): TypeClass[] | null {
    const e = AggCache.cls.get(siteKey);
    if (e === undefined) {
      return null;
    }
    if (Date.now() - e.at > AggCache.TTL_MS) {
      AggCache.cls.delete(siteKey);
      return null;
    }
    return e.list;
  }

  static putClasses(siteKey: string, list: TypeClass[]): void {
    if (list.length === 0) {
      return;
    }
    const e = new ClassEntry();
    e.list = list;
    e.at = Date.now();
    AggCache.cls.set(siteKey, e);
  }

  /** 清除某个分类的全部条目（下拉刷新用）；catKey 为空则全清 */
  static clearCategory(catKey: string): void {
    if (catKey.length === 0) {
      AggCache.clear();
      return;
    }
    const drop: string[] = [];
    AggCache.cat.forEach((_v: MovieEntry, k: string) => {
      if (k.indexOf(`|${catKey}|`) >= 0) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      AggCache.cat.delete(drop[i]);
    }
    const drop2: string[] = [];
    AggCache.agg.forEach((_v: AggEntry, k: string) => {
      if (k.indexOf(`${catKey}|`) === 0) {
        drop2.push(k);
      }
    });
    for (let i = 0; i < drop2.length; i++) {
      AggCache.agg.delete(drop2[i]);
    }
  }

  /** 全清（切换配置源 / 恢复默认 / 手动刷新） */
  static clear(): void {
    AggCache.cat.clear();
    AggCache.agg.clear();
    AggCache.cls.clear();
  }

  /** 仅清除合并结果缓存（多季聚合开关变化后需重算；每源原始数据仍有效，可快速重合并） */
  static clearMerged(): void {
    AggCache.agg.clear();
  }

  static size(): number {
    return AggCache.cat.size + AggCache.agg.size + AggCache.cls.size;
  }
}
