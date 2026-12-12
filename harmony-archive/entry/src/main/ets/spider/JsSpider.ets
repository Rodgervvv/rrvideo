import { JsBridge } from './JsBridge';
import { Logger } from '../common/Logger';
import { Site, Movie, TypeClass, VideoPage, FilterGroup, FilterValue } from '../model/Models';

const TAG: string = 'JsSpider';

/** 一次蜘蛛调用的参数 */
export class SpiderCall {
  /** 驱动脚本地址（已解析为绝对 URL，或 assets:// 路径） */
  driverUrl: string = '';
  /** 规则说明：规则文件 URL / 规则代码 / 规则对象 JSON（drpy2 的 ext） */
  ext: string = '';
  /** 入口名：home / homeVod / category / detail / search / play */
  method: string = 'home';
  /** 入口参数（JSON 数组文本） */
  args: string = '[]';
  timeoutMs: number = 20000;
}

/** play() 的结果（TVBox 约定） */
export class JsPlayResult {
  /** 0=直链可直接播放；1=需要解析器（网页地址） */
  parse: number = 0;
  url: string = '';
  /** 播放所需的请求头（防盗链） */
  headers: Record<string, string> = {};
  jx: string = '';
}

/** JS 侧返回的影片条目（TVBox 字段名） */
interface JsVod {
  vod_id?: string;
  vod_name?: string;
  vod_pic?: string;
  vod_remarks?: string;
  vod_year?: string;
  vod_area?: string;
  vod_actor?: string;
  vod_director?: string;
  vod_content?: string;
  vod_play_from?: string;
  vod_play_url?: string;
  vod_tag?: string;
}

interface JsClass {
  type_id?: string;
  type_name?: string;
  type_pid?: string;
}

interface JsHome {
  class?: JsClass[];
  filters?: Record<string, JsFilter[]>;
  // drpy 的推荐流就在 home() 的 list 里；此前接口缺此字段，导致「推荐」页永远没海报
  list?: JsVod[];
}

interface JsFilter {
  key?: string;
  name?: string;
  value?: Array<Record<string, string>>;
}

interface JsVideoPage {
  list?: JsVod[];
  page?: number;
  pagecount?: number;
  limit?: number;
  total?: number;
}

interface JsDetail {
  list?: JsVod[];
}

interface JsPlay {
  parse?: number;
  url?: string;
  header?: Record<string, string>;
  jx?: string;
}

/**
 * JS 蜘蛛调度：负责驱动脚本加载、init、入口调用与结果规整。
 *
 * 与 TVBox 的调用约定保持一致：
 *   mod.default（或 __jsEvalReturn()）提供 init/home/homeVod/category/detail/play/search，
 *   除 play 外均返回 JSON 字符串。
 */
export class JsSpider {
  /** 相对路径解析基准：配置源里 `./` 是相对 spider 包（无则相对配置源地址） */
  static resolveUrl(base: string, rel: string): string {
    if (rel.length === 0) {
      return rel;
    }
    if (rel.startsWith('http://') || rel.startsWith('https://') || rel.startsWith('assets://')) {
      return rel;
    }
    if (base.length === 0) {
      return rel;
    }
    // 取 base 的目录部分（去掉 query/fragment 与末段文件名）
    let b: string = base;
    const q: number = JsSpider.indexOfAny(b, ['?', '#']);
    if (q >= 0) {
      b = b.substring(0, q);
    }
    let origin: string = '';
    const scheme: number = b.indexOf('://');
    if (scheme >= 0) {
      const slash: number = b.indexOf('/', scheme + 3);
      if (slash >= 0) {
        origin = b.substring(0, slash + 1);
        b = b.substring(slash + 1);
      } else {
        origin = `${b}/`;
        b = '';
      }
    }
    const lastSlash: number = b.lastIndexOf('/');
    const dir: string = lastSlash >= 0 ? b.substring(0, lastSlash + 1) : '';
    return origin + JsSpider.normalize(dir + rel);
  }

  /** 把 `a/b/../c` 规整为 `a/c`（ArkTS 无正则字面量，手写扫描） */
  private static normalize(path: string): string {
    const parts: string[] = path.split('/');
    const out: string[] = [];
    for (const seg of parts) {
      if (seg.length === 0 || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (out.length > 0) {
          out.pop();
        }
      } else {
        out.push(seg);
      }
    }
    return out.join('/');
  }

  private static indexOfAny(s: string, chars: string[]): number {
    let best: number = -1;
    for (const c of chars) {
      const i: number = s.indexOf(c);
      if (i >= 0 && (best < 0 || i < best)) {
        best = i;
      }
    }
    return best;
  }

  /**
   * 执行一次蜘蛛调用。返回入口结果（JSON 文本，形如 {"list":[...]}）。
   * 失败抛异常，由调用方决定降级。
   */
  static async invoke(call: SpiderCall): Promise<string> {
    if (!JsBridge.isReady()) {
      throw new Error('JS 引擎未就绪');
    }
    if (call.driverUrl.length === 0) {
      throw new Error('该源未提供 JS 驱动地址');
    }
    const script: string = JsSpider.buildScript(call);
    const raw: string = await JsBridge.eval(script, `spider:${call.method}`, call.timeoutMs);
    return JsSpider.unwrap(raw);
  }

  /**
   * 生成的脚本契约（与 host.js 的 __lastResult/__lastError 约定配合）：
   *  1. 动态 import 驱动模块（原生模块加载器支持 http(s):// / assets:// / 相对路径）
   *  2. 同一 (驱动, 规则) 组合只 init 一次；切换时重新 init（drpy2 的 rule 是模块级共享状态）
   *  3. 调用入口，结果若为 JSON 字符串则解析为对象
   */
  private static buildScript(call: SpiderCall): string {
    const driver: string = JSON.stringify(call.driverUrl);
    const ext: string = JSON.stringify(call.ext);
    const method: string = JSON.stringify(call.method);
    const args: string = call.args.length > 0 ? call.args : '[]';
    const key: string = JSON.stringify(`${call.driverUrl}|${call.ext}`);

    return `
globalThis.__lastResult = undefined;
globalThis.__lastError = undefined;
(async function () {
  try {
    var mod = await import(${driver});
    // 驱动对象解析：TVBox 原生契约 __jsEvalReturn() 优先，其次 default 导出
    var drv = null;
    if (mod && typeof mod.__jsEvalReturn === 'function') {
      drv = mod.__jsEvalReturn();
    } else if (mod && mod.default) {
      drv = mod.default;
      if (typeof drv.__jsEvalReturn === 'function') { drv = drv.__jsEvalReturn(); }
    }
    if (!drv) { drv = mod; }
    if (!drv) { throw new Error('驱动脚本没有导出对象: ' + ${driver}); }
    var key = ${key};
    if (globalThis.__drvKey !== key) {
      if (typeof drv.init === 'function') {
        var extSpec = ${ext};
        if (extSpec && extSpec.length > 0) {
          if (extSpec.charAt(0) === '{' || extSpec.charAt(0) === '[') {
            try { drv.init(JSON.parse(extSpec)); } catch (e) { drv.init(extSpec); }
          } else {
            drv.init(extSpec);
          }
        }
      }
      globalThis.__drvKey = key;
      globalThis.__drv = drv;
    } else if (globalThis.__drv) {
      drv = globalThis.__drv;
    }
    var fn = drv[${method}];
    if (typeof fn !== 'function') {
      throw new Error('驱动未实现入口 ' + ${method});
    }
    var out = fn.apply(drv, ${args});
    if (out && typeof out.then === 'function') { out = await out; }
    if (typeof out === 'string') {
      var t = out.trim();
      if (t.length > 0 && (t.charAt(0) === '{' || t.charAt(0) === '[')) {
        try { out = JSON.parse(t); } catch (e) { /* 非 JSON 就原样返回 */ }
      }
    }
    globalThis.__lastResult = out;
  } catch (e) {
    globalThis.__lastError = (e && (e.stack || e.message)) ? (e.stack || e.message) : String(e);
    globalThis.__nativeLog('error', '[spider] ' + globalThis.__lastError);
  }
})();
`;
  }

  /** 剥离结果外壳：{'json': '...'} 这类双层包装统一成纯 JSON 文本 */
  private static unwrap(raw: string): string {
    let text: string = raw;
    if (text.length === 0 || text === 'null' || text === 'undefined') {
      return '{}';
    }
    // C++ 侧对字符串结果会再包一层引号
    if (text.charAt(0) === '"' && text.charAt(text.length - 1) === '"') {
      try {
        text = JSON.parse(text) as string;
      } catch (e) {
        // 保持原样
      }
    }
    return text;
  }

  // ------------------------------------------------------------ 站点级 API

  /** 该源是否可运行（type3 且驱动为 JS） */
  static canRun(site: Site): boolean {
    return site.type === 3 && site.runnable && site.driver.length > 0;
  }

  private static call(site: Site, method: string, args: string, timeoutMs: number = 20000): Promise<string> {
    const c = new SpiderCall();
    c.driverUrl = site.driver;
    c.ext = site.ext;
    c.method = method;
    c.args = args;
    c.timeoutMs = timeoutMs;
    return JsSpider.invoke(c);
  }

  /** 首页分类（home 入口里的 class 列表） */
  static async homeClasses(site: Site): Promise<TypeClass[]> {
    const raw = await JsSpider.call(site, 'home', '[true]', 25000);
    const home = JsSpider.parse<JsHome>(raw);
    const out: TypeClass[] = [];
    const list = home === null || home.class === undefined ? [] : home.class;
    for (const c of list) {
      const id = `${c.type_id ?? ''}`;
      const nm = `${c.type_name ?? ''}`;
      if (id.length > 0 && nm.length > 0) {
        const tc = new TypeClass(id, nm);
        tc.typePid = `${c.type_pid ?? '0'}`;
        out.push(tc);
      }
    }
    return out;
  }

  /** 首页分类筛选维度（多数 JS 源不提供，返回空数组即可） */
  static async homeFilters(site: Site): Promise<Record<string, FilterGroup[]>> {
    const raw = await JsSpider.call(site, 'home', '[true]', 25000);
    const home = JsSpider.parse<JsHome>(raw);
    const out: Record<string, FilterGroup[]> = {};
    if (home === null || home.filters === undefined || home.filters === null) {
      return out;
    }
    const keys: string[] = Object.keys(home.filters);
    for (const tid of keys) {
      const groups: FilterGroup[] = [];
      const src = home.filters[tid];
      if (!Array.isArray(src)) {
        continue;
      }
      for (const f of src) {
        const key = `${f.key ?? ''}`;
        const name = `${f.name ?? ''}`;
        if (key.length === 0) {
          continue;
        }
        const g = new FilterGroup(key, name.length > 0 ? name : key);
        const vals = f.value;
        if (Array.isArray(vals)) {
          for (const v of vals) {
            const vv = `${v['v'] ?? ''}`;
            const nn = `${v['n'] ?? ''}`;
            if (vv.length > 0 || nn.length > 0) {
              g.values.push(new FilterValue(vv, nn.length > 0 ? nn : vv));
            }
          }
        }
        groups.push(g);
      }
      out[tid] = groups;
    }
    return out;
  }

  static async category(site: Site, tid: string, page: number,
                        extend: Record<string, string> | null): Promise<VideoPage> {
    const ext = extend === null ? '{}' : JSON.stringify(extend);
    const args = `[${JSON.stringify(tid)},${JSON.stringify(`${page}`)},false,${ext}]`;
    const raw = await JsSpider.call(site, 'category', args, 25000);
    const vp = JsSpider.parse<JsVideoPage>(raw);
    return JsSpider.toPage(vp, site.key, page);
  }

  /**
   * 推荐列表：JS 源的推荐流来自蜘蛛 home()，而不是 category('')。
   * 此前「推荐」页走 category('')，多数 drpy 源会返回空 → 推荐页没有海报。
   * 兼容两种情况：home() 直接给 list；只给 class 时再退回 category('')。
   */
  static async homePage(site: Site): Promise<VideoPage> {
    const out = new VideoPage();
    let home: JsHome | null = null;
    try {
      const raw = await JsSpider.call(site, 'home', '[]', 25000);
      home = JsSpider.parse<JsHome>(raw);
    } catch (e) {
      home = null;
    }
    if (home !== null) {
      const cls = Array.isArray(home.class) ? home.class : [];
      for (const c of cls) {
        const id = `${c.type_id ?? ''}`;
        const nm = `${c.type_name ?? ''}`;
        if (id.length > 0 && nm.length > 0) {
          const tc = new TypeClass(id, nm);
          tc.typePid = `${c.type_pid ?? '0'}`;
          out.classes.push(tc);
        }
      }
      const lst = Array.isArray(home.list) ? home.list : [];
      for (const v of lst) {
        const m = JsSpider.toMovie(v, site.key);
        if (m !== null) {
          out.list.push(m);
        }
      }
    }
    if (out.list.length === 0) {
      // 该源 home() 不带列表：退回分类接口（老行为）
      return await JsSpider.category(site, '', 1, null);
    }
    out.page = 1;
    out.pageCount = 1;
    return out;
  }

  static async detail(site: Site, id: string): Promise<Movie | null> {
    const raw = await JsSpider.call(site, 'detail', `[${JSON.stringify(id)}]`, 25000);
    const det = JsSpider.parse<JsDetail>(raw);
    if (det === null || !Array.isArray(det.list) || det.list.length === 0) {
      return null;
    }
    return JsSpider.toMovie(det.list[0], site.key);
  }

  static async search(site: Site, wd: string, page: number): Promise<VideoPage> {
    const args = `[${JSON.stringify(wd)},false,${JSON.stringify(`${page}`)}]`;
    const raw = await JsSpider.call(site, 'search', args, 25000);
    const vp = JsSpider.parse<JsVideoPage>(raw);
    return JsSpider.toPage(vp, site.key, page);
  }

  /** 播放：flag 为线路名（vod_play_from），id 为该集在详情里给出的地址 */
  static async play(site: Site, flag: string, id: string): Promise<JsPlayResult> {
    const args = `[${JSON.stringify(flag)},${JSON.stringify(id)},[]]`;
    const raw = await JsSpider.call(site, 'play', args, 25000);
    const p = JsSpider.parse<JsPlay>(raw);
    const out = new JsPlayResult();
    if (p === null) {
      return out;
    }
    out.parse = typeof p.parse === 'number' ? p.parse : 0;
    out.url = typeof p.url === 'string' ? p.url : '';
    out.jx = typeof p.jx === 'string' ? p.jx : '';
    if (p.header !== undefined && p.header !== null) {
      const keys: string[] = Object.keys(p.header);
      for (const k of keys) {
        out.headers[k] = `${p.header[k]}`;
      }
    }
    return out;
  }

  // ------------------------------------------------------------ 结果映射

  private static parse<T>(raw: string): T | null {
    if (raw.length === 0 || raw === 'null' || raw === '{}') {
      return null;
    }
    try {
      return JSON.parse(raw) as T;
    } catch (e) {
      Logger.error(TAG, `结果解析失败: ${(e as Error).message}, raw=${JsSpider.short(raw)}`);
      return null;
    }
  }

  private static toPage(vp: JsVideoPage | null, siteKey: string, fallbackPage: number): VideoPage {
    const out = new VideoPage();
    out.page = fallbackPage;
    if (vp === null) {
      return out;
    }
    const list = Array.isArray(vp.list) ? vp.list : [];
    for (const v of list) {
      const m = JsSpider.toMovie(v, siteKey);
      if (m !== null) {
        out.list.push(m);
      }
    }
    out.page = typeof vp.page === 'number' ? vp.page : fallbackPage;
    out.pageCount = typeof vp.pagecount === 'number' ? vp.pagecount : 1;
    out.total = typeof vp.total === 'number' ? vp.total : out.list.length;
    return out;
  }

  private static toMovie(v: JsVod, siteKey: string): Movie | null {
    const id = `${v.vod_id ?? ''}`;
    const name = `${v.vod_name ?? ''}`;
    if (name.length === 0) {
      return null;
    }
    const m = new Movie();
    m.vodId = id;
    m.name = name;
    m.pic = `${v.vod_pic ?? ''}`;
    m.remarks = `${v.vod_remarks ?? ''}`;
    m.year = `${v.vod_year ?? ''}`;
    m.area = `${v.vod_area ?? ''}`;
    m.actor = `${v.vod_actor ?? ''}`;
    m.director = `${v.vod_director ?? ''}`;
    m.content = `${v.vod_content ?? ''}`;
    m.playFrom = `${v.vod_play_from ?? ''}`;
    m.playUrl = `${v.vod_play_url ?? ''}`;
    m.siteKey = siteKey;
    return m;
  }

  /** 引擎自检：逐项探测原生 VM、模块加载、HTTP、内置库，返回逐条结论 */
  static async selfTest(): Promise<string[]> {
    const lines: string[] = [];
    if (!JsBridge.isReady()) {
      lines.push('✕ 桥接未初始化');
      return lines;
    }
    try {
      const r = await JsBridge.eval('__lastResult = { n: 1 + 1, k: "quickjs" };', 'selftest:basic', 8000);
      lines.push(`✓ 原生 VM 执行 ${JsSpider.short(r)}`);
    } catch (e) {
      lines.push(`✕ 原生 VM: ${JsSpider.short((e as Error).message)}`);
    }
    try {
      const r = await JsBridge.eval(
        'var res = req("https://www.baidu.com/", {headers:{"User-Agent":"Mozilla/5.0 tvbox"}});'
        + '__lastResult = { ok: res.ok, status: res.status, len: res.content.length };',
        'selftest:http', 25000);
      lines.push(`✓ HTTP 桥 ${JsSpider.short(r)}`);
    } catch (e) {
      lines.push(`✕ HTTP 桥: ${JsSpider.short((e as Error).message)}`);
    }
    try {
      const r = await JsBridge.eval(
        'var m = await import("assets://js/lib/cat.js");'
        + '__lastResult = { keys: Object.keys(m).length, hasCheerio: !!m.cheerio, hasCrypto: !!m.Crypto };',
        'selftest:cat', 30000);
      lines.push(`✓ 内置库 cat.js ${JsSpider.short(r)}`);
    } catch (e) {
      lines.push(`✕ 内置库 cat.js: ${JsSpider.short((e as Error).message)}`);
    }
    try {
      const r = await JsBridge.eval(
        'var m = await import("assets://js/lib/cheerio.min.js");'
        + 'var $ = m.default.load("<a href=\\"http://x/1.m3u8\\">A</a>");'
        + '__lastResult = { title: $("a").text(), href: $("a").attr("href") };',
        'selftest:cheerio', 30000);
      lines.push(`✓ cheerio 解析 ${JsSpider.short(r)}`);
    } catch (e) {
      lines.push(`✕ cheerio 解析: ${JsSpider.short((e as Error).message)}`);
    }
    return lines;
  }

  private static short(s: string): string {
    const one: string = s.split('\n')[0];
    return one.length > 160 ? `${one.substring(0, 160)}…` : one;
  }
}
