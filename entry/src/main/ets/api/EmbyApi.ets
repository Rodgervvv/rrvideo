import { Http, HttpReply } from './Http';
import { Logger } from '../common/Logger';
import { AppState } from '../model/AppState';
import { FilterGroup, FilterValue, Movie, Site, TypeClass, VideoPage, PlayGroup, Episode } from '../model/Models';

const TAG: string = 'Emby';

/**
 * Emby 媒体服务器源（site.type === 4）。
 *
 * 与其余源的差别只有一个：数据来自 Emby 的 JSON API，而不是 TVBox 采集接口。
 * 因此本类的职责就是"把 Emby 的 JSON 映射成现有的 Movie / PlayGroup"，
 * 让详情页、播放器、聚合、收藏、历史、续播**全部零改动复用**。
 *
 * ★★ 硬约束（这是第三方共享服务器，2026-10-16 用户明确要求"不要触发风控"）★★
 *   ① 只登录一次：token 落库长期复用；仅 401/403 时**重登一次**再试，绝不循环重试；
 *      DeviceId 固定（服务器签发的 JWT 里带 did，换了 DeviceId token 立即失效）；
 *   ② 串行 + 最小间隔：所有请求经 `EmbyApi.call()`，相邻请求间隔 ≥ MIN_GAP_MS；
 *   ③ 能缓存就缓存：Views 24h / 列表 10min / 详情 30min / 搜索 5min（存 prefs，LRU 150 条）；
 *   ④ 不预取、不轮询：列表不拉剧集、不做海报补拉泵、探测结果按会话记忆；
 *   ⑤ 零写入：一期不回传播放进度/已看状态（不调 Sessions/Playing*、不改 UserData）。
 *
 * 播放策略（用户 2026-10-16 定稿）：**只做直连**——用服务器下发的 DirectStreamUrl
 * （static=true，即原文件直出，不占服务器 CPU、不转码）。特殊容器/编码（本服务器实测
 * 大量 MKV + HEVC Main10 + DTS/EAC3）能否在 AVPlayer 解码，由客户端侧单独处理，不依赖服务端转码。
 */

const CACHE_PREFIX: string = 'emby_v1|';
const MIN_GAP_MS: number = 400;                 // 相邻请求最小间隔（风控）
const LIST_LIMIT: number = 30;
const SEARCH_LIMIT: number = 20;
const EP_LIMIT: number = 500;                   // 一次拉全集的集数上限
const TTL_VIEWS: number = 24 * 3600 * 1000;
const TTL_LIST: number = 10 * 60 * 1000;
const TTL_DETAIL: number = 30 * 60 * 1000;
const TTL_SEARCH: number = 5 * 60 * 1000;
const TTL_FILTERS: number = 24 * 3600 * 1000;   // 媒体库筛选维度（类型/年份/分级）缓存 24h
const CACHE_MAX: number = 150;
const CLIENT_NAME: string = 'TVBoxHarmony';
const CLIENT_VER: string = '1.0.0';
const LATEST_ID: string = 'latest';             // 虚拟分类：最近添加
const LATEST_NAME: string = '最近添加';
/** 列表接口只要轻字段（不含 Overview：列表用不到，省流量也省服务器开销） */
const LIST_FIELDS: string = 'ProductionYear,CommunityRating,Genres,PrimaryImageAspectRatio';
const DETAIL_FIELDS: string = 'Overview,People,Genres,ProductionYear,CommunityRating,RunTimeTicks,MediaSources';
const EP_FIELDS: string = 'Overview,MediaSources';

/** 登录结果（设置页校验/回显用） */
export class EmbyLogin {
  ok: boolean = false;
  token: string = '';
  userId: string = '';
  userName: string = '';
  serverName: string = '';
  version: string = '';
  error: string = '';
}

export class EmbyApi {
  // 串行链：每个请求接在上一个"请求完成"之后，再等最小间隔，保证既串行又限频
  private static tail: Promise<void> = Promise.resolve();
  private static lastAt: number = 0;
  // 探测结果会话级记忆：首页的源探测不能反复打服务器
  private static probeMemo: Map<string, number> = new Map<string, number>();
  private static lastAuthFail: boolean = false;
  private static reloginBusy: boolean = false;

  // ===== 基础设施 =====

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  /** ★所有 Emby 网络请求的唯一出口：串行 + 最小间隔（风控硬约束，勿绕过） */
  private static async call(fn: () => Promise<HttpReply>): Promise<HttpReply> {
    const prev = EmbyApi.tail;
    const mine: Promise<HttpReply> = prev.then(async () => {
      const gap = EmbyApi.lastAt + MIN_GAP_MS - Date.now();
      if (gap > 0) {
        await EmbyApi.sleep(gap);
      }
      EmbyApi.lastAt = Date.now();
      return await fn();
    });
    EmbyApi.tail = mine.then(() => {
    }, () => {
    });
    return await mine;
  }

  /** 固定的设备 Id：服务器签发的 token 内嵌 did，必须持久稳定（换新 Id → token 立即失效） */
  static deviceIdOf(site: Site): string {
    return site.deviceId.length > 0 ? site.deviceId : 'tvboxharmony';
  }

  /** 地址归一化：去尾斜杠、缺协议补 https（用户手输入口） */
  static normalizeHost(input: string): string {
    let h = input.trim();
    while (h.length > 0 && h.endsWith('/')) {
      h = h.substring(0, h.length - 1);
    }
    if (h.length > 0 && h.indexOf('://') < 0) {
      h = `https://${h}`;
    }
    return h;
  }

  /**
   * 由「协议 / 地址 / 端口 / 路径」拼出服务器根地址（配置面板的分项输入 → 单一 URL）。
   * 端口按协议给默认值：https=443、http=80（与默认端口一致时省略，地址更干净）。
   */
  static buildHost(https: boolean, host: string, port: string, path: string): string {
    const scheme = https ? 'https' : 'http';
    let h = host.trim();
    h = h.replace(/^https?:\/\//, '');
    h = h.split('/')[0].trim();
    if (h.length === 0) {
      return '';
    }
    let p = port.trim();
    if ((scheme === 'https' && p === '443') || (scheme === 'http' && p === '80')) {
      p = '';
    }
    let base = `${scheme}://${h}${p.length > 0 ? `:${p}` : ''}`;
    let pa = path.trim();
    if (pa.length > 0) {
      if (pa.charAt(0) !== '/') {
        pa = `/${pa}`;
      }
      while (pa.endsWith('/')) {
        pa = pa.substring(0, pa.length - 1);
      }
      base += pa;
    }
    return base;
  }

  /** 反向拆分既有地址（编辑已有服务器时回显用）→ [协议, 地址, 端口, 路径] */
  static splitHost(host: string): string[] {
    const out: string[] = ['https', '', '', ''];
    let s = host.trim();
    if (s.length === 0) {
      return out;
    }
    const https = s.indexOf('http://') !== 0;
    out[0] = https ? 'https' : 'http';
    s = s.replace(/^https?:\/\//, '');
    const slash = s.indexOf('/');
    let authority = slash >= 0 ? s.substring(0, slash) : s;
    out[3] = slash >= 0 ? s.substring(slash) : '';
    const colon = authority.lastIndexOf(':');
    if (colon > 0) {
      out[2] = authority.substring(colon + 1);
      authority = authority.substring(0, colon);
    } else {
      out[2] = https ? '443' : '80';
    }
    out[1] = authority;
    return out;
  }

  private static authHeader(deviceId: string): string {
    return `MediaBrowser Client="${CLIENT_NAME}", Device="HarmonyOS", DeviceId="${deviceId}", Version="${CLIENT_VER}"`;
  }

  private static urlOf(site: Site, pathNoKey: string): string {
    const sep = pathNoKey.indexOf('?') >= 0 ? '&' : '?';
    return `${site.api}${pathNoKey}${sep}api_key=${encodeURIComponent(site.token)}`;
  }

  private static str(o: Record<string, Object>, k: string): string {
    const v = o[k];
    return v === null || v === undefined ? '' : `${v}`;
  }

  private static num(o: Record<string, Object>, k: string): number {
    const v = o[k];
    return typeof v === 'number' ? v as number : 0;
  }

  private static strList(o: Record<string, Object>, k: string): string[] {
    const v = o[k];
    if (!Array.isArray(v)) {
      return [];
    }
    const arr = v as Array<Object>;
    const out: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      if (arr[i] !== null && arr[i] !== undefined) {
        out.push(`${arr[i]}`);
      }
    }
    return out;
  }

  /** 兼容两种响应形态：裸数组（Items/Latest）与 {Items:[...]} */
  private static itemsOf(d: Object | null): Array<Record<string, Object>> {
    if (d === null || d === undefined) {
      return [];
    }
    if (Array.isArray(d)) {
      return d as Array<Record<string, Object>>;
    }
    const o = d as Record<string, Object>;
    const v = o['Items'];
    return Array.isArray(v) ? v as Array<Record<string, Object>> : [];
  }

  private static cacheGet(key: string, ttlMs: number): Object | null {
    const raw = AppState.getString(key, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      if (Date.now() - t >= ttlMs) {
        return null;
      }
      return o['_d'] as Object;
    } catch (e) {
      return null;
    }
  }

  private static cachePut(key: string, data: Object): void {
    try {
      AppState.putString(key, JSON.stringify({ '_t': Date.now(), '_d': data }));
      AppState.trimCache(CACHE_PREFIX, CACHE_MAX);
    } catch (e) {
      Logger.info(TAG, `cache put fail: ${(e as Error).message}`);
    }
  }

  // ===== 登录 =====

  /**
   * 登录（并入用户名密码校验）。设置页"添加/编辑 Emby 服务器"用它做保存前校验。
   *
   * ★错误文案必须如实反映服务器返回：
   *   401 = 账号或密码错误；403 = 服务器拒绝（实测最常见的两种是 "device limit exceeded"
   *   （超出设备授权数）与网关拦截），**不能一律说成"密码错误"**——曾因此误判排查方向。
   */
  static async login(host: string, account: string, pass: string, deviceId: string): Promise<EmbyLogin> {
    const out = new EmbyLogin();
    const base = EmbyApi.normalizeHost(host);
    if (base.length < 8 || account.trim().length === 0) {
      out.error = '请填写服务器地址与用户名';
      return out;
    }
    const dev = deviceId.trim().length > 0 ? deviceId.trim() : 'tvboxharmony';
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Emby-Authorization': EmbyApi.authHeader(dev)
    };
    const body = JSON.stringify({ 'Username': account.trim(), 'Pw': pass });
    const r = await EmbyApi.call(() => Http.requestText('POST', `${base}/Users/AuthenticateByName`,
      body, headers, 10000, 20000));
    if (r.code < 200 || r.code >= 300 || r.text.length === 0) {
      const detail = EmbyApi.errorTextOf(r.text);
      Logger.info(TAG, `login fail: http=${r.code} dev=${dev.substring(0, 12)} detail=${detail} err=${r.err}`);
      out.error = EmbyApi.explainLoginFail(r.code, detail, r.err);
      return out;
    }
    try {
      const d = JSON.parse(r.text) as Record<string, Object>;
      out.token = EmbyApi.str(d, 'AccessToken');
      const u = d['User'];
      if (u !== null && u !== undefined) {
        const ur = u as Record<string, Object>;
        out.userId = EmbyApi.str(ur, 'Id');
        out.userName = EmbyApi.str(ur, 'Name');
      }
    } catch (e) {
      out.error = `登录响应解析失败：${(e as Error).message}`;
      return out;
    }
    if (out.token.length === 0 || out.userId.length === 0) {
      out.error = '登录响应缺少凭证（token/userId）';
      return out;
    }
    // 服务器信息：顺手取一次用于回显（失败不影响登录判定）
    const info = await EmbyApi.call(() => Http.requestText('GET',
      `${base}/System/Info?api_key=${encodeURIComponent(out.token)}`, '', null, 8000, 12000));
    if (info.code >= 200 && info.code < 300 && info.text.length > 0) {
      try {
        const si = JSON.parse(info.text) as Record<string, Object>;
        out.serverName = EmbyApi.str(si, 'ServerName');
        out.version = EmbyApi.str(si, 'Version');
      } catch (e) {
      }
    }
    out.ok = true;
    Logger.info(TAG, `login ok: ${out.userName} @ ${out.serverName} ${out.version} dev=${dev}`);
    return out;
  }

  /** 取服务器错误正文里的 `{"error":"..."}`（Emby 用它说明拒绝原因） */
  private static errorTextOf(body: string): string {
    if (body.length === 0) {
      return '';
    }
    try {
      const d = JSON.parse(body) as Record<string, Object>;
      const e = d['error'];
      if (e !== null && e !== undefined && `${e}`.length > 0) {
        return `${e}`;
      }
    } catch (err) {
    }
    return body.length > 120 ? `${body.substring(0, 120)}…` : body;
  }

  /** 把 HTTP 状态 + 服务器说明翻译成可执行的中文提示 */
  private static explainLoginFail(code: number, detail: string, netErr: string): string {
    const low = detail.toLowerCase();
    if (low.indexOf('device limit') >= 0) {
      return '该服务器已达到设备数量上限（device limit exceeded）：请在服务器后台删除不用的设备，'
        + '或展开「高级」填入一个已注册的设备 ID';
    }
    if (code === 401) {
      return '用户名或密码不正确';
    }
    if (code === 403) {
      return detail.length > 0 ? `服务器拒绝登录（HTTP 403）：${detail}` : '服务器拒绝登录（HTTP 403，可能被网关拦截）';
    }
    if (code === 404) {
      return '地址不对：该服务器没有 Emby 接口（请检查端口与路径）';
    }
    if (code === 0) {
      return netErr.length > 0 ? `连接失败：${netErr}` : '连接失败（网络不可达）';
    }
    return detail.length > 0 ? `服务器返回 HTTP ${code}：${detail}` : `服务器返回 HTTP ${code}`;
  }

  /** token 失效后重登一次（风控：同一时刻只允许一个在途重登，且绝不循环） */
  private static async relogin(site: Site): Promise<boolean> {
    if (EmbyApi.reloginBusy || site.account.length === 0) {
      return false;
    }
    EmbyApi.reloginBusy = true;
    try {
      Logger.info(TAG, `token expired, re-login once: ${site.key}`);
      const r = await EmbyApi.login(site.api, site.account, site.pass, EmbyApi.deviceIdOf(site));
      if (r.ok) {
        site.token = r.token;
        site.userId = r.userId;
        AppState.saveEmbyToken(site.key, r.token, r.userId);
        return true;
      }
      Logger.info(TAG, `re-login failed: ${r.error}`);
      return false;
    } finally {
      EmbyApi.reloginBusy = false;
    }
  }

  // ===== 请求（带缓存 + 一次重登）=====

  private static async getJson(site: Site, pathNoKey: string): Promise<Object | null> {
    EmbyApi.lastAuthFail = false;
    const r = await EmbyApi.call(() => Http.requestText('GET', EmbyApi.urlOf(site, pathNoKey), '', null, 8000, 20000));
    if (r.code === 401 || r.code === 403) {
      EmbyApi.lastAuthFail = true;
      return null;
    }
    if (r.code < 200 || r.code >= 300 || r.text.length === 0) {
      if (r.code !== 0) {
        Logger.info(TAG, `http ${r.code}: ${pathNoKey.substring(0, 80)}`);
      } else if (r.err.length > 0) {
        Logger.info(TAG, `net fail: ${r.err}`);
      }
      return null;
    }
    try {
      return JSON.parse(r.text) as Object;
    } catch (e) {
      Logger.info(TAG, `json fail: ${(e as Error).message}`);
      return null;
    }
  }

  private static async get(site: Site, pathNoKey: string, ttlMs: number): Promise<Object | null> {
    const ck = `${CACHE_PREFIX}${site.key}|${pathNoKey}`;
    if (ttlMs > 0) {
      const hit = EmbyApi.cacheGet(ck, ttlMs);
      if (hit !== null) {
        return hit;
      }
    }
    let data = await EmbyApi.getJson(site, pathNoKey);
    if (data === null && EmbyApi.lastAuthFail) {
      const ok = await EmbyApi.relogin(site);
      if (ok) {
        data = await EmbyApi.getJson(site, pathNoKey);
      }
    }
    if (data !== null && ttlMs > 0) {
      EmbyApi.cachePut(ck, data);
    }
    return data;
  }

  // ===== CmsApi 五个入口 =====

  /**
   * 轻量探测：/System/Info（该服务器把 /System/Info/Public 关掉了，必须带鉴权）。
   * 返回耗时 ms；-1 = 不可达；-2 = 服务器可达但鉴权失败（token 失效且重登失败）。
   * ★结果按会话记忆：首页探测不会反复打服务器。
   */
  static async probe(site: Site): Promise<number> {
    const memo = EmbyApi.probeMemo.get(site.key);
    if (memo !== undefined) {
      return memo;
    }
    const t0 = Date.now();
    const r = await EmbyApi.call(() => Http.requestText('GET', EmbyApi.urlOf(site, '/System/Info'), '', null, 6000, 8000));
    let out = -1;
    if (r.code === 401 || r.code === 403) {
      out = -2;
    } else if (r.code >= 200 && r.code < 300) {
      out = Date.now() - t0;
    }
    EmbyApi.probeMemo.set(site.key, out);
    Logger.info(TAG, `probe ${site.key}: ${out}`);
    return out;
  }

  /** 分类 = 媒体库（Views）+ 虚拟"最近添加" */
  static async fetchClasses(site: Site): Promise<TypeClass[]> {
    const out: TypeClass[] = [];
    const d = await EmbyApi.get(site, `/Users/${site.userId}/Views`, TTL_VIEWS);
    const items = EmbyApi.itemsOf(d);
    // "最近添加"放首位：无分类的推荐流（首页）就是它
    out.push(new TypeClass(LATEST_ID, LATEST_NAME));
    for (let i = 0; i < items.length; i++) {
      const id = EmbyApi.str(items[i], 'Id');
      const nm = EmbyApi.str(items[i], 'Name');
      if (id.length > 0 && nm.length > 0) {
        out.push(new TypeClass(id, nm));
      }
    }
    Logger.info(TAG, `classes: ${out.length - 1} views (+latest)`);
    return out;
  }

  /** 列表：tid 空/latest = 最近添加；否则按媒体库查（Movie + Series） */
  static async list(site: Site, tid: string, page: number, params: Record<string, string> | null): Promise<VideoPage> {
    const vp = new VideoPage();
    const p = page > 0 ? page : 1;
    if (tid.length === 0 || tid === LATEST_ID) {
      const d = await EmbyApi.get(site,
        `/Users/${site.userId}/Items/Latest?Limit=${LIST_LIMIT}&Fields=${LIST_FIELDS}&ImageTypeLimit=1&EnableImageTypes=Primary`,
        TTL_LIST);
      const items = EmbyApi.itemsOf(d);
      for (let i = 0; i < items.length; i++) {
        vp.list.push(EmbyApi.itemToMovie(site, items[i]));
      }
      vp.page = 1;
      vp.pageCount = 1;
      vp.total = items.length;
      return vp;
    }
    const start = (p - 1) * LIST_LIMIT;
    const fq = EmbyApi.filterQuery(params);
    const path = `/Users/${site.userId}/Items?ParentId=${encodeURIComponent(tid)}&Recursive=true`
      + `&IncludeItemTypes=Movie,Series&Fields=${LIST_FIELDS}&ImageTypeLimit=1&EnableImageTypes=Primary`
      + fq
      + `&StartIndex=${start}&Limit=${LIST_LIMIT}`;
    const d = await EmbyApi.get(site, path, TTL_LIST);
    const items = EmbyApi.itemsOf(d);
    for (let i = 0; i < items.length; i++) {
      vp.list.push(EmbyApi.itemToMovie(site, items[i]));
    }
    let total = items.length;
    if (d !== null && !Array.isArray(d)) {
      total = EmbyApi.num(d as Record<string, Object>, 'TotalRecordCount');
    }
    // ★探针（2026-10-17，定位"Emby 下切换筛选器不生效"）：一行看清
    //   ① 实际拼出的筛选参数（有没有真的带上 Years/Genres/…）
    //   ② 服务端认账后返回多少条（total 是服务端给的 TotalRecordCount）
    //   ③ 首条的年份 —— 若带了 Years=2025 却返回 2026 的片，即为服务端未按参数过滤
    Logger.info(TAG, `list q=[${fq}] -> ${vp.list.length} 条/total=${total}`
      + (vp.list.length > 0 ? ` 首条=${vp.list[0].name}(${vp.list[0].year})` : ''));
    vp.page = p;
    vp.total = total;
    vp.pageCount = total > 0 ? Math.ceil(total / LIST_LIMIT) : 1;
    return vp;
  }

  /** 详情：电影 1 请求；剧集 2 请求（一次拿全集，按季分组为线路） */
  static async detail(site: Site, id: string): Promise<Movie | null> {
    const d = await EmbyApi.get(site,
      `/Users/${site.userId}/Items/${encodeURIComponent(id)}?Fields=${DETAIL_FIELDS}`, TTL_DETAIL);
    if (d === null || Array.isArray(d)) {
      return null;
    }
    const it = d as Record<string, Object>;
    const m = EmbyApi.itemToMovie(site, it);
    if (m.name.length === 0) {
      return null;
    }
    // 演职人员
    const people = it['People'];
    if (Array.isArray(people)) {
      const arr = people as Array<Record<string, Object>>;
      const actors: string[] = [];
      let director = '';
      for (let i = 0; i < arr.length; i++) {
        const kind = EmbyApi.str(arr[i], 'Type');
        const nm = EmbyApi.str(arr[i], 'Name');
        if (nm.length === 0) {
          continue;
        }
        if (kind === 'Director') {
          director = director.length === 0 ? nm : `${director}、${nm}`;
        } else if (kind === 'Actor' && actors.length < 5) {
          actors.push(nm);
        }
      }
      m.actor = actors.join('、');
      m.director = director;
    }
    // 播放数据（详情页只认 playFrom/playUrl 这两个 TVBox 约定字段）
    let groups: PlayGroup[] = [];
    if (EmbyApi.str(it, 'Type') === 'Series') {
      const ed = await EmbyApi.get(site,
        `/Shows/${encodeURIComponent(id)}/Episodes?UserId=${site.userId}&Fields=${EP_FIELDS}&Limit=${EP_LIMIT}`,
        TTL_DETAIL);
      groups = EmbyApi.groupEpisodes(site, EmbyApi.itemsOf(ed));
      let totalEp = 0;
      for (let i = 0; i < groups.length; i++) {
        totalEp += groups[i].episodes.length;
      }
      if (totalEp > 0) {
        m.remarks = `全 ${totalEp} 集`;
      }
    } else {
      groups = EmbyApi.movieGroups(site, it);
    }
    if (groups.length > 0) {
      const pair = EmbyApi.playText(groups);
      m.playFrom = pair[0];
      m.playUrl = pair[1];
    }
    return m;
  }

  /** 搜索（Search/Hints；结果中无简介，打开详情时再拉完整信息） */
  static async search(site: Site, wd: string, page: number): Promise<VideoPage> {
    const vp = new VideoPage();
    const p = page > 0 ? page : 1;
    const start = (p - 1) * SEARCH_LIMIT;
    const path = `/Search/Hints?SearchTerm=${encodeURIComponent(wd)}&UserId=${site.userId}`
      + `&IncludeItemTypes=Movie,Series&Limit=${SEARCH_LIMIT}&StartIndex=${start}`;
    const d = await EmbyApi.get(site, path, TTL_SEARCH);
    let total = 0;
    if (d !== null && !Array.isArray(d)) {
      const o = d as Record<string, Object>;
      total = EmbyApi.num(o, 'TotalRecordCount');
      const hints = o['SearchHints'];
      if (Array.isArray(hints)) {
        const arr = hints as Array<Record<string, Object>>;
        for (let i = 0; i < arr.length; i++) {
          const m = EmbyApi.hintToMovie(site, arr[i]);
          if (m.vodId.length > 0 && m.name.length > 0) {
            vp.list.push(m);
          }
        }
      }
    }
    vp.page = p;
    vp.total = total;
    vp.pageCount = total > 0 ? Math.ceil(total / SEARCH_LIMIT) : 1;
    return vp;
  }

  // ===== 筛选（Emby 原生维度，2026-10-17）=====

  /**
   * 把 UI 的筛选选择翻译成 Emby 查询参数。
   * ★Emby 没有 Apple CMS 的 `hits/score/area` 概念，对应维度见 `fetchFilters()`：
   *   `by`    → SortBy/SortOrder（DateCreated 最近添加 / CommunityRating 评分 / SortName 名称 / ProductionYear 年份）
   *   `genre` → Genres（媒体库里实际存在的类型，来自 /Items/Filters）
   *   `year`  → Years
   *   `rate`  → OfficialRatings（分级）
   *   `watched` → Filters=IsPlayed / IsUnplayed
   */
  private static filterQuery(params: Record<string, string> | null): string {
    let out = '';
    const by = params !== null && params['by'] !== undefined ? params['by'] : '';
    let sortBy = 'DateCreated';
    // 各字段的"自然默认方向"：名称默认 A→Z，其余默认最新/最高在前
    let order = by === 'name' ? 'Ascending' : 'Descending';
    if (by === 'premiere') {
      sortBy = 'PremiereDate';
    } else if (by === 'rating') {
      sortBy = 'CommunityRating';
    } else if (by === 'name') {
      sortBy = 'SortName';
    } else if (by === 'year') {
      sortBy = 'ProductionYear';
    } else if (by === 'random') {
      sortBy = 'Random';
    }
    // ★方向独立成参（UI 的「方向」行）：显式指定优先于上面的自然默认，
    //   用来表达用户要的"按发行时间从早到晚"（by=premiere & dir=asc）。
    //   Random 无方向语义，交给服务器忽略。
    const dir = params !== null && params['dir'] !== undefined ? params['dir'] : '';
    if (dir === 'asc') {
      order = 'Ascending';
    } else if (dir === 'desc') {
      order = 'Descending';
    }
    out += `&SortBy=${sortBy}&SortOrder=${order}`;
    if (params === null) {
      return out;
    }
    const g = params['genre'];
    if (g !== undefined && g.length > 0) {
      out += `&Genres=${encodeURIComponent(g)}`;
    }
    // ★★年份过滤已移除（2026-10-17 真机实测）：本服务器**忽略** `Years` /
    //    `MinProductionYear`+`MaxProductionYear` / `ProductionYear` / `Years=a,a`
    //    （四种写法下 TotalRecordCount 恒为未过滤总数 2922），
    //    而 `Genres`(→1418) / `OfficialRatings`(→469) / `Filters`(IsPlayed 39 / IsUnplayed 2883) 均生效。
    //    故「年份」不能再作为筛选维度暴露给用户（假控件）；排序改用 `by=year`（制作年份）。
    const r = params['rate'];
    if (r !== undefined && r.length > 0) {
      out += `&OfficialRatings=${encodeURIComponent(r)}`;
    }
    const w = params['watched'];
    if (w === 'played') {
      out += '&Filters=IsPlayed';
    } else if (w === 'unplayed') {
      out += '&Filters=IsUnplayed';
    }
    return out;
  }

  /**
   * 媒体库的可用筛选维度（Emby `/Items/Filters`）：类型(Genres) / 年份(Years) / 分级(OfficialRatings)。
   * 结果按 库+源 缓存 24h（**同一媒体库只问服务器一次**，符合第三方服务器风控要求）。
   */
  static async fetchFilters(site: Site, parentId: string): Promise<FilterGroup[]> {
    const out: FilterGroup[] = [];
    if (parentId.length === 0) {
      return out;
    }
    const path = `/Items/Filters?UserId=${site.userId}&ParentId=${encodeURIComponent(parentId)}`
      + `&IncludeItemTypes=Movie,Series`;
    const d = await EmbyApi.get(site, path, TTL_FILTERS);
    const o = EmbyApi.dictOf(d);
    if (o === null) {
      return out;
    }
    const genres = EmbyApi.strList(o, 'Genres');
    if (genres.length > 0) {
      const g = new FilterGroup('genre', '类型');
      // 类型可能很多（实测 18 个），限制在 24 个以内避免面板过长
      for (let i = 0; i < genres.length && i < 24; i++) {
        g.values.push(new FilterValue(genres[i], genres[i]));
      }
      out.push(g);
    }
    // ★★年份维度**不再产出**（2026-10-17 真机实测）：服务器虽然在 /Items/Filters 里返回 Years(65)，
    //    但 /Items 查询**忽略一切年份过滤**（Years / MinProductionYear+MaxProductionYear /
    //    ProductionYear / Years=a,a 四种写法下 TotalRecordCount 恒为未过滤总数）。
    //    把它做成筛选行 = 点了没反应的假控件 → 直接不暴露；"按年份"改由「排序 → 制作年份」承担。
    const rates = EmbyApi.strList(o, 'OfficialRatings');
    if (rates.length > 0) {
      const rg = new FilterGroup('rate', '分级');
      for (let i = 0; i < rates.length && i < 12; i++) {
        rg.values.push(new FilterValue(rates[i], rates[i]));
      }
      out.push(rg);
    }
    Logger.info(TAG, `filters(${parentId.substring(0, 8)}): ${out.length} 组`);
    return out;
  }

  /** 对象字典（非数组时返回自身；数组或空返回 null） */
  private static dictOf(d: Object | null): Record<string, Object> | null {
    if (d === null || d === undefined || Array.isArray(d)) {
      return null;
    }
    return d as Record<string, Object>;
  }

  // ===== 映射：Emby JSON → Movie / PlayGroup =====

  /** 海报地址（api_key 随查询参数，PosterImage 可直接加载，无需额外请求头） */
  private static picUrl(site: Site, id: string, tag: string): string {
    let u = `${site.api}/Items/${encodeURIComponent(id)}/Images/Primary?maxHeight=720&quality=90`;
    if (tag.length > 0) {
      u += `&tag=${encodeURIComponent(tag)}`;
    }
    return `${u}&api_key=${encodeURIComponent(site.token)}`;
  }

  private static primaryTagOf(it: Record<string, Object>): string {
    const direct = EmbyApi.str(it, 'PrimaryImageTag');
    if (direct.length > 0) {
      return direct;
    }
    const tags = it['ImageTags'];
    if (tags !== null && tags !== undefined) {
      const t = (tags as Record<string, Object>)['Primary'];
      if (typeof t === 'string') {
        return t as string;
      }
    }
    return '';
  }

  /**
   * Item → Movie。
   * ★typeName 必须映射成含"剧/电影"的字样：豆瓣匹配、多季聚合、详情页类型判断都按这个白名单走。
   */
  static itemToMovie(site: Site, it: Record<string, Object>): Movie {
    const m = new Movie();
    m.siteKey = site.key;
    m.vodId = EmbyApi.str(it, 'Id');
    m.name = EmbyApi.str(it, 'Name');
    const isSeries = EmbyApi.str(it, 'Type') === 'Series';
    m.typeName = isSeries ? '电视剧' : '电影';
    m.year = EmbyApi.str(it, 'ProductionYear');
    m.content = EmbyApi.str(it, 'Overview');
    m.pic = EmbyApi.picUrl(site, m.vodId, EmbyApi.primaryTagOf(it));
    const genres = EmbyApi.strList(it, 'Genres');
    if (genres.length > 0) {
      const top: string[] = [];
      for (let i = 0; i < genres.length && i < 3; i++) {
        top.push(genres[i]);
      }
      m.remarks = top.join('·');
    } else if (m.year.length > 0) {
      m.remarks = `${m.year} 年`;
    }
    return m;
  }

  private static hintToMovie(site: Site, h: Record<string, Object>): Movie {
    const m = new Movie();
    m.siteKey = site.key;
    m.vodId = EmbyApi.str(h, 'ItemId');
    m.name = EmbyApi.str(h, 'Name');
    const isSeries = EmbyApi.str(h, 'Type') === 'Series';
    m.typeName = isSeries ? '电视剧' : '电影';
    m.year = EmbyApi.str(h, 'ProductionYear');
    m.remarks = isSeries ? '剧集' : '电影';
    m.pic = EmbyApi.picUrl(site, m.vodId, EmbyApi.primaryTagOf(h));
    return m;
  }

  private static absUrl(site: Site, u: string): string {
    if (u.indexOf('http://') === 0 || u.indexOf('https://') === 0) {
      return u;
    }
    return `${site.api}${u.charAt(0) === '/' ? '' : '/'}${u}`;
  }

  /**
   * 直连播放地址：**必须用服务器下发的 DirectStreamUrl**。
   * 它带着正确的 MediaSourceId（实测与 itemId 不同）、容器扩展名（stream.mkv）与 api_key，
   * 自行拼接会拿不到正确的媒体源。static=true 表示原文件直出（不转码，不占服务器 CPU）。
   */
  private static directUrlOf(site: Site, it: Record<string, Object>): string {
    const srcs = it['MediaSources'];
    if (!Array.isArray(srcs)) {
      return '';
    }
    const arr = srcs as Array<Record<string, Object>>;
    for (let i = 0; i < arr.length; i++) {
      const u = EmbyApi.str(arr[i], 'DirectStreamUrl');
      if (u.length > 0) {
        return EmbyApi.absUrl(site, u);
      }
    }
    return '';
  }

  /** 单集/电影 → 线路（电影若有多个版本，每个版本一条线路） */
  private static movieGroups(site: Site, it: Record<string, Object>): PlayGroup[] {
    const out: PlayGroup[] = [];
    const srcs = it['MediaSources'];
    if (!Array.isArray(srcs)) {
      return out;
    }
    const arr = srcs as Array<Record<string, Object>>;
    for (let i = 0; i < arr.length; i++) {
      const u = EmbyApi.str(arr[i], 'DirectStreamUrl');
      if (u.length === 0) {
        continue;
      }
      const g = new PlayGroup();
      const nm = EmbyApi.str(arr[i], 'Name');
      if (arr.length > 1) {
        g.from = nm.length > 0 ? nm : `版本${i + 1}`;
      } else {
        g.from = 'Emby';
      }
      g.episodes.push(new Episode('正片', EmbyApi.absUrl(site, u)));
      out.push(g);
    }
    return out;
  }

  /** 剧集 → 按季分组（每季一条线路）；集名统一"第N集"（服务器集名过长且可能带分隔符） */
  private static groupEpisodes(site: Site, eps: Array<Record<string, Object>>): PlayGroup[] {
    const seasons: number[] = [];
    const groups: PlayGroup[] = [];
    for (let i = 0; i < eps.length; i++) {
      const it = eps[i];
      const url = EmbyApi.directUrlOf(site, it);
      if (url.length === 0) {
        continue;
      }
      const season = EmbyApi.num(it, 'ParentIndexNumber');
      const epNo = EmbyApi.num(it, 'IndexNumber');
      const label = epNo > 0 ? `第${epNo}集` : EmbyApi.str(it, 'Name');
      // 插入排序式的定位（季数很少，不值得上 sort）
      let idx = -1;
      for (let k = 0; k < seasons.length; k++) {
        if (seasons[k] === season) {
          idx = k;
          break;
        }
      }
      if (idx < 0) {
        let pos = seasons.length;
        for (let k = 0; k < seasons.length; k++) {
          if (seasons[k] > season) {
            pos = k;
            break;
          }
        }
        seasons.splice(pos, 0, season);
        const ng = new PlayGroup();
        groups.splice(pos, 0, ng);
        idx = pos;
      }
      groups[idx].episodes.push(new Episode(label, url));
    }
    for (let i = 0; i < groups.length; i++) {
      const s = seasons[i];
      groups[i].from = s > 0 ? `第${s}季` : 'Emby';
    }
    return groups;
  }

  /** 集名清洗：TVBox 约定用 $ # 作分隔符，名称里必须去掉 */
  private static cleanName(s: string): string {
    return s.replace(/\$/g, '').replace(/#/g, '').replace(/&/g, '').trim();
  }

  /** PlayGroup[] → TVBox 约定串：[playFrom, playUrl] */
  private static playText(groups: PlayGroup[]): string[] {
    const froms: string[] = [];
    const urls: string[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      const parts: string[] = [];
      for (let k = 0; k < g.episodes.length; k++) {
        parts.push(`${EmbyApi.cleanName(g.episodes[k].name)}$${g.episodes[k].url}`);
      }
      froms.push(EmbyApi.cleanName(g.from));
      urls.push(parts.join('#'));
    }
    return [froms.join('$$$'), urls.join('$$$')];
  }
}
