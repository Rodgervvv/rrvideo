import { Movie } from '../model/Models';

/** 单个「源+关键词」的缓存条目 */
class SearchCacheEntry {
  movies: Movie[] = [];
  at: number = 0;
}

/**
 * 会话级搜索缓存。
 *
 * 为什么需要：聚合搜索要打 18 个源，用户在结果页与详情页之间来回时
 * 经常需要重搜同一关键词；没有缓存就会把整轮网络请求重打一遍。
 *
 * 只缓存在内存（不做持久化）：片源内容变化快，跨会话复用会给出陈旧结果。
 */
export class SearchCache {
  static readonly TTL_MS: number = 5 * 60 * 1000; // 5 分钟
  private static map: Map<string, SearchCacheEntry> = new Map<string, SearchCacheEntry>();

  private static key(siteKey: string, wd: string): string {
    return `${siteKey}|${wd.trim().toLowerCase()}`;
  }

  /** 命中返回影片数组；未命中或已过期返回 null */
  static get(siteKey: string, wd: string): Movie[] | null {
    const k = SearchCache.key(siteKey, wd);
    const e = SearchCache.map.get(k);
    if (e === undefined) {
      return null;
    }
    if (Date.now() - e.at > SearchCache.TTL_MS) {
      SearchCache.map.delete(k);
      return null;
    }
    return e.movies;
  }

  static put(siteKey: string, wd: string, movies: Movie[]): void {
    const e = new SearchCacheEntry();
    e.movies = movies;
    e.at = Date.now();
    SearchCache.map.set(SearchCache.key(siteKey, wd), e);
  }

  /** 手动清空（搜索页「刷新」用） */
  static clear(): void {
    SearchCache.map.clear();
  }

  /** 当前缓存条数（诊断用） */
  static size(): number {
    return SearchCache.map.size;
  }
}
