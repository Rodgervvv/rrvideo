import http from '@ohos.net.http';
import { Http } from '../api/Http';
import { Logger } from './Logger';

const TAG: string = 'LineProbe';

/** 单条线路的探测结果 */
export class LineProbeResult {
  ms: number = -1;   // 响应耗时（拿到完整响应体耗时）；-1 = 失败/超时/不可用
  res: string = '';  // 清晰度标签（1080P / 4K…）；媒体清单或非 m3u8 无法识别时为空
}

/**
 * 播放线路探测：摸清「该线路当前集」的真实可用性——
 *  - 响应耗时（ms）：m3u8 拉全量（体积极小）；非 m3u8（mp4 等）用 Range 1 字节，
 *    避免把视频本体拉下来；
 *  - 清晰度：解析 HLS 主清单 #EXT-X-STREAM-INF 的 RESOLUTION（取最大档）；
 *    媒体清单（无主清单）则该字段为空，界面显示"—"。
 *
 * 成功结果会话级缓存（失败不缓存：下次打开面板自动重测）。
 */
export class LineProbe {
  private static cache: Map<string, LineProbeResult> = new Map<string, LineProbeResult>();

  static async probe(url: string, extraHeaders: Record<string, string> | null,
    timeoutMs: number = 8000): Promise<LineProbeResult> {
    const cached = LineProbe.cache.get(url);
    if (cached !== undefined) {
      return cached;
    }
    const out = new LineProbeResult();
    if (url.length === 0) {
      return out;
    }
    const headers: Record<string, string> = {
      'User-Agent': Http.ua(),
      'Accept': '*/*'
    };
    const origin = Http.originOf(url);
    if (origin.length > 0) {
      headers['Referer'] = `${origin}/`;
    }
    if (extraHeaders !== null) {
      const ks = Object.keys(extraHeaders);
      for (let i = 0; i < ks.length; i++) {
        headers[ks[i]] = extraHeaders[ks[i]];
      }
    }
    const isM3u8 = url.indexOf('m3u8') >= 0 || url.indexOf('m3u') >= 0;
    if (!isM3u8) {
      headers['Range'] = 'bytes=0-0'; // 只探连通与耗时，不拉媒体本体
    }
    const client = http.createHttp();
    const t0 = Date.now();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: Math.min(timeoutMs, 8000),
        readTimeout: Math.min(timeoutMs, 8000),
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      const resp = await client.request(url, options);
      if (resp.responseCode >= 200 && resp.responseCode < 400) {
        out.ms = Date.now() - t0;
        if (isM3u8) {
          const buf = resp.result as ArrayBuffer;
          out.res = LineProbe.parseResolution(Http.decodeUtf8(new Uint8Array(buf)));
        }
      }
    } catch (e) {
      out.ms = -1;
      Logger.info(TAG, `probe fail: ${(e as Error).message}`);
    } finally {
      client.destroy();
    }
    if (out.ms >= 0) {
      if (LineProbe.cache.size > 200) {
        LineProbe.cache.clear();
      }
      LineProbe.cache.set(url, out);
    }
    return out;
  }

  /** HLS 主清单清晰度：取 RESOLUTION 最大高度 → 标签；无主清单返回空串 */
  static parseResolution(text: string): string {
    let bestH = 0;
    const lines = text.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (line.indexOf('#EXT-X-STREAM-INF') < 0) {
        continue;
      }
      const m = line.match(/RESOLUTION=\d+x(\d+)/);
      if (m !== null && m !== undefined && m.length > 1) {
        const h = parseInt(m[1]);
        if (!isNaN(h) && h > bestH) {
          bestH = h;
        }
      }
    }
    if (bestH >= 2000) {
      return '4K';
    }
    if (bestH >= 1000) {
      return '1080P';
    }
    if (bestH >= 700) {
      return '720P';
    }
    if (bestH >= 500) {
      return '480P';
    }
    return bestH > 0 ? `${bestH}P` : '';
  }
}
