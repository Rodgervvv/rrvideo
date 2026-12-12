import { Site } from '../model/Models';
import { JsonFix } from './JsonFix';
import util from '@ohos.util';
import cryptoFramework from '@ohos.security.cryptoFramework';
import { Logger } from '../common/Logger';

const TAG: string = 'ConfigParser';

export class TvBoxConfig {
  sites: Site[] = [];
  parses: ParseRule[] = [];
  configName: string = '';
}

/** TVBox `parses` 规则：type 1 = JSON 解析接口（`url + vodId` → `{parse,url}`） */
export class ParseRule {
  name: string = '';
  type: number = 0;
  url: string = '';
}

export class ConfigParser {
  /**
   * 解析顶层 spider 字段：`<url>[;md5;<hash>]`，相对路径按配置源地址解析。
   * 该地址是 type3 源里 `./dr/...`、`./cat/...` 之类相对路径的基准。
   */
  static resolveSpider(raw: string, baseUrl: string): string {
    let s = raw.trim();
    if (s.length === 0) {
      return '';
    }
    const md5At = s.indexOf(';md5;');
    if (md5At >= 0) {
      s = s.substring(0, md5At);
    }
    // 有些配置用 ; 分隔多个地址，取第一个
    const semi = s.indexOf(';');
    if (semi > 0 && s.indexOf('://') > semi) {
      s = s.substring(0, semi);
    }
    return ConfigParser.resolveApi(s, baseUrl);
  }

  static str(o: Record<string, Object>, k: string, d: string = ''): string {
    const v = o[k];
    if (v === undefined || v === null) {
      return d;
    }
    if (typeof v === 'string') {
      return v as string;
    }
    if (typeof v === 'number') {
      return (v as number).toString();
    }
    return d;
  }

  static num(o: Record<string, Object>, k: string, d: number = 0): number {
    const v = o[k];
    if (typeof v === 'number') {
      return v as number;
    }
    if (typeof v === 'string') {
      const n = parseInt(v as string);
      return isNaN(n) ? d : n;
    }
    return d;
  }

  // 相对 api 地址解析（部分配置用 ./api.php 或 /inc/api.php）
  /**
   * type3 源解析。
   *
   * TVBox 的 type3 实际有两种：
   *  a) `api` 是 JS 文件地址（绝对或相对）→ 纯 JS 蜘蛛，本客户端可运行；
   *  b) `api` 是 `csp_XXX` 类名 → 由 spider JAR 里的 Java 类实现（dex + .so 壳），
   *     需要 Dalvik 虚拟机，本客户端无法运行，保留条目但标记为不可用并在界面上说明。
   * 相对路径以 spider 包（无则配置源）地址为基准——Ray 的 `./cat/x.js`、心魔的
   * `./dr/lib/drpy2.min.js` 都是这个规则。
   */
  private static buildJsSite(o: Record<string, Object>, idx: number, rawApi: string, base: string): Site | null {
    const site = new Site();
    site.key = ConfigParser.str(o, 'key', `site_${idx}`);
    site.name = ConfigParser.str(o, 'name', site.key);
    site.type = 3;
    site.base = base;
    site.searchable = ConfigParser.num(o, 'searchable', 1) === 1;
    site.api = rawApi;

    const rawExt = ConfigParser.str(o, 'ext').trim();
    site.ext = rawExt.length > 0 ? ConfigParser.resolveApi(rawExt, base) : '';

    const isJsApi = rawApi.indexOf('.js') >= 0 && rawApi.indexOf(' ') < 0;
    if (!isJsApi) {
      site.runnable = false;
      site.unsupported = rawApi.startsWith('csp_')
        ? '该源由 Java 类实现（spider JAR），本客户端仅支持 JS 类源'
        : '无法识别的源类型';
      return site;
    }
    site.driver = ConfigParser.resolveApi(rawApi, base);
    if (site.driver.indexOf('://') < 0) {
      site.runnable = false;
      site.unsupported = '驱动地址无法解析';
    }
    site.timeoutMs = ConfigParser.num(o, 'timeout', 0);
    site.ua = ConfigParser.str(o, 'ua', '');
    return site;
  }

  /**
   * §3.5 加密配置解密储备：生态里存在三类配置——明文 JSON（绝大多数）、
   * Base64 整体编码、AES 加密（内容带 `-----` 围栏，key 在配置 URL 的 `key=` 参数）。
   * 在配置下载完成后、parse() 之前调用（parse 保持同步不受影响）。
   * ★解不开的加密配置就地报错（文案带原因），不静默吞掉。
   */
  static async revealConfig(text: string, configUrl: string): Promise<string> {
    const t = text.trim();
    if (t.length === 0 || t.charAt(0) === '{' || t.charAt(0) === '[') {
      return t;
    }
    const b64 = ConfigParser.tryBase64Json(t);
    if (b64 !== null) {
      Logger.info(TAG, 'config was base64-encoded, decoded');
      return b64;
    }
    if (t.indexOf('-----') >= 0) {
      const plain = await ConfigParser.tryAesFence(t, configUrl);
      if (plain !== null) {
        Logger.info(TAG, 'config aes-decrypted');
        return plain;
      }
      throw new Error('该配置已加密，未能用配置地址 key= 参数解出明文');
    }
    return t; // 其它内容交给 parse 按原逻辑报错
  }

  private static tryBase64Json(t: string): string | null {
    const compact = t.replace(/\s+/g, '');
    // 粗过滤：Base64 字符集 + 长度为 4 的倍数，避免把普通错误页/HTML 当 Base64 试
    if (compact.length < 16 || compact.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(compact)) {
      return null;
    }
    const helper = new util.Base64Helper();
    try {
      const bytes = helper.decodeSync(compact);
      const s = util.TextDecoder.create('utf-8').decodeToString(bytes);
      const parsed: Object | null = JSON.parse(s) as Object | null;
      if (parsed !== null && typeof parsed === 'object') {
        return s.trim();
      }
    } catch (e) {
      // 不是合法的 Base64 JSON
    }
    return null;
  }

  /** 生态 AES 约定：AES-ECB + PKCS 填充，key 为 16/24/32 字节字符串（取 URL 的 key= 参数） */
  private static async tryAesFence(t: string, configUrl: string): Promise<string | null> {
    const key = ConfigParser.keyParam(configUrl);
    if (key.length === 0) {
      return null;
    }
    const compact = t.split('-----').join('').replace(/\s+/g, '');
    let cipherBytes: Uint8Array;
    const helper = new util.Base64Helper();
    try {
      cipherBytes = helper.decodeSync(compact);
    } catch (e) {
      return null;
    }
    const enc = new util.TextEncoder();
    const keyBytes = enc.encodeInto(key);
    if (keyBytes.length !== 16 && keyBytes.length !== 24 && keyBytes.length !== 32) {
      return null;
    }
    const bits = keyBytes.length * 8;
    const blob: cryptoFramework.DataBlob = { data: cipherBytes };
    const keyBlob: cryptoFramework.DataBlob = { data: keyBytes };
    const paddings: string[] = ['PKCS7', 'PKCS5'];
    for (let i = 0; i < paddings.length; i++) {
      try {
        const gen = cryptoFramework.createSymKeyGenerator(`AES${bits}`);
        const symKey = await gen.convertKey(keyBlob);
        const cipher = cryptoFramework.createCipher(`AES${bits}|ECB|${paddings[i]}`);
        await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, null);
        const out = await cipher.doFinal(blob);
        const s = util.TextDecoder.create('utf-8').decodeToString(out.data);
        JSON.parse(s); // 必须解出合法 JSON 才算解对，否则试下一种填充
        return s.trim();
      } catch (e) {
        Logger.info(TAG, `aes(${paddings[i]}) failed: ${(e as Error).message}`);
      }
    }
    return null;
  }

  private static keyParam(url: string): string {
    const m = url.match(/[?&]key=([^&]+)/);
    if (m === null || m.length < 2) {
      return '';
    }
    try {
      return decodeURIComponent(m[1]);
    } catch (e) {
      return m[1];
    }
  }

  static resolveApi(api: string, baseUrl: string): string {
    if (api.startsWith('http://') || api.startsWith('https://') || api.startsWith('builtin://')) {
      return api;
    }
    if (baseUrl.length === 0 || !baseUrl.startsWith('http')) {
      return api;
    }
    if (api.startsWith('//')) {
      return `http:${api}`;
    }
    const base = baseUrl.split('?')[0];
    const m = base.match(/^(https?:\/\/[^\/]+)(.*)$/);
    if (m === null || m.length < 3) {
      return api;
    }
    const origin = m[1];
    const path = m[2];
    if (api.startsWith('/')) {
      return origin + api;
    }
    const dir = path.substring(0, path.lastIndexOf('/') + 1);
    return origin + dir + api;
  }

  static parse(text: string, configName: string, baseUrl: string = ''): TvBoxConfig {
    const result = new TvBoxConfig();
    result.configName = configName;
    const trimmed = text.trim();
    if (trimmed.length === 0) {
      throw new Error('配置内容为空');
    }
    if (trimmed.charAt(0) === '<') {
      throw new Error('该地址返回的是网页而非 TVBox 配置（源可能已失效）');
    }
    const root = JSON.parse(JsonFix.clean(trimmed)) as Record<string, Object>;
    if (root === null || root === undefined) {
      return result;
    }

    const sitesVal = root['sites'];
    if (Array.isArray(sitesVal)) {
      const sitesArr = sitesVal as Array<Record<string, Object>>;
      // type3 源的相对路径基准：优先顶层 spider 包所在目录，退化为配置源自身地址
      const spiderUrl = ConfigParser.resolveSpider(ConfigParser.str(root, 'spider'), baseUrl);
      const type3Base = spiderUrl.length > 0 ? spiderUrl : baseUrl;
      for (let i = 0; i < sitesArr.length; i++) {
        const o = sitesArr[i];
        if (o === null || o === undefined) {
          continue;
        }
        const type = ConfigParser.num(o, 'type', -1);
        if (type !== 0 && type !== 1 && type !== 3) {
          continue;
        }
        const rawApi = ConfigParser.str(o, 'api').trim();
        if (rawApi.length === 0) {
          continue;
        }
        if (type === 3) {
          const site = ConfigParser.buildJsSite(o, i, rawApi, type3Base);
          if (site !== null) {
            result.sites.push(site);
          }
          continue;
        }
        const api = ConfigParser.resolveApi(rawApi, baseUrl);
        if (!api.startsWith('http://') && !api.startsWith('https://')) {
          continue;
        }
        const site = new Site();
        site.key = ConfigParser.str(o, 'key', `site_${i}`);
        site.name = ConfigParser.str(o, 'name', site.key);
        site.type = type;
        site.api = api;
        site.searchable = ConfigParser.num(o, 'searchable', 1) === 1;
        // 站点级覆盖（§3.2）：配置里的自定义字段，个别慢站/防盗链站专用
        site.timeoutMs = ConfigParser.num(o, 'timeout', 0);
        site.ua = ConfigParser.str(o, 'ua', '');
        result.sites.push(site);
      }
    }

    // parses 规则（type3 `parse:1` 播放地址解析用；内置配置通常没有，用户导入的配置可能有）
    const parsesVal = root['parses'];
    if (Array.isArray(parsesVal)) {
      const arr = parsesVal as Array<Record<string, Object>>;
      for (let i = 0; i < arr.length; i++) {
        const o = arr[i];
        if (o === null || o === undefined) {
          continue;
        }
        const url = ConfigParser.resolveApi(ConfigParser.str(o, 'url').trim(), baseUrl);
        if (url.length === 0) {
          continue;
        }
        const r = new ParseRule();
        r.name = ConfigParser.str(o, 'name', `parse_${i}`);
        r.type = ConfigParser.num(o, 'type', 1);
        r.url = url;
        result.parses.push(r);
      }
    }

    return result;
  }
}
