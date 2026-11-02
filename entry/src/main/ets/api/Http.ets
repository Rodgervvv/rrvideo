import http from '@ohos.net.http';
import connection from '@ohos.net.connection';
import util from '@ohos.util';
import { Logger } from '../common/Logger';

const TAG: string = 'Http';

const UA: string = 'Mozilla/5.0 (Linux; Android 13; HarmonyOS) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/124.0.0.0 Mobile Safari/537.36';

/** 全局代理配置（设置页持久化在 AppState，启动时回灌；Http 不反向依赖 model 层避免循环） */
export class ProxyConf {
  on: boolean = false;
  host: string = '';
  port: number = 0;
  user: string = '';
  pass: string = '';
}

/** 请求超时预设（§3.2）：浏览走宽松档；探测/直链校验走短档——
 *  探测短超时是聚合波次速度与自动换源体验的前提（慢站不能拖住整波）。 */
export class HttpPreset {
  static readonly BROWSE_CONNECT: number = 10000;
  static readonly BROWSE_READ: number = 15000;
  static readonly PROBE_CONNECT: number = 5000;
  static readonly PROBE_READ: number = 8000;
}

/** 通用请求结果（第三方 JSON API 用；网络异常不抛异常，返回 code=0 + err） */
export class HttpReply {
  code: number = 0;
  text: string = '';
  err: string = '';
}

export class Http {
  // 播放器带请求头播放时复用同一 UA
  static ua(): string {
    return UA;
  }

  private static proxyConf: ProxyConf | null = null;

  /** 设置全局代理（null/未启用=直连）。调用方：AppState 持久化后回灌、设置页修改时即时生效 */
  static setProxy(conf: ProxyConf | null): void {
    const c = conf;
    if (c !== null && c.on && c.host.length > 0 && c.port > 0 && c.port <= 65535) {
      Http.proxyConf = c;
      Logger.info(TAG, `proxy on ${c.host}:${c.port}`);
    } else {
      Http.proxyConf = null;
      Logger.info(TAG, 'proxy off');
    }
  }

  private static applyProxy(options: http.HttpRequestOptions): void {
    const c = Http.proxyConf;
    if (c === null) {
      return;
    }
    const p: connection.HttpProxy = { host: c.host, port: c.port, exclusionList: [] };
    if (c.user.length > 0) {
      p.username = c.user;
      p.password = c.pass;
    }
    options.usingProxy = p;
  }

  /** 站点级覆盖后的生效连接超时：site.timeoutMs 优先，否则用预设档 */
  static connectMs(siteTimeoutMs: number, preset: number): number {
    return siteTimeoutMs > 0 ? siteTimeoutMs : preset;
  }

  static async getBytes(url: string, connectTimeout: number = 12000, readTimeout: number = 30000,
    extraHeaders: Record<string, string> | null = null, ua: string = ''): Promise<Uint8Array> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': ua.length > 0 ? ua : UA,
        'Accept': '*/*',
        'Connection': 'keep-alive'
      };
      if (extraHeaders !== null) {
        const ks = Object.keys(extraHeaders);
        for (let i = 0; i < ks.length; i++) {
          headers[ks[i]] = extraHeaders[ks[i]];
        }
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: connectTimeout,
        readTimeout: readTimeout,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      Http.applyProxy(options);
      const resp = await client.request(url, options);
      if (resp.responseCode >= 300 || resp.responseCode < 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      const buf = resp.result as ArrayBuffer;
      return new Uint8Array(buf);
    } finally {
      client.destroy();
    }
  }

  static decodeUtf8(bytes: Uint8Array): string {
    return util.TextDecoder.create('utf-8').decodeToString(bytes);
  }

  static decodeGbk(bytes: Uint8Array): string {
    return util.TextDecoder.create('gbk').decodeToString(bytes);
  }

  static replaceCount(text: string, ch: string): number {
    let n: number = 0;
    for (let i = 0; i < text.length; i++) {
      if (text.charAt(i) === ch) {
        n++;
      }
    }
    return n;
  }

  static async getText(url: string, connectTimeout: number = 12000, readTimeout: number = 30000,
    extraHeaders: Record<string, string> | null = null, ua: string = ''): Promise<string> {
    const bytes = await Http.getBytes(url, connectTimeout, readTimeout, extraHeaders, ua);
    let text = Http.decodeUtf8(bytes);
    const bad = Http.replaceCount(text, '\u{FFFD}');
    if (bad > 8) {
      Logger.info(TAG, `utf8 has ${bad} replacement chars, retry as gbk: ${url}`);
      const gbkText = Http.decodeGbk(bytes);
      if (Http.replaceCount(gbkText, '\u{FFFD}') < bad) {
        text = gbkText;
      }
    }
    return text;
  }

  /**
   * 通用 JSON 请求（Emby 等第三方 API 用）：可自定义 method / 请求头 / 超时 / body。
   * ★不复用 getBytes：它面向文本抓取（异常直接抛出）；这里改为"不抛异常、返回 HttpReply"，
   *   由调用方按状态码决定重试或降级（如 401 重登一次）。
   */
  static async requestText(method: string, url: string, body: string,
    extraHeaders: Record<string, string> | null, connectMs: number, readMs: number): Promise<HttpReply> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': UA,
        'Accept': 'application/json'
      };
      if (extraHeaders !== null) {
        const ks = Object.keys(extraHeaders);
        for (let i = 0; i < ks.length; i++) {
          headers[ks[i]] = extraHeaders[ks[i]];
        }
      }
      const options: http.HttpRequestOptions = {
        method: method === 'POST' ? http.RequestMethod.POST : http.RequestMethod.GET,
        header: headers,
        extraData: body,
        connectTimeout: connectMs,
        readTimeout: readMs,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(url, options);
      const out = new HttpReply();
      out.code = resp.responseCode;
      out.text = typeof resp.result === 'string' ? resp.result as string : '';
      return out;
    } catch (e) {
      const out = new HttpReply();
      out.err = (e as Error).message;
      return out;
    } finally {
      client.destroy();
    }
  }

  /**
   * 探测播放地址类型（结果会话级缓存，换集/重试不重复探测）：
   * 'html' = 分享页/网页（需要网页解析，无法直链播放）
   * 'media' = 音视频/播放列表，可交给播放器
   * 'unknown' = 探测失败（交给播放器自行尝试）
   */
  private static kindCache: Map<string, string> = new Map<string, string>();

  static async probeKind(url: string): Promise<string> {
    const cached = Http.kindCache.get(url);
    if (cached !== undefined) {
      return cached;
    }
    const kind = await Http.probeKindRemote(url);
    if (kind !== 'unknown') {
      // 仅缓存确定结论；unknown 不缓存（网络抖动时下次还能再试）
      if (Http.kindCache.size > 300) {
        Http.kindCache.clear();
      }
      Http.kindCache.set(url, kind);
    }
    return kind;
  }

  private static async probeKindRemote(url: string): Promise<string> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': UA,
        'Accept': '*/*'
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.HEAD,
        header: headers,
        connectTimeout: 6000,
        readTimeout: 6000
      };
      const resp = await client.request(url, options);
      if (resp.responseCode < 400) {
        const kind = Http.classifyHeaders(resp.header);
        if (kind !== 'unknown') {
          return kind;
        }
      }
    } catch (e) {
      // HEAD 被拒/失败 → 走 Range GET 兜底
    } finally {
      client.destroy();
    }
    // 媒体站常禁 HEAD（403/405）：改用 1 字节 Range GET 判定
    const g = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': UA,
        'Accept': '*/*',
        'Range': 'bytes=0-0'
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 6000,
        readTimeout: 6000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      const resp = await g.request(url, options);
      if (resp.responseCode >= 400) {
        return 'unknown';
      }
      const kind = Http.classifyHeaders(resp.header);
      if (kind !== 'unknown') {
        return kind;
      }
      // 响应头无线索时看首字节（'<' = 网页）
      const buf = resp.result as ArrayBuffer;
      if (buf.byteLength > 0) {
        const head = new Uint8Array(buf.slice(0, 1));
        if (head[0] === 0x3C) {
          return 'html';
        }
      }
      return 'unknown';
    } catch (e) {
      return 'unknown';
    } finally {
      g.destroy();
    }
  }

  private static classifyHeaders(header: Object): string {
    const hs = JSON.stringify(header ?? {}).toLowerCase();
    if (hs.indexOf('text/html') >= 0) {
      return 'html';
    }
    if (hs.indexOf('mpegurl') >= 0 || hs.indexOf('video/') >= 0
      || hs.indexOf('octet-stream') >= 0 || hs.indexOf('mp2t') >= 0 || hs.indexOf('audio/') >= 0) {
      return 'media';
    }
    return 'unknown';
  }

  static originOf(base: string): string {
    const s = base.indexOf('//');
    if (s < 0) {
      return '';
    }
    const slash = base.indexOf('/', s + 2);
    return slash > 0 ? base.substring(0, slash) : base;
  }

  /**
   * 分享页解析：采集站常用 /share/xxx 网页包一层的媒体直链。
   * 页面结构普遍是内嵌 JS 变量（const url="/xx/index.m3u8?sign=.." / const vid='https://..'
   * / video src / source src / iframe src），不依赖具体变量名：
   * 优先找 m3u8，其次 mp4——定位关键字后向两侧扩到引号边界取候选，再相对/绝对判断拼接。
   */
  static extractMedia(html: string, pageUrl: string): string {
    const keywords: string[] = ['m3u8', '.mp4'];
    for (let k = 0; k < keywords.length; k++) {
      const kw = keywords[k];
      let i = 0;
      while (true) {
        const m = html.indexOf(kw, i);
        if (m < 0) {
          break;
        }
        let s = m;
        while (s > 0 && html.charAt(s) !== '\'' && html.charAt(s) !== '"' && html.charAt(s) !== '\n') {
          s--;
        }
        if (s <= 0 || html.charAt(s) === '\n') {
          i = m + kw.length;
          continue;
        }
        let e = m;
        while (e < html.length && html.charAt(e) !== '\'' && html.charAt(e) !== '"' && html.charAt(e) !== '\n') {
          e++;
        }
        if (e >= html.length || html.charAt(e) === '\n') {
          i = m + kw.length;
          continue;
        }
        const cand = html.substring(s + 1, e);
        const okAbs = cand.indexOf(kw) > 0 && (cand.startsWith('http://') || cand.startsWith('https://'));
        const okRel = cand.indexOf(kw) > 0 && cand.startsWith('/');
        if (okAbs) {
          return cand;
        }
        if (okRel) {
          return Http.originOf(pageUrl) + cand;
        }
        i = m + kw.length;
      }
    }
    return '';
  }

  /** 拉取分享页并解析出真实媒体直链；解析失败返回空串 */
  static async resolveShare(pageUrl: string): Promise<string> {
    try {
      const html = await Http.getText(pageUrl);
      return Http.extractMedia(html, pageUrl);
    } catch (e) {
      Logger.error(TAG, `resolveShare failed: ${(e as Error).message}`);
      return '';
    }
  }
}
