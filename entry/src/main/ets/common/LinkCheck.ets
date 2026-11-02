import http from '@ohos.net.http';
import { Http } from '../api/Http';
import { Logger } from './Logger';

/**
 * §3.3 直链有效性检测（影视仓 Spider.isVideoFormat 语义）：
 * 播放前判断"这个地址能不能播出视频"，过滤点进去播不出的死链。
 * - 快路径：扩展名白名单（零网络，绝大多数 CMS 直链在这里就出结果）；
 * - 慢路径：HEAD → 失败降级 Range GET，看 content-type 与可达性；
 * - 单次检测 ≤3s（超时整体看门狗兜底）；结果会话级缓存（正/负均缓存 5 分钟）。
 * 接入点：自动换源候选过滤、换源面板命中项二次校验、播放失败诊断。
 */
const TAG: string = 'LinkCheck';

class LinkVerdict {
  t: number = 0;
  ok: boolean = false;
}

export class LinkCheck {
  /** 无扩展名兜底不放行：宁可漏判（交给播放器自然失败）也不把网页当视频 */
  private static readonly EXTS: string[] = [
    '.mp4', '.mkv', '.m3u8', '.ts', '.flv', '.avi', '.mov', '.wmv', '.rmvb', '.rm',
    '.mp3', '.m4a', '.aac', '.flac', '.ogg', '.wav', '.mpd'
  ];
  private static readonly TTL: number = 5 * 60 * 1000;
  private static readonly BUDGET_MS: number = 3000;

  private static cache: Map<string, LinkVerdict> = new Map<string, LinkVerdict>();

  /** 快路径：扩展名白名单 */
  static fast(url: string): boolean {
    const u = url.split('?')[0].split('#')[0].toLowerCase();
    for (let i = 0; i < LinkCheck.EXTS.length; i++) {
      if (u.endsWith(LinkCheck.EXTS[i])) {
        return true;
      }
    }
    return false;
  }

  static async ok(url: string, extraHeaders: Record<string, string> | null = null): Promise<boolean> {
    if (url.length === 0 || (url.indexOf('http://') !== 0 && url.indexOf('https://') !== 0)) {
      return false;
    }
    const cached = LinkCheck.cache.get(url);
    if (cached !== undefined && Date.now() - cached.t < LinkCheck.TTL) {
      return cached.ok;
    }
    let result = false;
    if (LinkCheck.fast(url)) {
      result = true;
    } else {
      // 整体预算 ≤3s：超时视为不可播（死链不值得等）
      result = await Promise.race([
        LinkCheck.probe(url, extraHeaders),
        new Promise<boolean>((resolve) => {
          setTimeout(() => {
            resolve(false);
          }, LinkCheck.BUDGET_MS);
        })
      ]);
    }
    if (LinkCheck.cache.size > 300) {
      LinkCheck.cache.clear();
    }
    const v = new LinkVerdict();
    v.t = Date.now();
    v.ok = result;
    LinkCheck.cache.set(url, v);
    return result;
  }

  /** 慢路径：HEAD 优先（拒绝时降级 Range GET），按响应头/首字节判视频 */
  private static async probe(url: string, extraHeaders: Record<string, string> | null): Promise<boolean> {
    const head = await LinkCheck.request(http.RequestMethod.HEAD, url, '', extraHeaders);
    if (head.code >= 200 && head.code < 400) {
      const verdict = LinkCheck.headersVideo(head.contentType, head.contentLength);
      if (verdict !== 0) {
        return verdict > 0;
      }
    }
    // HEAD 被拒/无线索 → Range GET 1KB（媒体站常禁 HEAD）
    const g = await LinkCheck.request(http.RequestMethod.GET, url, 'bytes=0-1024', extraHeaders);
    if (g.code < 200 || g.code >= 400) {
      return false;
    }
    const byHeaders = LinkCheck.headersVideo(g.contentType, g.contentLength);
    if (byHeaders !== 0) {
      return byHeaders > 0;
    }
    // 响应头无线索时看首字节：'<' = 网页；有实际字节且非网页 = 当媒体放行
    if (g.body.length > 0) {
      const c = g.body.charAt(0);
      return c !== '<' && c !== '{';
    }
    return false;
  }

  private static headersVideo(contentType: string, contentLength: number): number {
    const ct = contentType.toLowerCase();
    if (ct.length === 0) {
      return 0; // 无线索
    }
    if (ct.indexOf('text/html') >= 0 || ct.indexOf('application/json') >= 0 || ct.indexOf('text/plain') >= 0) {
      return -1;
    }
    if (ct.indexOf('video/') >= 0 || ct.indexOf('mpegurl') >= 0 || ct.indexOf('mp2t') >= 0
      || ct.indexOf('audio/') >= 0) {
      return 1;
    }
    if (ct.indexOf('octet-stream') >= 0) {
      // 二进制流：有长度且像视频体积（>64KB）才算；无长度（chunked）也算
      return contentLength <= 0 || contentLength > 64 * 1024 ? 1 : -1;
    }
    return 0;
  }

  private static async request(method: http.RequestMethod, url: string, range: string,
    extraHeaders: Record<string, string> | null): Promise<LinkReply> {
    const out = new LinkReply();
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': Http.ua(),
        'Accept': '*/*'
      };
      if (range.length > 0) {
        headers['Range'] = range;
      }
      if (extraHeaders !== null) {
        const ks = Object.keys(extraHeaders);
        for (let i = 0; i < ks.length; i++) {
          headers[ks[i]] = extraHeaders[ks[i]];
        }
      }
      const options: http.HttpRequestOptions = {
        method: method,
        header: headers,
        connectTimeout: 1500,
        readTimeout: 1500,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(url, options);
      out.code = resp.responseCode;
      const hs = JSON.stringify(resp.header ?? {}).toLowerCase();
      if (hs.indexOf('content-type') >= 0) {
        out.contentType = LinkCheck.headerValue(hs, 'content-type');
      }
      out.contentLength = LinkCheck.contentLength(hs);
      out.body = typeof resp.result === 'string' ? (resp.result as string).substring(0, 64) : '';
    } catch (e) {
      out.code = 0;
    } finally {
      client.destroy();
    }
    return out;
  }

  private static headerValue(lowerHeaderJson: string, key: string): string {
    const i = lowerHeaderJson.indexOf(`"${key}`);
    if (i < 0) {
      return '';
    }
    const colon = lowerHeaderJson.indexOf(':', i);
    if (colon < 0) {
      return '';
    }
    let end = colon + 1;
    while (end < lowerHeaderJson.length && lowerHeaderJson.charAt(end) !== ',' && lowerHeaderJson.charAt(end) !== '"') {
      end++;
    }
    return lowerHeaderJson.substring(colon + 1, end).trim();
  }

  private static contentLength(lowerHeaderJson: string): number {
    const v = LinkCheck.headerValue(lowerHeaderJson, 'content-length');
    if (v.length === 0) {
      return 0;
    }
    const n = parseInt(v, 10);
    return isNaN(n) ? 0 : n;
  }
}

class LinkReply {
  code: number = 0;
  contentType: string = '';
  contentLength: number = 0;
  body: string = '';
}
