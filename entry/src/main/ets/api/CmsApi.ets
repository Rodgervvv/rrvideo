import { Site, Movie, VideoPage, TypeClass } from '../model/Models';
import { AppState } from '../model/AppState';
import { CmsJsonApi } from './CmsJsonApi';
import { CmsXmlApi } from './CmsXmlApi';
import { ConfigParser } from './ConfigParser';
import { EmbyApi } from './EmbyApi';
import { JsonFix } from './JsonFix';
import { Http, HttpPreset } from './Http';
import { CmsCache } from './CmsCache';
import { JsSpider } from '../spider/JsSpider';
import { JsBridge } from '../spider/JsBridge';
import { Logger } from '../common/Logger';
import { ClassTree } from '../common/ClassTree';

const TAG: string = 'CmsApi';

export class CmsApi {
  /**
   * 轻量探测：返回耗时 ms；-1=不可用（超时/网络错误）；-2=无数据（连上了但内容不像列表）
   * 用短超时 + 内容粗检（不完整解析），比 list() 快很多
   */
  static async probe(site: Site): Promise<number> {
    const t0 = Date.now();
    if (site.type === 4) {
      return EmbyApi.probe(site); // Emby 媒体服务器（自带会话级记忆，不重复打服务器）
    }
    if (site.type === 3) {
      return CmsApi.probeJs(site, t0);
    }
    try {
      const url = site.type === 1 ? CmsXmlApi.listUrl(site, '', 1) : CmsJsonApi.listUrl(site, '', 1);
      // 3s/5s 过紧会把「慢但有效」的源误判为检测失败（实测红牛/ikun/电影天堂等被误杀）
      const text = await Http.getText(url, HttpPreset.PROBE_CONNECT, HttpPreset.PROBE_READ, null, site.ua);
      const t = text.trim();
      if (t.length === 0) {
        return -1;
      }
      if (t.charAt(0) === '<') {
        return t.indexOf('<video') >= 0 || t.indexOf('<list') >= 0 || t.indexOf('<?xml') >= 0 ? Date.now() - t0 : -2;
      }
      return t.indexOf('"list"') >= 0 || t.indexOf('"class"') >= 0 ? Date.now() - t0 : -2;
    } catch (e) {
      return -1;
    }
  }

  /** type3 探测：跑一遍 home 拿分类表，比抓 HTML 更贴近真实可用性 */
  private static async probeJs(site: Site, t0: number): Promise<number> {
    if (!JsSpider.canRun(site)) {
      return -1;
    }
    if (!JsBridge.isReady()) {
      return -1;
    }
    try {
      const classes = await JsSpider.homeClasses(site);
      return classes.length > 0 ? Date.now() - t0 : -2;
    } catch (e) {
      Logger.error(TAG, `probeJs ${site.name}: ${(e as Error).message}`);
      return -1;
    }
  }

  // 分类表在 ac=list 里（videolist 响应通常不带 class），JSON/XML 双路解析
  static async fetchClasses(site: Site, fresh: boolean = false): Promise<TypeClass[]> {
    if (site.type === 4) {
      return await EmbyApi.fetchClasses(site); // 媒体库（Views）+ 虚拟"最近添加"
    }
    if (site.type === 3) {
      try {
        return await JsSpider.homeClasses(site);
      } catch (e) {
        Logger.error(TAG, `fetchClasses(js) ${site.name}: ${(e as Error).message}`);
        return [];
      }
    }
    const out: TypeClass[] = [];
    const url = site.type === 1 ? CmsXmlApi.listUrlRaw(site) : CmsJsonApi.joinListUrl(site, 'ac=list');
    let fromCache = false;
    let text = '';
    if (!fresh) {
      text = CmsCache.get(url, CmsCache.LIST_TTL);
      fromCache = text.length > 0;
    }
    try {
      if (text.length === 0) {
        text = await Http.getText(url, Http.connectMs(site.timeoutMs, HttpPreset.BROWSE_CONNECT),
          HttpPreset.BROWSE_READ, null, site.ua);
      }
      const t = text.trim();
      if (t.length > 0) {
        // 按实际返回内容分流：声明 type 常标错（标 XML 却返回 JSON），不能据此选解析器
        if (t.charAt(0) === '<') {
          const xmlOut = CmsXmlApi.parseClasses(t);
          for (let i = 0; i < xmlOut.length; i++) {
            out.push(xmlOut[i]);
          }
        } else {
          const root = JSON.parse(JsonFix.clean(t)) as Record<string, Object>;
          const cv = root === null || root === undefined ? undefined : root['class'];
          if (Array.isArray(cv)) {
            const arr = cv as Array<Record<string, Object>>;
            for (let i = 0; i < arr.length; i++) {
              const c = arr[i];
              if (c === null || c === undefined) {
                continue;
              }
              const id = ConfigParser.str(c, 'type_id');
              const nm = ConfigParser.str(c, 'type_name');
              if (id.length > 0 && nm.length > 0) {
                const tc = new TypeClass(id, nm);
                tc.typePid = ConfigParser.str(c, 'type_pid', '');
                out.push(tc);
              }
            }
          }
        }
      }
    } catch (e) {
      Logger.error(TAG, `fetchClasses: ${(e as Error).message}`);
    }
    // 解析出有效分类才落缓存（空/失败不写，防"限流空响应当确认无数据"的老坑）
    if (!fromCache && out.length > 0) {
      CmsCache.put(url, text);
      AppState.recordSiteOk(site.key);
    }
    // 平铺分类表（源完全不吐 type_pid）→ 按苹果 CMS 惯例恢复两级结构。
    // 不恢复的话首页顶部会堆几十个平铺分类，且点开后拿不到「类型」筛选维度。
    const grouped = ClassTree.inferFlatHierarchy(out);
    if (grouped > 0) {
      Logger.info(TAG, `fetchClasses ${site.name}: flat table -> inferred 2-level (${grouped} children)`);
    }
    if (!fromCache) {
      const names: string[] = [];
      for (let i = 0; i < out.length && i < 6; i++) {
        names.push(`${out[i].typeId}:${out[i].typeName}`);
      }
      Logger.info(TAG, `fetchClasses ${site.name} type=${site.type} -> ${out.length} 个 [${names.join(', ')}]`);
    }
    return out;
  }

  /** 按实际返回内容选解析器（内容嗅探；声明 type 常标错） */
  private static async parseSmartText(text: string, site: Site): Promise<VideoPage> {
    const t = text.trim();
    if (t.length > 0 && t.charAt(0) === '<') {
      return CmsXmlApi.parseXml(t, site.key); // 网页/拦截页会在此抛错 → 不落缓存
    }
    return CmsJsonApi.parseText(t, site.key);
  }

  /**
   * §3.1 缓存感知的响应获取：命中直接解析缓存文本；未命中走网络，解析成功且非空才落缓存。
   * fresh=true（下拉刷新/手动切源/一键重检）强制绕过。
   */
  private static async getSmartCached(url: string, site: Site, ttl: number, fresh: boolean): Promise<VideoPage> {
    if (!fresh) {
      const hit = CmsCache.get(url, ttl);
      if (hit.length > 0) {
        try {
          return await CmsApi.parseSmartText(hit, site);
        } catch (e) {
          CmsCache.drop(url); // 缓存内容损坏/结构变更：作废后走网络
        }
      }
    }
    const text = await Http.getText(url, Http.connectMs(site.timeoutMs, HttpPreset.BROWSE_CONNECT),
      HttpPreset.BROWSE_READ, null, site.ua);
    const vp = await CmsApi.parseSmartText(text, site);
    if (vp.list.length > 0 || vp.classes.length > 0) {
      CmsCache.put(url, text);
    }
    return vp;
  }

  /** 无缓存版本（搜索一律不缓存；走站点覆盖与浏览档超时） */
  private static async fetchSmartNet(url: string, site: Site): Promise<VideoPage> {
    const text = await Http.getText(url, Http.connectMs(site.timeoutMs, HttpPreset.BROWSE_CONNECT),
      HttpPreset.BROWSE_READ, null, site.ua);
    return CmsApi.parseSmartText(text, site);
  }

  /** §3.4 失败三分类：网络层错记 net（连续 3 次 demote）；解析/结构错记 parse（不 demote） */
  private static classifySiteFailure(siteKey: string, msg: string): void {
    const m = msg.toLowerCase();
    const isNet = m.indexOf('timeout') >= 0 || m.indexOf('timed out') >= 0 || m.indexOf('connect') >= 0
      || m.indexOf('network') >= 0 || m.indexOf('unreachable') >= 0 || m.indexOf('reset') >= 0
      || m.indexOf('socket') >= 0 || m.indexOf('dns') >= 0 || m.indexOf('getaddrinfo') >= 0
      || m.indexOf('http 5') >= 0 || m.indexOf('http 4') >= 0;
    if (isNet) {
      AppState.recordSiteNetFail(siteKey);
    } else {
      AppState.recordSiteParseFail(siteKey);
    }
  }

  static async list(site: Site, tid: string, page: number, params: Record<string, string> | null = null,
    fresh: boolean = false): Promise<VideoPage> {
    if (site.type === 4) {
      return await EmbyApi.list(site, tid, page, params); // tid 空/latest = 最近添加
    }
    if (site.type === 3) {
      // 推荐流（无分类）走蜘蛛 home()：drpy 的推荐列表在那里，category('') 通常为空
      if (tid.length === 0) {
        return await JsSpider.homePage(site);
      }
      return await JsSpider.category(site, tid, page, params);
    }
    const primary = site.type === 1
      ? CmsXmlApi.listUrl(site, tid, page)
      : CmsJsonApi.listUrl(site, tid, page, params);
    let primaryErr: Error | null = null;
    try {
      const vp = await CmsApi.getSmartCached(primary, site, CmsCache.LIST_TTL, fresh);
      AppState.recordSiteOk(site.key);
      if (vp.list.length > 0 || vp.classes.length > 0) {
        return vp;
      }
      // 新接口无数据 → 老接口回退
    } catch (e) {
      primaryErr = e as Error;
      CmsApi.classifySiteFailure(site.key, (e as Error).message);
    }
    try {
      const vp = await CmsApi.getSmartCached(CmsJsonApi.legacyListUrl(site, tid, page, params), site,
        CmsCache.LIST_TTL, fresh);
      AppState.recordSiteOk(site.key);
      return vp;
    } catch (e) {
      CmsApi.classifySiteFailure(site.key, (e as Error).message);
      throw primaryErr !== null ? primaryErr : e as Error;
    }
  }

  static async detail(site: Site, id: string, fresh: boolean = false): Promise<Movie | null> {
    if (site.type === 4) {
      return await EmbyApi.detail(site, id); // 电影 1 请求；剧集 2 请求（含按季分组的选集）
    }
    if (site.type === 3) {
      return await JsSpider.detail(site, id);
    }
    const primary = site.type === 1
      ? CmsXmlApi.detailUrl(site, id)
      : CmsJsonApi.detailUrl(site, id);
    try {
      const vp = await CmsApi.getSmartCached(primary, site, CmsCache.DETAIL_TTL, fresh);
      AppState.recordSiteOk(site.key);
      if (vp.list.length > 0) {
        return vp.list[0];
      }
    } catch (e) {
      CmsApi.classifySiteFailure(site.key, (e as Error).message);
    }
    try {
      const vp = await CmsApi.getSmartCached(CmsJsonApi.legacyDetailUrl(site, id), site,
        CmsCache.DETAIL_TTL, fresh);
      AppState.recordSiteOk(site.key);
      return vp.list.length > 0 ? vp.list[0] : null;
    } catch (e) {
      CmsApi.classifySiteFailure(site.key, (e as Error).message);
      return null;
    }
  }

  static async search(site: Site, wd: string, page: number): Promise<VideoPage> {
    if (site.type === 4) {
      return await EmbyApi.search(site, wd, page);
    }
    if (site.type === 3) {
      return await JsSpider.search(site, wd, page);
    }
    const primary = site.type === 1
      ? CmsXmlApi.searchUrl(site, wd, page)
      : CmsJsonApi.searchUrl(site, wd, page);
    try {
      const vp = await CmsApi.fetchSmartNet(primary, site);
      if (vp.list.length > 0) {
        return vp;
      }
      return await CmsApi.fetchSmartNet(CmsJsonApi.legacySearchUrl(site, wd, page), site);
    } catch (e) {
      return await CmsApi.fetchSmartNet(CmsJsonApi.legacySearchUrl(site, wd, page), site);
    }
  }
}
