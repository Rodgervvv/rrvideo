import { AppState } from '../model/AppState';

/**
 * §3.1 CMS 业务响应缓存：把分类/列表/详情的原始响应文本落盘（复用 AppState KV + LRU）。
 * - 键 `cms_v1|<完整URL>`：版本前缀，结构变更即整体作废（本工程惯例）；
 * - TTL 由调用方传入：分类+列表 10 分钟、详情 5 分钟；搜索一律不接本缓存；
 * - 失败/空结果不写（豆瓣 douban_v4 教训：限流空响应写进缓存会让内容"消失"）；
 * - 超大响应不写：preferences 不适合放大块文本，单条 >300KB 直接放弃；
 * - 容量 LRU 200（imgbox 同款 trimCache）。
 */
const PREFIX: string = 'cms_v1|';
const MAX_ENTRIES: number = 200;
const MAX_BODY: number = 300 * 1024;

class CmsEntry {
  /** 时间戳字段名固定 `_t`：与 AppState.trimCache 的 LRU 字段对齐 */
  _t: number = 0;
  body: string = '';
}

export class CmsCache {
  static readonly LIST_TTL: number = 10 * 60 * 1000;
  static readonly DETAIL_TTL: number = 5 * 60 * 1000;

  /** 未命中/过期返回空串 */
  static get(url: string, ttlMs: number): string {
    const raw = AppState.getString(PREFIX + url, '');
    if (raw.length === 0) {
      return '';
    }
    try {
      const e = JSON.parse(raw) as CmsEntry;
      if (typeof e.body !== 'string' || e.body.length === 0) {
        return '';
      }
      if (typeof e._t !== 'number' || Date.now() - e._t > ttlMs) {
        return '';
      }
      return e.body;
    } catch (err) {
      return '';
    }
  }

  static put(url: string, body: string): void {
    if (body.length === 0 || body.length > MAX_BODY) {
      return;
    }
    const e = new CmsEntry();
    e._t = Date.now();
    e.body = body;
    AppState.putString(PREFIX + url, JSON.stringify(e));
    AppState.trimCache(PREFIX, MAX_ENTRIES);
  }

  /** 解析失败的缓存条目立即作废（例如结构变更后的旧格式残留） */
  static drop(url: string): void {
    AppState.putString(PREFIX + url, '');
  }
}
