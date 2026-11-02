import { Site, Movie, TypeClass, VideoPage, Episode, PlayGroup, FilterGroup, FilterValue } from '../model/Models';
import { ConfigParser } from './ConfigParser';
import { MovieMeta } from '../common/MovieMeta';
import { JsonFix } from './JsonFix';
import { Http } from './Http';
import { Html } from '../common/Html';
import { Logger } from '../common/Logger';

const TAG: string = 'CmsJsonApi';

export class PlayListParser {
  static splitMulti(str: string): string[] {
    if (str === undefined || str.length === 0) {
      return [];
    }
    const out: string[] = [];
    let start = 0;
    for (let i = 0; i < str.length - 2; i++) {
      if (str.charAt(i) === '$' && str.charAt(i + 1) === '$' && str.charAt(i + 2) === '$') {
        out.push(str.substring(start, i));
        i += 2;
        start = i + 1;
      }
    }
    out.push(str.substring(start));
    return out;
  }

  static parseGroups(from: string, playUrl: string): PlayGroup[] {
    const froms = PlayListParser.splitMulti(from);
    const urlGroups = PlayListParser.splitMulti(playUrl);
    const groups: PlayGroup[] = [];
    // 以播放地址组为准；来源名缺失时补线路名（部分源 playFrom 为空）
    for (let g = 0; g < urlGroups.length; g++) {
      const group = new PlayGroup();
      group.from = g < froms.length && froms[g].trim().length > 0 ? froms[g] : `线路${g + 1}`;
      const items = urlGroups[g].split('#');
      for (let i = 0; i < items.length; i++) {
        const item = items[i].trim();
        if (item.length === 0) {
          continue;
        }
        const idx = item.indexOf('$');
        let name: string;
        let url: string;
        if (idx >= 0) {
          name = item.substring(0, idx).trim();
          url = item.substring(idx + 1).trim();
        } else {
          name = `第${i + 1}集`;
          url = item;
        }
        if (url.length > 0) {
          group.episodes.push(new Episode(name, url));
        }
      }
      if (group.episodes.length > 0) {
        groups.push(group);
      }
    }
    return groups;
  }
}

export class CmsJsonApi {
  private static base(site: Site): string {
    return site.api;
  }

  private static join(api: string, query: string): string {
    if (api.indexOf('?') >= 0) {
      return `${api}&${query}`;
    }
    return `${api}?${query}`;
  }

  static listUrl(site: Site, tid: string, page: number, params: Record<string, string> | null = null): string {
    let q = tid.length > 0 ? `ac=videolist&t=${tid}&pg=${page}` : `ac=videolist&pg=${page}`;
    if (params !== null) {
      const keys = Object.keys(params);
      for (let i = 0; i < keys.length; i++) {
        const v = params[keys[i]];
        if (v !== undefined && v !== null && v.length > 0) {
          q += `&${keys[i]}=${encodeURIComponent(v)}`;
        }
      }
    }
    return CmsJsonApi.join(CmsJsonApi.base(site), q);
  }

  static joinListUrl(site: Site, query: string): string {
    return CmsJsonApi.join(CmsJsonApi.base(site), query);
  }

  // 分类筛选元数据：Apple CMS v10 的 filters 数组。
  // ⚠️ 不能按声明的 site.type 判断——真实世界的源 type 标注经常标错（标 XML 却返回 JSON），
  // 与 CmsApi.fetchSmart 一致，一律按实际返回内容分流；并对两种接口形态都试一次。
  static async fetchFilters(site: Site, tid: string): Promise<FilterGroup[]> {
    const out: FilterGroup[] = [];
    if (tid.length === 0) {
      return out;
    }
    const urls: string[] = [
      CmsJsonApi.join(CmsJsonApi.base(site), `ac=list&t=${tid}`),
      CmsJsonApi.join(CmsJsonApi.base(site), `ac=videolist&t=${tid}&pg=1`)
    ];
    for (let u = 0; u < urls.length; u++) {
      try {
        // filters 是可选的增强元数据：用较短超时，避免慢接口长时间占连接
        // （调用方已改为后台补齐，不会阻塞列表）
        const text = await Http.getText(urls[u], 5000, 8000);
        const t = text.trim();
        // 空响应或 XML（该源不提供 filters）→ 换下一个接口形态
        if (t.length === 0 || t.charAt(0) === '<') {
          continue;
        }
        const root = JSON.parse(JsonFix.clean(t)) as Record<string, Object>;
        const fv = root === null || root === undefined ? undefined : root['filters'];
        if (!Array.isArray(fv)) {
          continue;
        }
        const arr = fv as Array<Record<string, Object>>;
        for (let i = 0; i < arr.length; i++) {
          const g = arr[i];
          if (g === null || g === undefined) {
            continue;
          }
          const key = ConfigParser.str(g, 'key', ConfigParser.str(g, 'k'));
          const name = ConfigParser.str(g, 'name', key);
          const vv = g['value'];
          if (key.length === 0 || !Array.isArray(vv)) {
            continue;
          }
          const group = new FilterGroup(key, name);
          const vals = vv as Array<Record<string, Object>>;
          for (let j = 0; j < vals.length; j++) {
            const it = vals[j];
            if (it === null || it === undefined) {
              continue;
            }
            // 兼容三种写法：{v,n} / {value,name} / 纯字符串数组
            let v = '';
            let n = '';
            if (typeof it === 'string') {
              v = it as string;
              n = v;
            } else {
              v = ConfigParser.str(it, 'v', ConfigParser.str(it, 'value'));
              n = ConfigParser.str(it, 'n', ConfigParser.str(it, 'name', v));
              if (v.length === 0) {
                v = `${it['v'] ?? ''}`;
              }
              if (n.length === 0) {
                n = v;
              }
            }
            if (v.length > 0) {
              group.values.push(new FilterValue(v, n));
            }
          }
          if (group.values.length > 1) {
            out.push(group);
          }
        }
        if (out.length > 0) {
          Logger.info(TAG, `fetchFilters ${site.name} t=${tid} -> ${out.length} 组`);
          return out;
        }
      } catch (e) {
        // 该接口形态不可用：换下一个
      }
    }
    return out;
  }

  static detailUrl(site: Site, id: string): string {
    return CmsJsonApi.join(CmsJsonApi.base(site), `ac=videolist&ids=${id}`);
  }

  static searchUrl(site: Site, wd: string, page: number): string {
    return CmsJsonApi.join(CmsJsonApi.base(site), `ac=videolist&wd=${encodeURIComponent(wd)}&pg=${page}`);
  }

  // 老接口（部分 CMS 仅支持 ac=list / ac=detail）
  static legacyListUrl(site: Site, tid: string, page: number, params: Record<string, string> | null = null): string {
    let q = tid.length > 0 ? `ac=list&t=${tid}&pg=${page}` : `ac=list&pg=${page}`;
    if (params !== null) {
      const keys = Object.keys(params);
      for (let i = 0; i < keys.length; i++) {
        const v = params[keys[i]];
        if (v !== undefined && v !== null && v.length > 0) {
          q += `&${keys[i]}=${encodeURIComponent(v)}`;
        }
      }
    }
    return CmsJsonApi.join(CmsJsonApi.base(site), q);
  }

  static legacyDetailUrl(site: Site, id: string): string {
    return CmsJsonApi.join(CmsJsonApi.base(site), `ac=detail&ids=${id}`);
  }

  static legacySearchUrl(site: Site, wd: string, page: number): string {
    return CmsJsonApi.join(CmsJsonApi.base(site), `ac=list&wd=${encodeURIComponent(wd)}&pg=${page}`);
  }

  static async parseText(text: string, siteKey: string): Promise<VideoPage> {
    const page = new VideoPage();
    const root = JSON.parse(JsonFix.clean(text)) as Record<string, Object>;
    if (root === null || root === undefined) {
      return page;
    }

    const classesVal = root['class'];
    if (Array.isArray(classesVal)) {
      const arr = classesVal as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length; i++) {
        const c = arr[i];
        if (c === null || c === undefined) {
          continue;
        }
        const tc = new TypeClass(ConfigParser.str(c, 'type_id'), ConfigParser.str(c, 'type_name'));
        tc.typePid = ConfigParser.str(c, 'type_pid', '');
        page.classes.push(tc);
      }
    }

    page.page = ConfigParser.num(root, 'page', 1);
    page.pageCount = ConfigParser.num(root, 'pagecount', 1);
    page.total = ConfigParser.num(root, 'total', 0);

    const listVal = root['list'];
    if (Array.isArray(listVal)) {
      const arr = listVal as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length; i++) {
        const m = CmsJsonApi.parseMovie(arr[i], siteKey);
        if (m !== null) {
          page.list.push(m);
        }
      }
    }
    return page;
  }

  static parseMovie(o: Record<string, Object>, siteKey: string): Movie | null {
    if (o === null || o === undefined) {
      return null;
    }
    const id = ConfigParser.str(o, 'vod_id');
    const name = ConfigParser.str(o, 'vod_name');
    if (id.length === 0 && name.length === 0) {
      return null;
    }
    const m = new Movie();
    m.vodId = id;
    m.name = name.trim();
    m.pic = ConfigParser.str(o, 'vod_pic').trim();
    m.remarks = ConfigParser.str(o, 'vod_remarks').trim();
    m.year = ConfigParser.str(o, 'vod_year');
    m.area = ConfigParser.str(o, 'vod_area');
    m.typeName = ConfigParser.str(o, 'type_name');
    m.typeId = ConfigParser.str(o, 'type_id');
    m.actor = Html.toText(ConfigParser.str(o, 'vod_actor'));
    m.director = Html.toText(ConfigParser.str(o, 'vod_director'));
    m.content = Html.toText(ConfigParser.str(o, 'vod_content'));
    m.playFrom = ConfigParser.str(o, 'vod_play_from');
    m.playUrl = ConfigParser.str(o, 'vod_play_url');
    m.updateMs = MovieMeta.timeMs(ConfigParser.str(o, 'vod_time'));
    m.pubMs = MovieMeta.timeMs(ConfigParser.str(o, 'vod_pubdate'));
    m.siteKey = siteKey;
    return m;
  }
}
