import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import util from '@ohos.util';
import { Site, Movie, RepoEntry, ResumeSpot } from './Models';
import { TvBoxConfig, ConfigParser, ParseRule } from '../api/ConfigParser';
import { MultiRepoParser } from '../api/MultiRepoParser';
import { Http } from '../api/Http';
import { Logger } from '../common/Logger';

const TAG: string = 'AppState';
const PREF_NAME: string = 'tvbox_prefs';
const KEY_CONFIG_LIST: string = 'config_list_v2';
const KEY_ACTIVE_CONFIG: string = 'active_config_id';
const KEY_SITE_KEY: string = 'site_key';
const KEY_HISTORY: string = 'history';
const KEY_FAVORITES: string = 'favorites';
const KEY_APPEARANCE: string = 'appearance';
const KEY_RESUME: string = 'resume_map_v1';
const KEY_DEMOTED: string = 'site_demoted_v1';
/** 站点失败三分类（§3.4）：key → {net:连续网络失败, parse:连续解析失败} */
const KEY_SITE_FAIL: string = 'site_fail_v1';

/** 站点失败记录：net 连续 3 次 → demote；parse 只标记「疑似源站改版」，不 demote */
class SiteFailRec {
  net: number = 0;
  parse: number = 0;
}
/** 最近一次异常退出的诊断信息（JSON，最多保留 3 条；正常退出也记录一条 NORMAL 便于对照） */
const KEY_EXIT_LOG: string = 'exit_log_v1';
/** 未捕获 JS 异常/未处理 Promise 的环形缓冲（最多 20 条） */
const KEY_ERR_LOG: string = 'err_log_v1';

// ★公开仓库不携带任何内置片源：默认配置留空，由用户自行添加订阅地址。
//   本地若放回 rawfile/config.json，仍可用 'builtin://config.json' 指向它（见 loadConfig）。
export const DEFAULT_CONFIG: string = '';

export class ConfigEntry {
  id: string = '';
  name: string = '';
  url: string = '';
  /** 源种类：'tvbox'（默认，TVBox 标准配置 JSON）| 'emby'（Emby 媒体服务器） */
  kind: string = 'tvbox';
  /** kind='emby'：服务器根地址（如 https://host:443）；同时写入 url 以便旧逻辑兼容 */
  host: string = '';
  /** kind='emby'：登录账号 / 密码（仅存本机 prefs；用于 token 失效后重登一次） */
  account: string = '';
  pass: string = '';
  /** kind='emby'：用户 Id（Items 查询作用域，登录时由服务器下发） */
  userId: string = '';
  /** kind='emby'：访问令牌（JWT，服务器下发，约 90 天有效） */
  token: string = '';
  /** kind='emby'：设备 Id（留空 = 按「服务器+账号」自动派生；服务器按设备授权时需填已注册的 Id） */
  deviceId: string = '';
  /** kind='emby'：协议（'https' | 'http'）与端口/路径——仅用于编辑回显，真实地址见 host */
  scheme: string = 'https';
  port: string = '';
  path: string = '';
}

export class HistoryItem {
  movie: Movie = new Movie();
  time: number = 0;
  rating: number = 0; // 收藏/记录时的豆瓣评分快照（0 = 无）
  configId: string = ''; // 所属配置源（收藏/历史按配置源独立存储；旧数据由 migrateScoped 补齐）
}

/** 一次 Application 退出记录（由 launchParam.lastExitReason/lastExitDetailInfo 生成） */
export class ExitRecord {
  reason: number = 0;
  message: string = '';
  subReason: number = -1;
  rss: number = 0;
  pss: number = 0;
  at: number = 0;
}

/** 一条未捕获异常记录 */
export class ErrorRecord {
  at: number = 0;
  message: string = '';
}

export class AppState {
  private static prefs: preferences.Preferences | null = null;
  /**
   * 播放页是否处于沉浸全屏（跨页面/跨前后台共享）。
   * EntryAbility.onForeground 用它判断「回前台该不该恢复系统条」——
   * 无条件恢复会让全屏播放切后台再回来时状态栏冒出来（用户报障）。
   */
  static playerImmersive: boolean = false;
  private static ctx: common.UIAbilityContext | null = null;
  private static config: TvBoxConfig = new TvBoxConfig();
  private static curSiteKey: string = '';
  private static initPromise: Promise<void> | null = null;
  private static pendingRepoList: RepoEntry[] = [];
  private static configVersion: number = 0;
  // 会话级死源名单：请求失败/空数据的源先跳过，重试时能推进到后面的源
  private static deadSites: Set<string> = new Set<string>();

  static init(context: common.UIAbilityContext): Promise<void> {
    // 幂等：EntryAbility 与首页可能并发调用，复用同一次加载
    if (AppState.initPromise !== null) {
      return AppState.initPromise;
    }
    AppState.ctx = context;
    AppState.prefs = preferences.getPreferencesSync(context, { name: PREF_NAME });
    AppState.flushPendingDiagnostics();
    // 一次性迁移：给旧的无归属收藏/历史补上当前配置源标记（幂等，无变化不落盘）。
    // 冷启动优化（2026-10-18）：它会同步 JSON.parse 全量收藏/历史，叠在首帧之前；
    // 改为宏任务延后，不阻塞 Splash/首屏（迁移是幂等的，晚一拍无副作用）。
    setTimeout(() => {
      try {
        AppState.migrateScoped();
      } catch (e) {
        Logger.error(TAG, `migrateScoped deferred: ${(e as Error).message}`);
      }
    }, 0);
    // 多季聚合开关的 AppStorage 种子（聚合首页 @StorageProp 订阅；setOrCreate 不覆盖已有值）
    AppStorage.setOrCreate('aggSeasonOn', AppState.aggSeason());
    AppState.initPromise = AppState.loadConfig().catch((e: Error) => {
      AppState.initPromise = null;
      throw e;
    });
    return AppState.initPromise;
  }

  static get context(): common.UIAbilityContext | null {
    return AppState.ctx;
  }

  static get configInfo(): TvBoxConfig {
    return AppState.config;
  }

  /** 配置里的 parses 规则（type3 `parse:1` 播放地址解析用） */
  static parses(): ParseRule[] {
    return AppState.config.parses;
  }

  /**
   * 配置代次：每次配置整体替换（激活新源/清空）时 +1。
   * 页面缓存该值，发现变化即说明源已切换，需要重载数据。
   */
  static get version(): number {
    return AppState.configVersion;
  }

  private static setConfig(cfg: TvBoxConfig): void {
    AppState.config = cfg;
    AppState.configVersion++;
    AppState.deadSites.clear();
    // 配置代次写入 AppStorage：NavDestination 弹栈返回时 onPageShow 不触发，
    // 首页（Index）靠订阅此值感知"配置源已切换"并重载（与 aggHomeOn 同一套做法）。
    AppStorage.setOrCreate('configEpoch', AppState.configVersion);
  }

  static markSiteDead(key: string): void {
    AppState.deadSites.add(key);
  }

  static isSiteDead(key: string): boolean {
    return AppState.deadSites.has(key);
  }

  static clearDeadSites(): void {
    AppState.deadSites.clear();
  }

  static get sites(): Site[] {
    return AppState.config.sites;
  }

  static get siteIndex(): number {
    for (let i = 0; i < AppState.config.sites.length; i++) {
      if (AppState.config.sites[i].key === AppState.curSiteKey) {
        return i;
      }
    }
    return AppState.config.sites.length > 0 ? 0 : -1;
  }

  static get currentSite(): Site | null {
    const idx = AppState.siteIndex;
    return idx >= 0 ? AppState.config.sites[idx] : null;
  }

  static findSite(key: string): Site | null {
    for (let i = 0; i < AppState.config.sites.length; i++) {
      if (AppState.config.sites[i].key === key) {
        return AppState.config.sites[i];
      }
    }
    return null;
  }

  static get pendingRepos(): RepoEntry[] {
    return AppState.pendingRepoList;
  }

  static clearPendingRepos(): void {
    AppState.pendingRepoList = [];
  }

  // 内置多仓清单（本地可选的 rawfile/repo.json）
  //
  // ★公开仓库不携带任何片源：repo.json 缺席是**正常状态**，这里返回空列表即可，
  //   设置页据此隐藏「从内置源选择」入口（不要抛错、不要弹提示）。
  static async getBuiltinRepo(): Promise<RepoEntry[]> {
    if (AppState.ctx === null) {
      return [];
    }
    try {
      const data = await AppState.ctx.resourceManager.getRawFileContent('repo.json');
      const text = util.TextDecoder.create('utf-8').decodeToString(data);
      return MultiRepoParser.parse(text);
    } catch (err) {
      Logger.info(TAG, 'builtin repo absent (public build)');
      return [];
    }
  }

  // 外观：system / light / dark
  static get appearance(): string {
    return AppState.getString(KEY_APPEARANCE, 'system');
  }

  static setAppearance(mode: string): void {
    AppState.putString(KEY_APPEARANCE, mode);
  }

  static setSite(key: string): void {
    AppState.curSiteKey = key;
    AppState.putString(KEY_SITE_KEY, key);
  }

  // ---------- 配置源管理（用户自建列表） ----------

  static getConfigList(): ConfigEntry[] {
    if (AppState.prefs === null) {
      return [];
    }
    const text = AppState.getString(KEY_CONFIG_LIST, '[]');
    const out: ConfigEntry[] = [];
    try {
      const arr = JSON.parse(text) as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length; i++) {
        const e = new ConfigEntry();
        e.id = `${arr[i]['id'] ?? ''}`;
        e.name = `${arr[i]['name'] ?? ''}`;
        e.url = `${arr[i]['url'] ?? ''}`;
        // Emby 条目（旧条目无 kind → 默认 tvbox，向后兼容）
        e.kind = `${arr[i]['kind'] ?? 'tvbox'}`;
        e.host = `${arr[i]['host'] ?? ''}`;
        e.account = `${arr[i]['account'] ?? ''}`;
        e.pass = `${arr[i]['pass'] ?? ''}`;
        e.userId = `${arr[i]['userId'] ?? ''}`;
        e.token = `${arr[i]['token'] ?? ''}`;
        e.deviceId = `${arr[i]['deviceId'] ?? ''}`;
        e.scheme = `${arr[i]['scheme'] ?? 'https'}`;
        e.port = `${arr[i]['port'] ?? ''}`;
        e.path = `${arr[i]['path'] ?? ''}`;
        if (e.id.length > 0 && e.url.length > 0) {
          out.push(e);
        }
      }
    } catch (err) {
      Logger.error(TAG, `getConfigList: ${(err as Error).message}`);
    }
    return out;
  }

  private static saveConfigList(list: ConfigEntry[]): void {
    AppState.putString(KEY_CONFIG_LIST, JSON.stringify(list));
  }

  static getActiveConfigId(): string {
    return AppState.getString(KEY_ACTIVE_CONFIG, '');
  }

  static getActiveEntry(): ConfigEntry | null {
    const activeId = AppState.getActiveConfigId();
    if (activeId.length === 0) {
      return null;
    }
    const list = AppState.getConfigList();
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === activeId) {
        return list[i];
      }
    }
    return null;
  }

  static addConfigEntry(url: string, name: string): ConfigEntry {
    const e = new ConfigEntry();
    e.id = `cfg_${Date.now()}`;
    e.url = url.trim();
    e.name = name.trim().length > 0 ? name.trim() : AppState.hostOf(e.url);
    const list = AppState.getConfigList();
    list.push(e);
    AppState.saveConfigList(list);
    return e;
  }

  /**
   * Emby 源的稳定 key：由主机名派生（收藏/历史/续播/死源置底都按它归属）。
   * ★不能用配置条目 id——重装或重新添加后 id 会变，会导致收藏/历史丢失归属。
   */
  static embySiteKey(host: string): string {
    let h = host.trim();
    h = h.replace(/^https?:\/\//, '');
    while (h.endsWith('/')) {
      h = h.substring(0, h.length - 1);
    }
    return `emby_${h.replace(/[^A-Za-z0-9.]+/g, '_')}`;
  }

  /**
   * Emby 设备 Id。
   * ★服务器按设备授权（实测新设备会返回 403 `device limit exceeded`，而账号密码完全正确），
   *   所以默认值必须**稳定**：由「服务器 + 账号」派生 → 重装 APP、删了源再加回来，都还是同一个设备，
   *   不会反复占用新设备名额。留空则自动派生；用户在配置里手填则原样使用（用于复用已注册的设备）。
   */
  static embyDeviceId(host: string, account: string, override: string): string {
    const fixed = override.trim();
    if (fixed.length > 0) {
      return fixed;
    }
    const seed = `${AppState.embySiteKey(host)}|${account.trim()}`;
    // djb2 双通道哈希 → 32 位十六进制 → 拼成 UUID 形状（对服务端/网关的格式校验最宽容）
    let h1 = 5381;
    let h2 = 52711;
    for (let i = 0; i < seed.length; i++) {
      const c = seed.charCodeAt(i);
      h1 = (h1 * 33 ^ c) >>> 0;
      h2 = (h2 * 31 + c) >>> 0;
    }
    const parts: number[] = [h1, h2, (h1 ^ h2) >>> 0, (h1 + h2 * 7) >>> 0];
    let hex = '';
    for (let i = 0; i < parts.length; i++) {
      const s = parts[i].toString(16);
      hex += s.length >= 8 ? s : '00000000'.substring(s.length) + s;
    }
    return `${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}`;
  }

  /** 新增一条 Emby 服务器配置（登录校验通过后调用） */
  static addEmbyEntry(host: string, account: string, pass: string, userId: string, token: string,
    serverName: string, displayName: string, deviceId: string, scheme: string, port: string, path: string): ConfigEntry {
    const e = new ConfigEntry();
    e.id = `cfg_${Date.now()}`;
    e.kind = 'emby';
    e.host = host.trim();
    e.url = e.host;
    e.account = account;
    e.pass = pass;
    e.userId = userId;
    e.token = token;
    e.deviceId = deviceId;
    e.scheme = scheme.length > 0 ? scheme : 'https';
    e.port = port;
    e.path = path;
    const fallback = serverName.length > 0 ? serverName : AppState.hostOf(e.host);
    e.name = displayName.trim().length > 0 ? displayName.trim() : fallback;
    const list = AppState.getConfigList();
    list.push(e);
    AppState.saveConfigList(list);
    return e;
  }

  /** 修改一条 Emby 服务器配置（登录校验通过后调用；host 为分项拼好的根地址） */
  static updateEmbyEntry(id: string, host: string, account: string, pass: string, userId: string,
    token: string, deviceId: string, displayName: string, fallbackName: string,
    scheme: string, port: string, path: string): void {
    const list = AppState.getConfigList();
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        const e = list[i];
        e.kind = 'emby';
        e.host = host.trim();
        e.url = e.host;
        e.account = account;
        e.pass = pass;
        e.userId = userId;
        e.token = token;
        e.deviceId = deviceId;
        e.scheme = scheme;
        e.port = port;
        e.path = path;
        e.name = displayName.trim().length > 0 ? displayName.trim() : fallbackName;
        break;
      }
    }
    AppState.saveConfigList(list);
  }

  /** Emby token 失效重登后回写（按源 key 定位条目） */  static saveEmbyToken(siteKey: string, token: string, userId: string): void {
    const list = AppState.getConfigList();
    let changed = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].kind === 'emby' && AppState.embySiteKey(list[i].host) === siteKey) {
        list[i].token = token;
        list[i].userId = userId;
        changed = true;
        break;
      }
    }
    if (changed) {
      AppState.saveConfigList(list);
      Logger.info(TAG, `emby token refreshed: ${siteKey}`);
    }
  }

  static updateConfigEntry(id: string, url: string, name: string): void {
    const list = AppState.getConfigList();
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        list[i].url = url.trim();
        list[i].name = name.trim().length > 0 ? name.trim() : AppState.hostOf(url);
        break;
      }
    }
    AppState.saveConfigList(list);
  }

  static removeConfigEntry(id: string): void {
    const list = AppState.getConfigList();
    const kept: ConfigEntry[] = [];
    for (let i = 0; i < list.length; i++) {
      if (list[i].id !== id) {
        kept.push(list[i]);
      }
    }
    AppState.saveConfigList(kept);
    if (AppState.getActiveConfigId() === id) {
      // 删除的是正在使用的源：清空激活与已加载站点
      AppState.putString(KEY_ACTIVE_CONFIG, '');
      AppState.setConfig(new TvBoxConfig());
      AppState.curSiteKey = '';
    }
  }

  static async activateConfig(id: string): Promise<void> {
    AppState.putString(KEY_ACTIVE_CONFIG, id);
    AppState.curSiteKey = '';
    await AppState.loadConfig();
  }

  private static hostOf(url: string): string {
    const m = url.match(/https?:\/\/([^\/?#]+)/);
    return m !== null && m.length > 1 ? m[1] : '自定义源';
  }

  static async loadConfig(): Promise<void> {
    const entry = AppState.getActiveEntry();
    if (entry === null) {
      // 尚未添加/激活任何配置源：空态，由首页引导去设置
      AppState.setConfig(new TvBoxConfig());
      AppState.curSiteKey = '';
      return;
    }
    const name: string = entry.name;
    // Emby 媒体服务器：不走 ConfigParser（它只认 TVBox 的 sites 结构，见 ConfigParser.ets 类型白名单），
    // 直接合成"只含 1 个源"的配置。token/userId 来自登录，account/pass 仅内存用于 token 失效重登。
    if (entry.kind === 'emby') {
      const host = entry.host.length > 0 ? entry.host : entry.url;
      const site = new Site();
      site.key = AppState.embySiteKey(host);
      site.name = name.length > 0 ? name : `Emby · ${AppState.hostOf(host)}`;
      site.type = 4;
      site.api = host;
      site.searchable = true;
      site.runnable = true;
      site.token = entry.token;
      site.userId = entry.userId;
      site.account = entry.account;
      site.pass = entry.pass;
      // 设备 Id：留空则按「服务器+账号」派生（稳定，重装不占用新设备名额）
      site.deviceId = AppState.embyDeviceId(host, entry.account, entry.deviceId);
      const embyCfg = new TvBoxConfig();
      embyCfg.configName = name;
      embyCfg.sites.push(site);
      AppState.setConfig(embyCfg);
      const savedKey = AppState.getString(KEY_SITE_KEY, '');
      AppState.curSiteKey = savedKey === site.key ? savedKey : site.key;
      Logger.info(TAG, `emby config loaded: ${site.key} (user=${entry.userId.length > 0 ? 'yes' : 'no'})`);
      return;
    }
    let text: string;
    if (entry.url.startsWith('builtin://')) {
      // 内置配置：builtin://<rawfile 文件名>（config.json=R18，merged.json=多仓合并源）
      if (AppState.ctx === null) {
        throw new Error('App not initialized');
      }
      const name = entry.url.substring('builtin://'.length);
      let data: Uint8Array;
      try {
        data = await AppState.ctx.resourceManager.getRawFileContent(name);
      } catch (err) {
        // 公开仓没有内置清单：给出可操作的提示，而不是让调用方看到一串文件异常。
        throw new Error(`安装包里没有内置源「${name}」，请改用订阅地址添加`);
      }
      text = util.TextDecoder.create('utf-8').decodeToString(data);
    } else {
      text = await Http.getText(entry.url);
    }
    // §3.5 加密配置解密储备：明文原样返回；Base64/AES 围栏配置在此解出明文
    text = await ConfigParser.revealConfig(text, entry.url);
    // 多仓结构：解析出仓列表挂起，由设置页引导用户选择子仓
    if (MultiRepoParser.isMultiRepoText(text) && text.indexOf('"sites"') < 0) {
      AppState.pendingRepoList = MultiRepoParser.parse(text);
      if (AppState.pendingRepoList.length > 0) {
        AppState.setConfig(new TvBoxConfig());
        AppState.curSiteKey = '';
        return;
      }
    }
    const parsed = ConfigParser.parse(text, name, entry.url);
    if (parsed.sites.length === 0) {
      throw new Error('配置中没有可用的采集源');
    }
    AppState.setConfig(parsed);
    Logger.info(TAG, `config loaded: ${parsed.sites.length} sites, name=${name}`);
    if (AppState.curSiteKey.length === 0) {
      const saved = AppState.getString(KEY_SITE_KEY, '');
      let valid = false;
      for (let i = 0; i < parsed.sites.length; i++) {
        if (parsed.sites[i].key === saved) {
          valid = true;
          break;
        }
      }
      AppState.curSiteKey = valid ? saved : AppState.firstRunnableKey(parsed.sites);
      Logger.info(TAG, `default site -> ${AppState.curSiteKey}`);
    }
  }

  /** 默认选中第一个本端能跑的源：csp_* 这类 Java 源放在首位时不应直接踩空 */
  private static firstRunnableKey(sites: Site[]): string {
    for (let i = 0; i < sites.length; i++) {
      if (sites[i].runnable) {
        return sites[i].key;
      }
    }
    return sites.length > 0 ? sites[0].key : '';
  }

  /**
   * 写字符串。
   * ★两个优化（2026-10-15 性能专项）：
   *   ① 刷盘合并：原来每次写都 `flush()`（同步落盘，阻塞调用方 = UI 线程）。
   *      续播进度每 5 秒落一次、收藏/历史每次增删都写，频繁同步刷盘不划算。
   *      改为「距上次刷盘 >1s 立即刷；否则起一个定时器延后刷」——
   *      崩溃最多丢 1 秒内的非关键数据（续播丢几秒无感），磁盘写入次数下降一个量级。
   *   ② 解析缓存失效：收藏/历史存的是 JSON 字符串，这里是它们**唯一的写入口**，
   *      在此统一把内存缓存置空，避免漏掉某个写入点导致读到旧数据。
   */
  private static lastFlushAt: number = 0;
  private static flushTimer: number = -1;

  static flushNow(): void {
    if (AppState.prefs === null) {
      return;
    }
    if (AppState.flushTimer >= 0) {
      clearTimeout(AppState.flushTimer);
      AppState.flushTimer = -1;
    }
    try {
      AppState.prefs.flush();
      AppState.lastFlushAt = Date.now();
    } catch (e) {
      Logger.error(TAG, `flush: ${(e as Error).message}`);
    }
  }

  static putString(key: string, value: string): void {
    if (AppState.prefs !== null) {
      AppState.prefs.putSync(key, value);
      // 刷盘合并：1 秒内的连续写入只落一次盘
      const now = Date.now();
      if (now - AppState.lastFlushAt >= 1000) {
        AppState.lastFlushAt = now;
        try {
          AppState.prefs.flush();
        } catch (e) {
          Logger.error(TAG, `flush: ${(e as Error).message}`);
        }
      } else if (AppState.flushTimer < 0) {
        AppState.flushTimer = setTimeout(() => {
          AppState.flushTimer = -1;
          AppState.flushNow();
        }, 1000 - (now - AppState.lastFlushAt));
      }
    }
    // 收藏/历史的解析缓存失效（唯一写入口 → 不会漏）
    if (key === KEY_FAVORITES) {
      AppState.favCache = null;
    } else if (key === KEY_HISTORY) {
      AppState.hisCache = null;
    }
  }

  static resetSiteForConfig(): void {
    AppState.curSiteKey = '';
  }

  static clearUserData(): void {
    AppState.putString(KEY_HISTORY, '[]');
    AppState.putString(KEY_FAVORITES, '[]');
    AppState.putString(KEY_RESUME, '{}');
    AppState.resumeCache = null; // 内存缓存同步失效，否则续播提示仍会命中旧数据
  }

  // 只清当前配置源的收藏（收藏按配置源独立存储，其他配置源原样保留）
  static clearFavorites(): void {
    AppState.putString(KEY_FAVORITES, JSON.stringify(AppState.dropScoped(AppState.getAllItems(KEY_FAVORITES))));
  }

  // 投屏兼容转发（防盗链源经本机代理注入 Referer/UA）
  static castCompat(): boolean {
    return AppState.getString('cast_compat_v1', '0') === '1';
  }

  static setCastCompat(on: boolean): void {
    AppState.putString('cast_compat_v1', on ? '1' : '0');
  }

  // 播放偏好：自动连播（本机播完自动下一集；默认关）
  static autoPlayNext(): boolean {
    return AppState.getString('play_auto_next_v1', '0') === '1';
  }

  static setAutoPlayNext(on: boolean): void {
    AppState.putString('play_auto_next_v1', on ? '1' : '0');
  }

  // 播放偏好：自动续播（记忆进度跳转；默认开，与既有行为一致）
  static autoResume(): boolean {
    return AppState.getString('play_auto_resume_v1', '1') === '1';
  }

  static setAutoResume(on: boolean): void {
    AppState.putString('play_auto_resume_v1', on ? '1' : '0');
  }

  // 简介翻译：非中文简介机翻兜底（豆瓣替换不受此开关影响）
  static introTranslate(): boolean {
    return AppState.getString('intro_translate_v1', '1') === '1';
  }

  static setIntroTranslate(on: boolean): void {
    AppState.putString('intro_translate_v1', on ? '1' : '0');
  }

  // 观看历史开关（关闭后不记录、不展示历史卡片；续播记录是独立数据，不受影响）
  static historyEnabled(): boolean {
    return AppState.getString('history_on_v1', '1') === '1';
  }

  static setHistoryEnabled(on: boolean): void {
    AppState.putString('history_on_v1', on ? '1' : '0');
  }

  // 自动跳过广告（默认开）。开启后：本机播放与投屏都会过滤 m3u8 里被 CDN 插播的广告分片；
  // 代理不可用时退化为「播放到广告区间自动前跳」。关闭则完全直连、零改动。
  static adSkip(): boolean {
    return AppState.getString('ad_skip_v1', '1') === '1';
  }

  static setAdSkip(on: boolean): void {
    AppState.putString('ad_skip_v1', on ? '1' : '0');
  }

  // ===== 聚合首页（大版本迭代）=====

  /** 新版聚合首页开关：关闭回退旧首页（默认关，用户可在设置页开启） */
  static aggHomeEnabled(): boolean {
    return AppState.getString('agg_home_v1', '0') === '1';
  }

  static setAggHomeEnabled(on: boolean): void {
    AppState.putString('agg_home_v1', on ? '1' : '0');
    // ★同步写 AppStorage：首页形态由 Index 的 @StorageProp 订阅，
    // 这样在设置页一改就即时切换，不依赖 Index.onPageShow
    //（onPageShow 是 @Entry 页生命周期，同页内 NavDestination 弹栈返回时不会触发）
    AppStorage.setOrCreate('aggHomeOn', on);
  }

  /** 多季聚合：同一部剧的多季在聚合首页合并为一张卡（默认开；仅聚合首页生效） */
  static aggSeason(): boolean {
    return AppState.getString('agg_season_v1', '1') === '1';
  }

  static setAggSeason(on: boolean): void {
    AppState.putString('agg_season_v1', on ? '1' : '0');
    // 同步 AppStorage：聚合首页用 @StorageProp + @Watch 订阅，开关一改即重算合并
    AppStorage.setOrCreate('aggSeasonOn', on);
  }

  /** 参与聚合的源范围：'all' | 'active'（仅未置底，默认）| 'whitelist' */
  static aggregateScope(): string {
    const v = AppState.getString('agg_scope_v1', 'active');
    return (v === 'all' || v === 'whitelist') ? v : 'active';
  }

  static setAggregateScope(mode: string): void {
    AppState.putString('agg_scope_v1', mode);
  }

  /** 白名单源 key 列表（JSON 字符串数组） */
  static aggregateWhitelist(): string[] {
    const raw = AppState.getString('agg_whitelist_v1', '[]');
    try {
      const arr = JSON.parse(raw) as string[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  static setAggregateWhitelist(keys: string[]): void {
    AppState.putString('agg_whitelist_v1', JSON.stringify(keys));
  }

  /**
   * 计算实际参与聚合的源集合（保证非空，除非一个可运行源都没有）。
   * 前提：runnable（csp_* 这类本端跑不了的源不参与）
   *   all       = 全部 runnable
   *   active    = runnable 且未被置底（默认）
   *   whitelist = 白名单 ∩ runnable
   * 兜底链：白名单为空 / 白名单全不可运行 / active 结果为空 → 退到「仅未置底」→ 再退到「全部 runnable」，
   * 避免首页出现"一个源都不参与"的空屏。
   */
  static aggregateSites(): Site[] {
    const all = AppState.sites;
    const mode = AppState.aggregateScope();
    const out: Site[] = [];
    if (mode === 'all') {
      for (let i = 0; i < all.length; i++) {
        if (all[i].runnable) {
          out.push(all[i]);
        }
      }
    } else if (mode === 'whitelist') {
      const wl = AppState.aggregateWhitelist();
      if (wl.length > 0) {
        for (let i = 0; i < all.length; i++) {
          if (all[i].runnable && wl.indexOf(all[i].key) >= 0) {
            out.push(all[i]);
          }
        }
      }
    }
    if (out.length === 0) {
      for (let i = 0; i < all.length; i++) {
        if (all[i].runnable && !AppState.isSiteDemoted(all[i].key)) {
          out.push(all[i]);
        }
      }
    }
    if (out.length === 0) {
      for (let i = 0; i < all.length; i++) {
        if (all[i].runnable) {
          out.push(all[i]);
        }
      }
    }
    return out;
  }

  // 上次投屏设备（name\tip 一行文本）
  static lastCastDevice(): string {
    return AppState.getString('cast_last_v1', '');
  }

  static setLastCastDevice(name: string, ip: string): void {
    AppState.putString('cast_last_v1', `${name}\t${ip}`);
  }

  // 只清当前配置源的观看记录（其他配置源原样保留；续播数据独立存储，由 clearResume 单独处理）
  static clearHistory(): void {
    AppState.putString(KEY_HISTORY, JSON.stringify(AppState.dropScoped(AppState.getAllItems(KEY_HISTORY))));
  }

  // 缓存裁剪：同前缀条目（JSON 含 _t 时间戳）超过 max 时删最旧
  static trimCache(prefix: string, max: number): void {
    if (AppState.prefs === null) {
      return;
    }
    try {
      const all = AppState.prefs.getAllSync() as Record<string, Object>;
      const keys = Object.keys(all);
      const hits: string[] = [];
      const times: number[] = [];
      for (let i = 0; i < keys.length; i++) {
        if (!keys[i].startsWith(prefix)) {
          continue;
        }
        try {
          const o = JSON.parse(`${all[keys[i]]}`) as Record<string, Object>;
          hits.push(keys[i]);
          times.push(typeof o['_t'] === 'number' ? o['_t'] as number : 0);
        } catch (e) {
          hits.push(keys[i]);
          times.push(0);
        }
      }
      if (hits.length <= max) {
        return;
      }
      // 选择排序式删除最旧（条目量级 10^2，无需复杂排序）
      for (let n = 0; n < hits.length - max; n++) {
        let minIdx = -1;
        for (let i = 0; i < hits.length; i++) {
          if (hits[i].length > 0 && (minIdx < 0 || times[i] < times[minIdx])) {
            minIdx = i;
          }
        }
        if (minIdx < 0) {
          break;
        }
        AppState.prefs.deleteSync(hits[minIdx]);
        hits[minIdx] = '';
      }
      AppState.prefs.flush();
    } catch (e) {
      Logger.info(TAG, `trimCache: ${(e as Error).message}`);
    }
  }

  // 删除指定前缀下、内容包含 marker 的所有键（一次性迁移用：作废历史误判的否定缓存）
  static purgeCacheIf(prefix: string, marker: string): number {
    if (AppState.prefs === null) {
      return 0;
    }
    let removed = 0;
    try {
      const all = AppState.prefs.getAllSync() as Record<string, Object>;
      const keys = Object.keys(all);
      for (let i = 0; i < keys.length; i++) {
        if (!keys[i].startsWith(prefix)) {
          continue;
        }
        if (`${all[keys[i]]}`.indexOf(marker) < 0) {
          continue;
        }
        AppState.prefs.deleteSync(keys[i]);
        removed++;
      }
      if (removed > 0) {
        AppState.prefs.flush();
      }
    } catch (e) {
      Logger.info(TAG, `purgeCacheIf: ${(e as Error).message}`);
    }
    return removed;
  }

  /**
   * 清空全部**数据缓存**（设置 → 记录与数据 → 清空缓存，2026-11-13 第五十七批）。
   *
   * 背景：此前该入口只清海报图片，豆瓣/评分/百科等旧缓存仍在，
   * 开发时容易「改了算法却看到旧结果」。这里统一清掉所有 `前缀|xxx`
   * 形式的持久化缓存 + 源健康状态；**不动**用户数据（收藏/历史/续播/设置/凭据/诊断日志）。
   * 清单与各 API 的 CACHE_PREFIX 保持同步，新增缓存时务必加到这里。
   * @returns 删除的键数量
   */
  static clearDataCaches(): number {
    if (AppState.prefs === null) {
      return 0;
    }
    const prefixes: string[] = [
      'douban_v4|',        // DoubanApi：豆瓣信息/评分/简介
      'ratings_v4|',       // RatingsApi：多评分渠道结果
      'baike_v2|',         // BaikeApi：百科兜底
      'trans_v1|',         // TranslateApi：机翻缓存
      'emby_v1|',          // EmbyApi：媒体服务器浏览
      'cover_v1|',         // CoverApi：封面命中记录
      'cms_v1|',           // CmsCache：CMS 接口响应
      'imgbox_v1|',        // 图片实测尺寸 LRU
      'covern_tvmaze_v1|', // TvmazeApi：封面否定缓存
      'title_meta_v1|',    // TitleMeta：片名→IMDb ID/外文名 学习缓存（清理后重新学习）
      'qos_v3|'            // QualityProbe：换源分辨率/集数探测结果
    ];
    // 源健康状态（失败/降权）：下次请求自动重建，清掉可解除误判
    const exactKeys: string[] = ['site_fail_v1', 'site_demoted_v1'];
    let removed = 0;
    try {
      const all = AppState.prefs.getAllSync() as Record<string, Object>;
      const keys = Object.keys(all);
      for (let i = 0; i < keys.length; i++) {
        let hit = false;
        for (let p = 0; p < prefixes.length; p++) {
          if (keys[i].startsWith(prefixes[p])) {
            hit = true;
            break;
          }
        }
        if (!hit) {
          for (let e = 0; e < exactKeys.length; e++) {
            if (keys[i] === exactKeys[e]) {
              hit = true;
              break;
            }
          }
        }
        if (!hit) {
          continue;
        }
        try {
          AppState.prefs.deleteSync(keys[i]);
          removed++;
        } catch (err) {
          // 单键删除失败不影响其余
        }
      }
      if (removed > 0) {
        AppState.prefs.flush();
      }
      Logger.info(TAG, `clearDataCaches: removed ${removed}`);
    } catch (e) {
      Logger.info(TAG, `clearDataCaches fail: ${(e as Error).message}`);
    }
    return removed;
  }

  // 清空续播位置（观看记录的一部分，数据管理单独清空时随记录一起走）
  static clearResume(): void {
    AppState.putString(KEY_RESUME, '{}');    AppState.resumeCache = null;
  }

  // 恢复默认：清空所有持久化数据与内存状态
  static resetAll(): void {
    if (AppState.prefs !== null) {
      AppState.prefs.clearSync();
      AppState.prefs.flush();
    }
    AppState.setConfig(new TvBoxConfig());
    AppState.curSiteKey = '';
    AppState.pendingRepoList = [];
    AppState.demotedCache = null;
    AppState.resumeCache = null;
    Logger.info(TAG, 'resetAll done');
  }

  // ---------- 检测失败源置底（持久化，key=site.key） ----------
  private static demotedCache: Set<string> | null = null;

  private static demotedSet(): Set<string> {
    if (AppState.demotedCache === null) {
      const set = new Set<string>();
      try {
        const arr = JSON.parse(AppState.getString(KEY_DEMOTED, '[]')) as string[];
        for (let i = 0; i < arr.length; i++) {
          set.add(arr[i]);
        }
      } catch (err) {
        // 损坏则重置
      }
      AppState.demotedCache = set;
    }
    return AppState.demotedCache;
  }

  private static persistDemoted(): void {
    const arr: string[] = [];
    AppState.demotedSet().forEach((k: string) => {
      arr.push(k);
    });
    AppState.putString(KEY_DEMOTED, JSON.stringify(arr));
  }

  static isSiteDemoted(key: string): boolean {
    return AppState.demotedSet().has(key);
  }

  static demoteSite(key: string): void {
    const set = AppState.demotedSet();
    if (set.has(key)) {
      return;
    }
    if (set.size > 400) {
      set.clear(); // 异常膨胀时重置
    }
    set.add(key);
    Logger.info(TAG, `demoteSite ${key} (size=${set.size})`);
    try {
      AppState.persistDemoted();
    } catch (e) {
      Logger.error(TAG, `persistDemoted failed: ${(e as Error).message}`);
    }
  }

  static undemoteSite(key: string): void {
    const set = AppState.demotedSet();
    if (set.has(key)) {
      set.delete(key);
      AppState.persistDemoted();
    }
  }

  // ---------- §3.4 失败三分类：net_fail（超时/连接失败）与 parse_fail（结构异常）分流 ----------
  // 直链失败不计入站点级（LinkCheck/播放失败是内容侧问题，不代表源站挂了）。
  // net 连续 3 次 → demote（沿用置底机制）；parse 只标记「疑似源站改版」，在片源列表可见并可一键重检。

  private static siteFailCache: Record<string, SiteFailRec> | null = null;
  private static readonly SITE_NET_FAIL_DEMOTE: number = 3;
  private static readonly SITE_PARSE_SUSPECT: number = 2;

  private static siteFailMap(): Record<string, SiteFailRec> {
    if (AppState.siteFailCache === null) {
      try {
        AppState.siteFailCache = JSON.parse(AppState.getString(KEY_SITE_FAIL, '{}')) as Record<string, SiteFailRec>;
      } catch (err) {
        AppState.siteFailCache = {};
      }
    }
    return AppState.siteFailCache;
  }

  private static persistSiteFail(): void {
    AppState.putString(KEY_SITE_FAIL, JSON.stringify(AppState.siteFailMap()));
  }

  private static siteFailRec(key: string): SiteFailRec {
    const map = AppState.siteFailMap();
    let rec = map[key];
    if (rec === undefined || rec === null || typeof rec !== 'object') {
      rec = new SiteFailRec();
      map[key] = rec;
    }
    return rec;
  }

  /** 网络/连接层失败：连续 SITE_NET_FAIL_DEMOTE 次后 demote（瞬时抖动不沉底） */
  static recordSiteNetFail(key: string): void {
    const rec = AppState.siteFailRec(key);
    rec.net++;
    rec.parse = 0;
    if (rec.net >= AppState.SITE_NET_FAIL_DEMOTE && !AppState.isSiteDemoted(key)) {
      Logger.info(TAG, `site ${key}: net fail x${rec.net} -> demote`);
      AppState.demoteSite(key);
    }
    AppState.persistSiteFail();
  }

  /** 结构异常（HTTP 200 但解析失败/无数据）：不 demote，连续 2 次标记「疑似源站改版」 */
  static recordSiteParseFail(key: string): void {
    const rec = AppState.siteFailRec(key);
    rec.parse++;
    rec.net = 0;
    if (rec.parse === AppState.SITE_PARSE_SUSPECT) {
      Logger.info(TAG, `site ${key}: parse fail x${rec.parse} -> suspect`);
    }
    AppState.persistSiteFail();
  }

  /** 成功：清零两类计数（仅在有残留时落盘，避免高频写） */
  static recordSiteOk(key: string): void {
    const rec = AppState.siteFailRec(key);
    if (rec.net > 0 || rec.parse > 0) {
      rec.net = 0;
      rec.parse = 0;
      AppState.persistSiteFail();
    }
  }

  static siteParseSuspect(key: string): boolean {
    const rec = AppState.siteFailMap()[key];
    return rec !== undefined && rec !== null && rec.parse >= AppState.SITE_PARSE_SUSPECT;
  }

  /** 一键重检：计数清零 + 取消置底，下一次探测/访问按全新状态判定 */
  static recheckSite(key: string): void {
    const rec = AppState.siteFailRec(key);
    rec.net = 0;
    rec.parse = 0;
    AppState.persistSiteFail();
    AppState.undemoteSite(key);
  }

  // ---------- §2.1 播放失败自动换源（默认开） ----------

  static playAutoSource(): boolean {
    return AppState.getString('play_auto_source_v1', '1') === '1';
  }

  static setPlayAutoSource(on: boolean): void {
    AppState.putString('play_auto_source_v1', on ? '1' : '0');
  }

  // ---------- 多评分渠道：Trakt 官方 API 的 client_id（可选；空 = 不请求、不显示 Trakt 分数） ----------
  // 其余渠道（豆瓣 / IMDb / 烂番茄两项）均为直连公开数据，无需凭据。

  static traktClientId(): string {
    return AppState.getString('ratings_trakt_client_v1', '');
  }

  static setTraktClientId(id: string): void {
    AppState.putString('ratings_trakt_client_v1', id.trim());
  }

  // ---------- 记忆续播：key = siteKey_vodId_集下标，value = { p: 已播毫秒, d: 总时长, t: 时间戳 } ----------
  // 解析结果静态缓存：Detail 续播提示会按集数多次查询，避免每集都 JSON.parse 整个映射
  private static resumeCache: Record<string, Record<string, Object>> | null = null;

  private static resumeMap(): Record<string, Record<string, Object>> {
    if (AppState.resumeCache === null) {
      try {
        AppState.resumeCache = JSON.parse(AppState.getString(KEY_RESUME, '{}')) as Record<string, Record<string, Object>>;
      } catch (err) {
        AppState.resumeCache = {};
      }
    }
    return AppState.resumeCache;
  }

  static getResume(key: string): number {
    const map = AppState.resumeMap();
    const e = map[key];
    if (e && typeof e['p'] === 'number') {
      return e['p'] as number;
    }
    return 0;
  }

  // 某影片最近一次观看的续播信息（跨集扫描取时间戳最新）；无记录返回 null
  static getLatestResume(siteKey: string, vodId: string): ResumeSpot | null {
    const prefix = `${siteKey}_${vodId}_`;
    const map = AppState.resumeMap();
    const keys = Object.keys(map);
    let best: ResumeSpot | null = null;
    for (let i = 0; i < keys.length; i++) {
      if (!keys[i].startsWith(prefix)) {
        continue;
      }
      const e = map[keys[i]];
      if (!e || typeof e['p'] !== 'number') {
        continue;
      }
      const t = typeof e['t'] === 'number' ? e['t'] as number : 0;
      if (best !== null && t <= best.time) {
        continue;
      }
      const ep = Number(keys[i].substring(prefix.length));
      const spot = new ResumeSpot();
      spot.episodeIndex = Number.isFinite(ep) ? ep : 0;
      spot.positionMs = e['p'] as number;
      spot.durationMs = typeof e['d'] === 'number' ? e['d'] as number : 0;
      spot.time = t;
      best = spot;
    }
    return best;
  }

  /**
   * 落盘续播点。
   *
   * @param force 用户**主动拖动进度**时传 true：跳过「开头 5 秒不记」的守卫。
   *   原守卫会把「从 9:30 拖回 0:00」的 save(0) 直接拦掉，旧记录（9:30）留着不覆盖，
   *   下次播放仍旧从 9:30 开始（用户实测报障）。
   *   「临片尾不记」守卫对 force 依然生效——拖到片尾不该留下续播点。
   */
  static setResume(key: string, positionMs: number, durationMs: number, force: boolean = false): void {
    const nearEnd: boolean = durationMs > 0 && positionMs > durationMs - 10000;
    if (nearEnd || (!force && positionMs < 5000)) {
      return;
    }
    const map = AppState.resumeMap();
    const entry: Record<string, Object> = { 'p': Math.max(positionMs, 0), 'd': durationMs, 't': Date.now() };
    map[key] = entry;
    // 只保留最近 200 条
    const keys = Object.keys(map);
    if (keys.length > 200) {
      keys.sort((a: string, b: string) => {
        const ta = map[a] && typeof map[a]['t'] === 'number' ? map[a]['t'] as number : 0;
        const tb = map[b] && typeof map[b]['t'] === 'number' ? map[b]['t'] as number : 0;
        return ta - tb;
      });
      const keep: Record<string, Record<string, Object>> = {};
      for (let i = keys.length - 200; i < keys.length; i++) {
        keep[keys[i]] = map[keys[i]];
      }
      AppState.resumeCache = keep;
    }
    AppState.putString(KEY_RESUME, JSON.stringify(AppState.resumeMap()));
  }

  /**
   * 收藏/历史的**解析结果缓存**（内存）。
   * prefs 里存的是 JSON 字符串，而读取路径（"我的"页计数、详情页星标、列表页）
   * 会被反复调用——每次都 JSON.parse 一整份数组（30 条 × 数百字节）是纯浪费。
   * 写入统一在 putString 里失效，不存在"漏失效导致读旧数据"的可能。
   * ★所有调用方都"新建数组再返回/再写"，不会原地改动缓存内容。
   */
  private static favCache: HistoryItem[] | null = null;
  private static hisCache: HistoryItem[] | null = null;
  // 诊断信息可能早于 init（EntryAbility.onCreate 先读 launchParam，再异步 init）：
  // prefs 未就绪时先挂起，init 完成后统一落库，避免“首次异常退出记录丢失”。
  private static pendingExit: ExitRecord | null = null;
  private static pendingErrors: ErrorRecord[] = [];

  // ===== 诊断：上次退出原因 / 最近异常 =====

  /** 记录一次 Application 退出（最近 3 条，最新在前；单条 message 截断 1KB） */
  static recordExit(rec: ExitRecord): void {
    if (AppState.prefs === null) {
      AppState.pendingExit = rec;
      return;
    }
    try {
      const list: ExitRecord[] = AppState.readExitLog();
      rec.message = rec.message.length > 1024 ? rec.message.substring(0, 1024) : rec.message;
      list.unshift(rec);
      while (list.length > 3) {
        list.pop();
      }
      AppState.putString(KEY_EXIT_LOG, JSON.stringify(list));
    } catch (e) {
      Logger.error(TAG, `recordExit: ${(e as Error).message}`);
    }
  }

  /** 读取退出记录（最新在前）；无记录返回空数组 */
  static readExitLog(): ExitRecord[] {
    const out: ExitRecord[] = [];
    try {
      const text = AppState.getString(KEY_EXIT_LOG, '[]');
      const arr = JSON.parse(text) as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length; i++) {
        const r = new ExitRecord();
        r.reason = Number(arr[i]['reason'] ?? 0);
        r.message = `${arr[i]['message'] ?? ''}`;
        r.subReason = Number(arr[i]['subReason'] ?? -1);
        r.rss = Number(arr[i]['rss'] ?? 0);
        r.pss = Number(arr[i]['pss'] ?? 0);
        r.at = Number(arr[i]['at'] ?? 0);
        // 兼容旧版本写入的 UPGRADE/NORMAL 记录（新版本已不再写；读到就过滤，避免诊断页长期占位）
        if (r.reason === 2 || r.reason === 8) {
          continue;
        }
        out.push(r);
      }
    } catch (e) {
      Logger.error(TAG, `readExitLog: ${(e as Error).message}`);
    }
    return out;
  }

  /** 记录一条未捕获异常（环形缓冲，最多 20 条；单条截断 2KB） */
  static recordError(message: string): void {
    if (AppState.prefs === null) {
      const pending = new ErrorRecord();
      pending.at = Date.now();
      pending.message = message.length > 2048 ? message.substring(0, 2048) : message;
      AppState.pendingErrors.unshift(pending);
      while (AppState.pendingErrors.length > 20) {
        AppState.pendingErrors.pop();
      }
      return;
    }
    try {
      const list: ErrorRecord[] = AppState.readErrorLog();
      const r = new ErrorRecord();
      r.at = Date.now();
      r.message = message.length > 2048 ? message.substring(0, 2048) : message;
      list.unshift(r);
      while (list.length > 20) {
        list.pop();
      }
      AppState.putString(KEY_ERR_LOG, JSON.stringify(list));
    } catch (e) {
      Logger.error(TAG, `recordError: ${(e as Error).message}`);
    }
  }

  /** 读取最近异常（最新在前） */
  static readErrorLog(): ErrorRecord[] {
    const out: ErrorRecord[] = [];
    try {
      const text = AppState.getString(KEY_ERR_LOG, '[]');
      const arr = JSON.parse(text) as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length; i++) {
        const r = new ErrorRecord();
        r.at = Number(arr[i]['at'] ?? 0);
        r.message = `${arr[i]['message'] ?? ''}`;
        out.push(r);
      }
    } catch (e) {
      Logger.error(TAG, `readErrorLog: ${(e as Error).message}`);
    }
    return out;
  }

  /** init 完成后把启动早期挂起的诊断落库（幂等） */
  private static flushPendingDiagnostics(): void {
    if (AppState.pendingExit !== null) {
      const rec = AppState.pendingExit;
      AppState.pendingExit = null;
      AppState.recordExit(rec);
    }
    if (AppState.pendingErrors.length > 0) {
      const list = AppState.pendingErrors;
      AppState.pendingErrors = [];
      // 倒序回放，保证 pendingErrors 的“最新在前”语义不变
      for (let i = list.length - 1; i >= 0; i--) {
        AppState.recordError(list[i].message);
      }
    }
  }

  static clearDiagnostics(): void {
    AppState.putString(KEY_EXIT_LOG, '[]');
    AppState.putString(KEY_ERR_LOG, '[]');
  }

  static getString(key: string, dft: string): string {
    if (AppState.prefs === null) {
      return dft;
    }
    return AppState.prefs.getSync(key, dft) as string;
  }

  // ===== 收藏 / 观看历史（按配置源独立存储） =====
  // 每条记录带 configId；读取只返回当前配置源的条目，写入只动当前配置源的条目。
  // 切换配置源后两个列表随之切换（不再跨源聚合展示）。

  /** 全量条目（含其他配置源）：仅存储层内部读写使用，勿用于展示 */
  private static getAllItems(key: string): HistoryItem[] {
    const cached: HistoryItem[] | null = key === KEY_FAVORITES ? AppState.favCache
      : (key === KEY_HISTORY ? AppState.hisCache : null);
    if (cached !== null) {
      return cached;
    }
    const parsed: HistoryItem[] = AppState.parseItems(AppState.getString(key, '[]'));
    if (key === KEY_FAVORITES) {
      AppState.favCache = parsed;
    } else if (key === KEY_HISTORY) {
      AppState.hisCache = parsed;
    }
    return parsed;
  }

  /** 当前配置源的条目（展示层统一入口） */
  private static scopedItems(key: string): HistoryItem[] {
    const cid = AppState.getActiveConfigId();
    const all = AppState.getAllItems(key);
    const out: HistoryItem[] = [];
    for (let i = 0; i < all.length; i++) {
      if (all[i].configId === cid) {
        out.push(all[i]);
      }
    }
    return out;
  }

  /**
   * 写入当前配置源：同配置内按 siteKey+vodId 去重后置顶；
   * 每个配置源各保留 cap 条（其他配置源的条目与计数不受影响）。
   */
  private static upsertScoped(raw: HistoryItem[], m: Movie, rating: number, cap: number): HistoryItem[] {
    const cid = AppState.getActiveConfigId();
    const kept: HistoryItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      const it = raw[i];
      if (it.configId === cid && it.movie.siteKey === m.siteKey && it.movie.vodId === m.vodId) {
        continue;
      }
      kept.push(it);
    }
    const item = new HistoryItem();
    item.movie = m;
    item.time = Date.now();
    item.rating = rating;
    item.configId = cid;
    kept.unshift(item);
    const out: HistoryItem[] = [];
    const cnt = new Map<string, number>();
    for (let i = 0; i < kept.length; i++) {
      const it = kept[i];
      const prev = cnt.get(it.configId);
      const n = prev === undefined ? 0 : prev;
      if (n >= cap) {
        continue;
      }
      cnt.set(it.configId, n + 1);
      out.push(it);
    }
    return out;
  }

  /** 从全量列表移除「当前配置源」下匹配 siteKey+vodId 的条目 */
  private static removeScoped(raw: HistoryItem[], siteKey: string, vodId: string): HistoryItem[] {
    const cid = AppState.getActiveConfigId();
    const kept: HistoryItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      const it = raw[i];
      if (it.configId === cid && it.movie.siteKey === siteKey && it.movie.vodId === vodId) {
        continue;
      }
      kept.push(it);
    }
    return kept;
  }

  /** 从全量列表移除「当前配置源」的全部条目（清空用） */
  private static dropScoped(raw: HistoryItem[]): HistoryItem[] {
    const cid = AppState.getActiveConfigId();
    const kept: HistoryItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      if (raw[i].configId !== cid) {
        kept.push(raw[i]);
      }
    }
    return kept;
  }

  /** 一次性迁移：旧数据无 configId → 归属当前配置源（幂等；有变化才落盘） */
  private static migrateScoped(): void {
    const cid = AppState.getActiveConfigId();
    if (cid.length === 0) {
      return;
    }
    AppState.migrateKey(KEY_FAVORITES, cid);
    AppState.migrateKey(KEY_HISTORY, cid);
  }

  private static migrateKey(key: string, cid: string): void {
    const raw = AppState.getAllItems(key);
    let changed = false;
    for (let i = 0; i < raw.length; i++) {
      if (raw[i].configId.length === 0) {
        raw[i].configId = cid;
        changed = true;
      }
    }
    if (changed) {
      AppState.putString(key, JSON.stringify(raw));
    }
  }

  static getHistory(): HistoryItem[] {
    return AppState.scopedItems(KEY_HISTORY);
  }

  static addHistory(m: Movie): void {
    if (!AppState.historyEnabled()) {
      return; // 历史关闭：不记录
    }
    AppState.putString(KEY_HISTORY,
      JSON.stringify(AppState.upsertScoped(AppState.getAllItems(KEY_HISTORY), m, 0, 30)));
  }

  // 单条删除（收藏/历史长按删除用）：只删当前配置源下的条目
  static removeFavoriteItem(siteKey: string, vodId: string): void {
    AppState.putString(KEY_FAVORITES,
      JSON.stringify(AppState.removeScoped(AppState.getAllItems(KEY_FAVORITES), siteKey, vodId)));
  }

  static removeHistoryItem(siteKey: string, vodId: string): void {
    AppState.putString(KEY_HISTORY,
      JSON.stringify(AppState.removeScoped(AppState.getAllItems(KEY_HISTORY), siteKey, vodId)));
  }

  static getFavorites(): HistoryItem[] {
    return AppState.scopedItems(KEY_FAVORITES);
  }

  /**
   * 图片实测尺寸缓存（`imgbox_v1|<url>` → "宽x高"，LRU 200）。
   * 用途：首屏"完整呈现"需要**图片像素尺寸**才能算精确盒子——落盘后同一张图第二次出现
   * （切分类返回、冷启动、换轮播）**首帧就是精确盒子**，不再有 Contain→精确盒子的跳变。
   */
  static putImageBox(url: string, w: number, h: number): void {
    if (url.length === 0 || w <= 0 || h <= 0) {
      return;
    }
    try {
      AppState.putString(`imgbox_v1|${url}`, `${w}x${h}`);
      AppState.trimCache('imgbox_v1|', 200);
    } catch (e) {
      // 静默：尺寸缓存只是优化，失败不影响功能
    }
  }

  static getImageBox(url: string): string {
    if (url.length === 0) {
      return '';
    }
    return AppState.getString(`imgbox_v1|${url}`, '');
  }

  static isFavorite(m: Movie): boolean {
    const cid = AppState.getActiveConfigId();
    const list = AppState.getAllItems(KEY_FAVORITES);
    for (let i = 0; i < list.length; i++) {
      if (list[i].configId === cid
        && list[i].movie.siteKey === m.siteKey && list[i].movie.vodId === m.vodId) {
        return true;
      }
    }
    return false;
  }

  static toggleFavorite(m: Movie, rating: number = 0): boolean {
    const cid = AppState.getActiveConfigId();
    const raw = AppState.getAllItems(KEY_FAVORITES);
    let exists = false;
    const kept: HistoryItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      const it = raw[i];
      if (it.configId === cid && it.movie.siteKey === m.siteKey && it.movie.vodId === m.vodId) {
        exists = true;
        continue;
      }
      kept.push(it);
    }
    if (!exists) {
      const item = new HistoryItem();
      item.movie = m;
      item.time = Date.now();
      item.rating = rating; // 豆瓣评分快照（收藏时刻）
      item.configId = cid;
      kept.unshift(item);
    }
    AppState.putString(KEY_FAVORITES, JSON.stringify(kept));
    return !exists;
  }

  private static parseItems(text: string): HistoryItem[] {
    const out: HistoryItem[] = [];
    let arr: Array<Record<string, Object>> = [];
    try {
      arr = JSON.parse(text) as Array<Record<string, Object>>;
    } catch (e) {
      Logger.error(TAG, `parseItems: ${(e as Error).message}`);
      return out;
    }
    // 逐条容错：单条损坏不丢后续有效条目
    for (let i = 0; i < arr.length; i++) {
      try {
        const o = arr[i];
        const mRaw = o['movie'] as Record<string, Object>;
        if (mRaw === null || mRaw === undefined) {
          continue;
        }
        const item = new HistoryItem();
        item.movie = AppState.parseMovie(mRaw);
        item.time = typeof o['time'] === 'number' ? (o['time'] as number) : 0;
        const cfg = o['configId'];
        item.configId = typeof cfg === 'string' ? cfg : '';
        if (item.movie.vodId.length > 0) {
          out.push(item);
        }
      } catch (e) {
        Logger.error(TAG, `parseItems[${i}]: ${(e as Error).message}`);
      }
    }
    return out;
  }

  private static parseMovie(o: Record<string, Object>): Movie {
    const m = new Movie();
    m.vodId = ConfigParser.str(o, 'vodId');
    m.name = ConfigParser.str(o, 'name');
    m.pic = ConfigParser.str(o, 'pic');
    m.remarks = ConfigParser.str(o, 'remarks');
    m.year = ConfigParser.str(o, 'year');
    m.area = ConfigParser.str(o, 'area');
    m.typeName = ConfigParser.str(o, 'typeName');
    m.typeId = ConfigParser.str(o, 'typeId');
    m.actor = ConfigParser.str(o, 'actor');
    m.director = ConfigParser.str(o, 'director');
    m.content = ConfigParser.str(o, 'content');
    m.playFrom = ConfigParser.str(o, 'playFrom');
    m.playUrl = ConfigParser.str(o, 'playUrl');
    m.siteKey = ConfigParser.str(o, 'siteKey');
    return m;
  }
}
