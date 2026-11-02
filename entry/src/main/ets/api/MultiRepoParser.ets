import { RepoEntry } from '../model/Models';
import { JsonFix } from './JsonFix';
import { Logger } from '../common/Logger';

const TAG: string = 'MultiRepoParser';

// TVBox 多仓结构解析：
// 1) {"storeHouse": [{"sourceName": "...", "sourceUrl": "..."}]}
// 2) [ {"sourceName": "...", "sourceUrl": "..."} ] 顶层数组
export class MultiRepoParser {
  static isMultiRepoText(text: string): boolean {
    const t = text.trim();
    return t.indexOf('storeHouse') >= 0 || t.indexOf('sourceUrl') >= 0;
  }

  static parse(text: string): RepoEntry[] {
    const out: RepoEntry[] = [];
    let root: Object | null = null;
    try {
      root = JSON.parse(JsonFix.clean(text)) as Object;
    } catch (e) {
      Logger.error(TAG, `parse: ${(e as Error).message}`);
      return out;
    }
    let arr: Array<Record<string, Object>> = [];
    if (Array.isArray(root)) {
      arr = root as Array<Record<string, Object>>;
    } else {
      const rec = root as Record<string, Object>;
      const sh = rec['storeHouse'];
      if (Array.isArray(sh)) {
        arr = sh as Array<Record<string, Object>>;
      }
    }
    for (let i = 0; i < arr.length; i++) {
      const o = arr[i];
      if (o === null || o === undefined) {
        continue;
      }
      const url = `${o['sourceUrl'] ?? ''}`.trim();
      if (url.length === 0) {
        continue;
      }
      const e = new RepoEntry();
      e.url = url;
      e.name = `${o['sourceName'] ?? ''}`.trim();
      if (e.name.length === 0) {
        const m = url.match(/https?:\/\/([^\/?#]+)/);
        e.name = m !== null && m.length > 1 ? m[1] : `仓库${i + 1}`;
      }
      out.push(e);
    }
    return out;
  }
}
