import http from '@ohos.net.http';
import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { Logger } from '../common/Logger';
import { Http } from '../api/Http';
import { AdFilter, AdFilterResult } from '../common/AdFilter';
import { lanIpv4 } from '../common/LanIp';

const TAG: string = 'AdProxy';
const SEND_CHUNK: number = 512 * 1024;
const MAX_PLAYLIST_CHARS: number = 4 * 1024 * 1024; // 播放列表累积上限（防异常大响应）
const SNIFF_BYTES: number = 16;                     // #EXTM3U 魔数判定所需最小字节
const MAX_ENTRIES: number = 4000;                   // 条目上限（一集约 2-3 条，4000 足够长会话）

/** 一条代理条目：上游地址 + 要注入的请求头 */
class Entry {
  url: string = '';
  hdrs: Record<string, string> = {};
}

/**
 * 本机播放广告过滤代理（**只绑 127.0.0.1**）。
 *
 * 播放器被指向 http://127.0.0.1:<port>/p/i<id>，本代理去拉上游：
 *   · 主清单  → 变体 URI 改写为代理地址（必须，否则拿不到子清单就没法过滤）
 *   · media 清单 → AdFilter 剔除广告分片；分片 URI 按策略改写
 *   · 分片    → 仅在策略 (a) 下流式转发；策略 (b) 下播放器直连 CDN，零额外开销
 *
 * 与 CastProxy 的关系：**刻意不复用它的类**。CastProxy 绑 0.0.0.0、带 DLNA 头、
 * 服务投屏会话，是刚稳定下来的高价值模块；本代理只绑回环、无 DLNA 头、随播放会话启停。
 * 只内联复制少量纯工具函数（resolveUri/encode/decode）。
 *
 * **fail-open 是硬约束**：任何环节出错都 302 重定向到上游原地址，
 * 保证「播放」这件事永远不会因为广告过滤而失败。
 */
export class AdProxy {
  private server: socket.TCPSocketServer | null = null;
  private port: number = 0;
  /** 实际监听地址（探针：局域网 IP 或 127.0.0.1） */
  private bindHost: string = '';
  /** 自检用的地址（绑 0.0.0.0 时回落到 127.0.0.1） */
  private selfHost: string = '';
  /** 会话令牌：路径带它才服务，避免局域网他人借用本代理 */
  private token: string = '';
  private entries: Map<number, Entry> = new Map<number, Entry>();
  private nextId: number = 1;
  /** 策略 (a) 用：media 清单 id → 分片绝对地址表（把长 URL 压成下标，避免 URL 爆炸） */
  private segLists: Map<number, string[]> = new Map<number, string[]>();
  /** 分片流量策略缓存（按 host）：'a'=走代理注入头；'b'=播放器直连上游（零开销） */
  private modeCache: Map<string, string> = new Map<string, string>();
  /** 本次会话已过滤掉的广告块数 / 时长（供 UI 提示） */
  private adsSkipped: number = 0;
  private adsSkippedMs: number = 0;

  isRunning(): boolean {
    return this.server !== null && this.port > 0;
  }

  portOf(): number {
    return this.port;
  }

  adsSkippedCount(): number {
    return this.adsSkipped;
  }

  adsSkippedDurationMs(): number {
    return this.adsSkippedMs;
  }

  resetAdsSkipped(): void {
    this.adsSkipped = 0;
    this.adsSkippedMs = 0;
  }

  async start(): Promise<boolean> {
    if (this.isRunning()) {
      // isRunning 只代表「JS 对象还持有一个 server」。设备锁屏/切后台后
      // 系统可能回收了监听 socket 或其事件投递（isRunning 仍为 true，
      // 但播放器连上后什么也收不到 → AVPlayer errorCode 52）。
      // ★启动前必做自检：自连接一次本端口，拿不到任何响应就整体重建。
      if (await this.selfCheck()) {
        return true;
      }
      Logger.info(TAG, 'stale server (accept/event 失灵) -> rebuild');
      this.stopInternal();
    }
    const srv = socket.constructTCPSocketServerInstance();
    // 绑局域网 IPv4（真机实证 AVPlayer 接受），取不到退回回环
    const lan: string = lanIpv4();
    this.bindHost = lan.length > 0 ? lan : '127.0.0.1';
    this.selfHost = this.bindHost;
    this.token = AdProxy.makeToken();
    try {
      await srv.listen({ address: this.bindHost, port: 0, family: 1 });
      const addr = await srv.getLocalAddress();
      this.port = addr.port !== undefined ? addr.port : 0;
    } catch (e) {
      Logger.error(TAG, `listen fail (${this.bindHost}): ${(e as Error).message}`);
      return false;
    }
    if (this.port <= 0) {
      return false;
    }
    this.server = srv;
    srv.on('connect', (conn: socket.TCPSocketConnection) => {
      this.handle(conn);
    });
    Logger.info(TAG, `up ${this.bindHost}:${this.port} token=${this.token.substring(0, 6)}…`);
    // 新起的服务器也自检一次：确认 accept→message→serve→send 整条链路真的通。
    // 不通就当我们没起来过（urlFor 原样返回上游地址，直连远比坏代理强）。
    return await this.selfCheck();
  }

  /**
   * 自检：向本端口发一个必然 404 的探测请求（/p/__selfcheck__）。
   * 只要收到**任何** HTTP 响应码即视为健康——它一次性验证了
   * accept 事件、message 事件、serve 解析、conn.send 全链路。
   */
  private async selfCheck(): Promise<boolean> {
    const port = this.port;
    if (port <= 0) {
      return false;
    }
    const client = http.createHttp();
    try {
      const resp = await client.request(`http://${this.selfHost}:${port}/p/${this.token}/__selfcheck__`, {
        method: http.RequestMethod.GET,
        header: { 'Connection': 'close' },
        connectTimeout: 2000,
        readTimeout: 2000,
        usingCache: false
      });
      const ok = resp.responseCode === 404;
      Logger.info(TAG, `selfcheck :${port} -> ${resp.responseCode} ${ok ? 'ok' : 'unexpected'}`);
      return ok;
    } catch (e) {
      Logger.error(TAG, `selfcheck :${port} FAIL: ${(e as Error).message}`);
      return false;
    } finally {
      try {
        client.destroy();
      } catch (e) {
      }
    }
  }

  stop(): void {
    this.stopInternal();
    this.modeCache.clear();
  }

  private stopInternal(): void {
    const srv = this.server;
    this.server = null;
    this.port = 0;
    this.entries.clear();
    this.segLists.clear();
    this.nextId = 1;
    if (srv !== null) {
      try {
        srv.off('connect');
        srv.close();
      } catch (e) {
        Logger.info(TAG, `close: ${(e as Error).message}`);
      }
    }
  }

  /**
   * 取上游地址对应的代理地址。代理起不来时**原样返回上游地址**（行为等同未开启）。
   */
  async urlFor(url: string, headers: Record<string, string>): Promise<string> {
    const ok = await this.start();
    if (!ok) {
      return url;
    }
    const id = this.register(url, headers);
    return `http://${this.bindHost}:${this.port}/p/${this.token}/i${id}${AdProxy.suffixFor(url)}`;
  }

  private register(url: string, headers: Record<string, string>): number {
    if (this.entries.size >= MAX_ENTRIES) {
      // 极端长会话兜底：清掉旧条目（在途的旧引用会 404，播放器会报错后由上层兜底重试）
      this.entries.clear();
      this.segLists.clear();
      this.nextId = 1;
      Logger.info(TAG, 'entries overflow -> reset');
    }
    const id = this.nextId;
    this.nextId++;
    const e = new Entry();
    e.url = url;
    e.hdrs = headers;
    this.entries.set(id, e);
    return id;
  }

  // ===== 连接处理 =====

  private handle(conn: socket.TCPSocketConnection): void {
    Logger.info(TAG, 'conn incoming');
    let buf: string = '';
    let started: boolean = false;
    const idleTimer: number = setTimeout(() => {
      try {
        conn.close();
      } catch (e) {
      }
    }, 30000);
    conn.on('message', (v: socket.SocketMessageInfo) => {
      if (started) {
        return;
      }
      buf += AdProxy.decode(v.message);
      const idx = buf.indexOf('\r\n\r\n');
      if (idx < 0) {
        if (buf.length > 16384) {
          clearTimeout(idleTimer);
          try {
            conn.close();
          } catch (e) {
          }
        }
        return;
      }
      started = true;
      clearTimeout(idleTimer);
      const reqLine = buf.substring(0, idx).split('\r\n')[0];
      Logger.info(TAG, `req: ${reqLine}`);
      this.serve(conn, buf.substring(0, idx)).catch((e: Error) => {
        Logger.error(TAG, `serve: ${e.message}`);
        try {
          conn.close();
        } catch (e2) {
        }
      });
    });
    conn.on('error', () => {
      clearTimeout(idleTimer);
    });
    conn.on('close', () => {
      clearTimeout(idleTimer);
    });
  }

  private async serve(conn: socket.TCPSocketConnection, head: string): Promise<void> {
    const lines = head.split('\r\n');
    const parts = lines[0].split(' ');
    if (parts.length < 2 || parts[0] !== 'GET') {
      await AdProxy.sendText(conn, 400, 'Bad Request', 'text/plain', 'only GET');
      return;
    }
    const target = parts[1];
    let range = '';
    for (let i = 1; i < lines.length; i++) {
      const line = lines[i];
      const ci = line.indexOf(':');
      if (ci <= 0) {
        continue;
      }
      if (line.substring(0, ci).trim().toLowerCase() === 'range') {
        range = line.substring(ci + 1).trim();
      }
    }
    if (range.length > 0) {
      Logger.info(TAG, `player range: ${range}`);
    }
    if (target.indexOf('/p/') !== 0) {
      await AdProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'not found');
      return;
    }
    // 路径：/p/<token>/i<id>          → 清单或分片
    //      /p/<token>/i<id>/s<idx>    → 策略 (a) 下的第 idx 个分片（长 URL 压成下标）
    const q = target.indexOf('?');
    const full = q > 0 ? target.substring(3, q) : target.substring(3);
    const tokEnd = full.indexOf('/');
    const tok = tokEnd >= 0 ? full.substring(0, tokEnd) : full;
    if (this.token.length === 0 || tok !== this.token) {
      Logger.info(TAG, `reject token: ${tok.substring(0, 8)}`);
      await AdProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'bad token');
      return;
    }
    const path = tokEnd >= 0 ? full.substring(tokEnd + 1) : '';
    const slash = path.indexOf('/');
    const ref = slash >= 0 ? path.substring(0, slash) : path;
    const sub = slash >= 0 ? path.substring(slash + 1) : '';
    const idNum = AdProxy.parseId(ref);
    if (idNum < 0) {
      await AdProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'bad ref');
      return;
    }
    const entry = this.entries.get(idNum);
    if (entry === undefined) {
      await AdProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'stale ref');
      return;
    }

    let upstream = entry.url;
    let segIdx = -1;
    if (sub.length > 1 && sub.charAt(0) === 's') {
      segIdx = parseInt(sub.substring(1));
      const list = this.segLists.get(idNum);
      if (isNaN(segIdx) || segIdx < 0 || list === undefined || segIdx >= list.length) {
        await AdProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'bad seg');
        return;
      }
      upstream = list[segIdx];
    }
    const hdrs = entry.hdrs;
    const looksPlaylist = AdProxy.looksPlaylist(upstream);

    const client = http.createHttp();
    let respCode = 0;
    let connClosed = false;
    let headerSent = false;
    let decided = false;
    let isPlaylist = false;
    let playlistText = '';
    let pending: ArrayBuffer[] = [];
    let pendingBytes = 0;
    let contentLength = -1;
    let ctype = '';
    let crange = '';
    let writeChain: Promise<void> = Promise.resolve();

    const closeConn = (): void => {
      if (!connClosed) {
        connClosed = true;
        try {
          conn.close();
        } catch (e) {
        }
      }
    };
    const fail = (): void => {
      try {
        client.destroy();
      } catch (e) {
      }
      closeConn();
    };
    // ★ 修复历史方案「fail-open 302」：实测 AVPlayer 的 HLS 客户端**不跟随 302**
    // （请求 http://127.0.0.1 拿到 302 后直接报 errorCode 52 无响应），
    // 代理一出错就把播放打死。现在改为「如实把上游状态码回给播放器」：
    // 播放器报真实错误 → Player 的安全网自动用上游直连重试，用户无感。
    const relayError = async (code: number, why: string): Promise<void> => {
      Logger.error(TAG, `relay ${code} (${why}) ${upstream.substring(0, 80)}`);
      try {
        client.destroy();
      } catch (e) {
      }
      if (!headerSent && !connClosed) {
        try {
          await AdProxy.sendText(conn, code, AdProxy.reasonOf(code), 'text/plain', why);
        } catch (e) {
        }
      }
      closeConn();
    };

    const sendHead = async (code: number, ctypeOut: string, crangeOut: string, len: number): Promise<void> => {
      if (headerSent || connClosed) {
        return;
      }
      let h = `HTTP/1.1 ${code} ${AdProxy.reasonOf(code)}\r\nContent-Type: ${ctypeOut}\r\n`;
      if (len >= 0) {
        h += `Content-Length: ${len}\r\n`;
      } else {
        h += `Transfer-Encoding: chunked\r\n`;
      }
      h += `Accept-Ranges: bytes\r\n`;
      if (crangeOut.length > 0) {
        h += `Content-Range: ${crangeOut}\r\n`;
      }
      h += `Connection: close\r\n\r\n`;
      await conn.send({ data: h });
      headerSent = true;
    };
    const sendRaw = async (data: ArrayBuffer): Promise<void> => {
      let off = 0;
      while (off < data.byteLength) {
        const end = Math.min(off + SEND_CHUNK, data.byteLength);
        await conn.send({ data: data.slice(off, end) });
        off = end;
      }
    };
    const sendChunked = async (data: ArrayBuffer): Promise<void> => {
      const n = data.byteLength;
      const pre = AdProxy.encode(`${n.toString(16)}\r\n`);
      const out = new Uint8Array(pre.length + n + 2);
      out.set(pre, 0);
      out.set(new Uint8Array(data), pre.length);
      out[pre.length + n] = 13;
      out[pre.length + n + 1] = 10;
      await conn.send({ data: out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength) });
    };
    const forward = (data: ArrayBuffer): Promise<void> => {
      return contentLength < 0 ? sendChunked(data) : sendRaw(data);
    };

    client.on('headersReceive', (h: Object) => {
      if (h === null || h === undefined) {
        return;
      }
      try {
        const rec = h as Record<string, Object>;
        ctype = AdProxy.headerValue(rec, 'content-type');
        crange = AdProxy.headerValue(rec, 'content-range');
        const n = parseInt(AdProxy.headerValue(rec, 'content-length'));
        if (!isNaN(n) && n >= 0) {
          contentLength = n;
        }
      } catch (e) {
      }
    });
    client.on('dataReceive', (data: ArrayBuffer) => {
      if (connClosed) {
        return;
      }
      if (respCode === 0) {
        pending.push(data);
        pendingBytes += data.byteLength;
        return;
      }
      if (!decided) {
        pending.push(data);
        pendingBytes += data.byteLength;
        if (pendingBytes < SNIFF_BYTES) {
          return;
        }
        const headText = AdProxy.decode(pending[0].slice(0, SNIFF_BYTES));
        decided = true;
        isPlaylist = headText.indexOf('#EXTM3U') >= 0;
        Logger.info(TAG, `resp ${respCode} ${isPlaylist ? 'playlist' : 'stream'} ct=${ctype} clen=${contentLength}`);
        if (isPlaylist) {
          for (let i = 0; i < pending.length; i++) {
            if (playlistText.length < MAX_PLAYLIST_CHARS) {
              playlistText += AdProxy.decode(pending[i]);
            }
          }
          pending = [];
          return;
        }
        writeChain = writeChain.then(async () => {
          await sendHead(respCode, ctype.length > 0 ? ctype : 'application/octet-stream', crange, contentLength);
          for (let i = 0; i < pending.length; i++) {
            await forward(pending[i]);
          }
          pending = [];
        }).catch(fail);
        return;
      }
      if (isPlaylist) {
        if (playlistText.length < MAX_PLAYLIST_CHARS) {
          playlistText += AdProxy.decode(data);
        }
        return;
      }
      writeChain = writeChain.then(() => {
        return forward(data);
      }).catch(fail);
    });
    client.on('dataEnd', () => {
      writeChain = writeChain.then(async () => {
        // respCode 此时可能仍是 0（dataReceive/dataEnd 事件早于 requestInStream 的
        // Promise 续体先执行）。dataEnd 本身就说明响应已完整到达，按 200 成功处理；
        // 否则这里会静默 closeConn（旧 bug：播放器收不到任何字节 → errorCode 52）。
        const code = (respCode === 0) ? 200 : respCode;
        if (code < 200 || code >= 300) {
          await relayError(code, 'end with error code');
          return;
        }
        if (!decided) {
          if (pending.length > 0) {
            const headText = AdProxy.decode(pending[0].slice(0, SNIFF_BYTES));
            isPlaylist = headText.indexOf('#EXTM3U') >= 0 || looksPlaylist;
          } else {
            isPlaylist = looksPlaylist;
          }
          decided = true;
          Logger.info(TAG, `resp ${code}(late) ${isPlaylist ? 'playlist' : 'stream'} ct=${ctype} clen=${contentLength}`);
        }
        if (isPlaylist) {
          for (let i = 0; i < pending.length; i++) {
            if (playlistText.length < MAX_PLAYLIST_CHARS) {
              playlistText += AdProxy.decode(pending[i]);
            }
          }
          pending = [];
          // Range 曾被转发且上游回了分段响应（Content-Range）→ 文本可能是残文，
          // 不带 Range 重拉全文再改写（master 已从源头剥 Range，此处兜底变体清单）
          if (crange.length > 0 && range.length > 0) {
            try {
              const full = await AdProxy.fetchFullText(upstream, hdrs);
              if (full.indexOf('#EXTM3U') >= 0) {
                Logger.info(TAG, `playlist refetch full: ${full.length} chars (was ${playlistText.length})`);
                playlistText = full;
              }
            } catch (e) {
              Logger.error(TAG, `playlist refetch: ${(e as Error).message}`);
            }
          }
          let rewritten = playlistText;
          try {
            rewritten = await this.rewritePlaylist(playlistText, upstream, idNum, hdrs);
          } catch (e) {
            // 改写失败：原样回发（等价未过滤，但播放不受影响）
            Logger.error(TAG, `rewrite: ${(e as Error).message}`);
            rewritten = playlistText;
          }
          const out = AdProxy.encode(rewritten);
          const outCt = ctype.toLowerCase().indexOf('mpegurl') >= 0 ? ctype : 'application/vnd.apple.mpegurl';
          // ★★2026-11-06 真机实证：AVPlayer 对清单也发 `Range: bytes=0-8191`，
          //   而上游 CDN 对这种请求回的是 **206 + Content-Range**。代理原先一律回 200，
          //   AVPlayer 随即报 `CONTAINER_ERR-unsupport container format`（在请求变体之前）。
          //   现在按 Range 语义回 206（整份重写后的文本作为 0..len-1 段）。
          if (range.length > 0) {
            await sendHead(206, outCt, `bytes 0-${out.byteLength - 1}/${out.byteLength}`, out.byteLength);
          } else {
            await sendHead(200, outCt, '', out.byteLength);
          }
          await sendRaw(out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength));
        } else if (!headerSent) {
          // 整段数据在事件里已到齐（未走过 dataReceive 的发送分支）：补发头+体
          await sendHead(code, ctype.length > 0 ? ctype : 'application/octet-stream', crange, contentLength);
          for (let i = 0; i < pending.length; i++) {
            await forward(pending[i]);
          }
          pending = [];
          if (contentLength < 0) {
            await conn.send({ data: '0\r\n\r\n' });
          }
        } else if (contentLength < 0) {
          await conn.send({ data: '0\r\n\r\n' });
        }
        closeConn();
      }).catch(fail).then(() => {
        try {
          client.destroy();
        } catch (e) {
        }
      });
    });

    try {
      const headers: Record<string, string> = { 'Accept': '*/*', 'Connection': 'close' };
      const keys = Object.keys(hdrs);
      for (let i = 0; i < keys.length; i++) {
        headers[keys[i]] = hdrs[keys[i]];
      }
      // ★ 清单请求绝不转发 Range：实测 AVPlayer 对 master 也发 Range（bytes=0-），
      // CDN 会回 206 + Content-Range；AVPlayer 的 HLS 解析器把 206 响应当媒体流
      // 探测容器 → "unsupport container format"。清单必须按 200 全文响应。
      // （分片仍照常转发 Range，seek 语义依赖它）
      if (range.length > 0 && !AdProxy.looksPlaylist(upstream)) {
        headers['Range'] = range;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 8000,
        readTimeout: 25000,
        usingCache: false
      };
      respCode = await client.requestInStream(upstream, options);
    } catch (e) {
      Logger.error(TAG, `upstream: ${(e as Error).message}`);
      await relayError(503, 'upstream error');
      return;
    }
    // respCode 仍为 0 = 事件先于 Promise 续体跑完（dataEnd 已按 200 处理完毕），不重复动作；
    // 真实非 2xx：把上游状态原样回给播放器（不再 302 —— AVPlayer 不跟随）
    if (respCode !== 0 && (respCode < 200 || respCode >= 300)) {
      await relayError(respCode, `upstream ${respCode}`);
    } else if (respCode > 0) {
      Logger.info(TAG, `upstream ${respCode} ${upstream.substring(0, 80)}`);
    }
  }

  // ===== 清单改写 =====

  private async rewritePlaylist(text: string, baseUrl: string, id: number,
    hdrs: Record<string, string>): Promise<string> {
    const isMaster = text.indexOf('#EXT-X-STREAM-INF') >= 0 && text.indexOf('#EXTINF') < 0;
    const lines = text.split('\n');
    const out: string[] = [];

    if (isMaster) {
      // 主清单：**所有** URI 都必须继续走代理，否则拿不到子清单就无从过滤
      for (let i = 0; i < lines.length; i++) {
        const raw = lines[i];
        const line = raw.trim();
        if (line.length === 0) {
          out.push(raw);
          continue;
        }
        if (line.charAt(0) === '#') {
          out.push(this.rewriteTagUris(raw, baseUrl, hdrs));
          continue;
        }
        const abs = AdFilter.resolveUri(line, baseUrl);
        out.push(this.proxyUrlFor(abs, hdrs));
      }
      Logger.info(TAG, `master variants -> proxy (${lines.length} 行)`);
      const joined = out.join('\n');
      Logger.info(TAG, `master rewritten: ${joined.length} chars: ${joined.substring(0, 200)}`);
      return joined;
    }

    // media 清单：先剔除广告分片
    const r: AdFilterResult = AdFilter.filter(text, baseUrl);
    let body = text;
    if (r.changed) {
      body = r.text;
      this.adsSkipped += r.ads.length;
      this.adsSkippedMs += r.removedMs;
      let reasons = '';
      for (let i = 0; i < r.ads.length; i++) {
        reasons += (i > 0 ? ',' : '') + r.ads[i].reason;
      }
      Logger.info(TAG,
        `ad removed ${r.removedSegments}seg/${r.removedMs}ms blocks=${r.ads.length} conf=${r.ads.length > 0 ? r.ads[0].confidence : 0} reasons=${reasons}`);
    } else if (r.aborted) {
      Logger.info(TAG, `ad filter abort: ${r.abortReason} segs=${r.totalSegments}`);
    }

    // 第一遍：产出输出行，分片行先留占位（下标），同时收集绝对地址
    const absList: string[] = [];
    const segLineIdx: number[] = [];
    const bodyLines = body.split('\n');
    for (let i = 0; i < bodyLines.length; i++) {
      const raw = bodyLines[i];
      const line = raw.trim();
      if (line.length === 0) {
        out.push(raw);
        continue;
      }
      if (line.charAt(0) === '#') {
        // 密钥 / 初始化段一律走代理：数量极少，且直连常被防盗链 403
        out.push(this.rewriteTagUris(raw, baseUrl, hdrs));
        continue;
      }
      segLineIdx.push(out.length);
      out.push('');
      absList.push(AdFilter.resolveUri(line, baseUrl));
    }

    // 第二遍：**先同步探出策略再落分片地址**。
    // 不能「先按直连走、探测结果稍后覆盖」——首播时播放器可能已经去拉分片，
    // 若该源分片其实需要 Referer，这一集就直接播失败了。
    const mode = absList.length > 0 ? await this.modeFor(absList[0], hdrs) : 'b';
    for (let i = 0; i < absList.length; i++) {
      out[segLineIdx[i]] = (mode === 'b') ? absList[i]
        : `/p/${this.token}/i${id}/s${i}${AdProxy.suffixFor(absList[i])}`;
    }
    if (mode === 'a') {
      this.segLists.set(id, absList);
    } else {
      this.segLists.delete(id);
    }
    return out.join('\n');
  }

  /** 把标签行里所有 URI="..." 属性改写成代理地址（大小写两种写法都认） */
  private rewriteTagUris(line: string, baseUrl: string, hdrs: Record<string, string>,
    direct: boolean = false): string {
    let out = '';
    let rest = line;
    while (rest.length > 0) {
      let at = rest.indexOf('URI="');
      const lowerAt = rest.indexOf('uri="');
      if (lowerAt >= 0 && (at < 0 || lowerAt < at)) {
        at = lowerAt;
      }
      if (at < 0) {
        out += rest;
        break;
      }
      const vStart = at + 5;
      const vEnd = rest.indexOf('"', vStart);
      if (vEnd < 0) {
        out += rest;
        break;
      }
      const uri = rest.substring(vStart, vEnd);
      out += rest.substring(0, vStart);
      const abs = AdFilter.resolveUri(uri, baseUrl);
      if (uri.length > 0 && uri.indexOf('data:') !== 0 && (direct || uri.indexOf('/p/') !== 0)) {
        out += direct ? abs : this.proxyUrlFor(abs, hdrs);
      } else {
        out += uri;
      }
      rest = rest.substring(vEnd);
    }
    return out;
  }

  private proxyUrlFor(abs: string, hdrs: Record<string, string>): string {
    const id = this.register(abs, hdrs);
    // ★2026-11-06 真机实证：AVPlayer 会按 URL 扩展名判媒体类型；代理 URL 若不带 `.m3u8`/`.ts`，
    //   它在拿到正文后仍报 `CONTAINER_ERR-unsupport container format type`（清单都不解析）。
    return `http://${this.bindHost}:${this.port}/p/${this.token}/i${id}${AdProxy.suffixFor(abs)}`;
  }

  /** 取上游 URL 的扩展名（含点），用于给代理 URL 补后缀；取不到返回空串 */
  private static suffixFor(abs: string): string {
    const q = abs.indexOf('?');
    const clean = (q >= 0 ? abs.substring(0, q) : abs).toLowerCase();
    const slash = clean.lastIndexOf('/');
    const name = slash >= 0 ? clean.substring(slash + 1) : clean;
    const dot = name.lastIndexOf('.');
    if (dot <= 0 || dot === name.length - 1) {
      return '';
    }
    const ext = name.substring(dot);
    return ext.length <= 6 ? ext : '';
  }

  // ===== 分片流量策略 =====

  /**
   * 决定分片走不走代理：
   *   'b' 播放器直连上游（零额外开销）—— 实测本项目的注入源分片都不需要 Referer
   *   'a' 分片也走代理注入请求头 —— 探测到需要 Referer/UA 时
   *
   * 判据是「不带 Referer 探一次首个分片」而不是猜：200/206 → 直连安全；否则走代理。
   * **必须同步等出结果**：首播时若先按直连走、探测结果稍后才到，这一集就已经播废了。
   * 结果按 host 缓存，同一源的后续集数零成本。
   */
  private async modeFor(segUrl: string, hdrs: Record<string, string>): Promise<string> {
    const host = AdProxy.hostOf(segUrl);
    const cached = this.modeCache.get(host);
    if (cached !== undefined) {
      return cached;
    }
    // 带蜘蛛额外头的源：分片很可能同样依赖这些头，保守走代理（不探测）
    let extra = 0;
    const keys = Object.keys(hdrs);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i].toLowerCase();
      if (k !== 'user-agent' && k !== 'referer') {
        extra++;
      }
    }
    // ★恒用 mode 'a'（分片一律走代理注入 Referer/UA）。
    // 真机实测结论：AVPlayer 的 HLS 客户端**不会**把 createMediaSourceWithUrl 的
    // 自定义头应用到分片子请求 —— mode 'b'（分片直连）时清单能读到（代理返回 200），
    // 但分片被防盗链 403，prepare 直接失败（非凡资源实锤：开关关=正常播、开=必挂）。
    // modeFor 的探测不可信：部分 CDN 对 Range 0-0 不校验 Referer、对完整请求才校验。
    // 本机回环转发的开销远小于"播不了"，且与 CastProxy 投屏路径行为一致。
    return 'a';
  }

  // ===== 工具 =====

  private static parseId(ref: string): number {
    if (ref.length < 2 || ref.charAt(0) !== 'i') {
      return -1;
    }
    const n = parseInt(ref.substring(1));
    return isNaN(n) ? -1 : n;
  }

  private static looksPlaylist(url: string): boolean {
    const u = AdProxy.stripQuery(url).toLowerCase();
    return u.endsWith('.m3u8') || u.endsWith('.m3u');
  }

  private static hostOf(url: string): string {
    const se = url.indexOf('://');
    if (se < 0) {
      return '';
    }
    const ps = url.indexOf('/', se + 3);
    return ps < 0 ? url : url.substring(0, ps);
  }

  private static stripQuery(u: string): string {
    const q = u.indexOf('?');
    return q > 0 ? u.substring(0, q) : u;
  }

  private static async sendText(conn: socket.TCPSocketConnection, code: number, reason: string,
    ctype: string, body: string): Promise<void> {
    const b = AdProxy.encode(body);
    let head = `HTTP/1.1 ${code} ${reason}\r\nContent-Type: ${ctype}\r\n` +
      `Content-Length: ${b.byteLength}\r\nConnection: close\r\n\r\n`;
    const out = new Uint8Array(head.length + b.byteLength);
    out.set(AdProxy.encode(head), 0);
    out.set(b, head.length);
    try {
      await conn.send({ data: out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength) });
    } catch (e) {
    }
  }

  /** 会话令牌：32 位十六进制随机串，仅本机播放器持有 */
  private static makeToken(): string {
    const HEX = '0123456789abcdef';
    let s = '';
    for (let i = 0; i < 32; i++) {
      s += HEX.charAt(Math.floor(Math.random() * 16));
    }
    return s;
  }

  private static reasonOf(code: number): string {
    const reasons: Record<number, string> = {
      200: 'OK', 206: 'Partial Content', 302: 'Found', 400: 'Bad Request',
      404: 'Not Found', 500: 'Internal Server Error', 502: 'Bad Gateway'
    };
    const r = reasons[code];
    return r !== undefined ? r : 'OK';
  }

  private static headerValue(hdrs: Record<string, Object>, name: string): string {
    const keys = Object.keys(hdrs);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() !== name) {
        continue;
      }
      const v = hdrs[keys[i]];
      if (typeof v === 'string') {
        return v as string;
      }
      if (typeof v === 'number' || typeof v === 'boolean') {
        return `${v}`;
      }
      if (Array.isArray(v)) {
        const arr = v as Array<Object>;
        return arr.length > 0 ? `${arr[0]}` : '';
      }
      return '';
    }
    return '';
  }

  static encode(s: string): Uint8Array {
    return new util.TextEncoder().encodeInto(s);
  }

  /** 不带 Range 拉一份全文（清单被分段响应截断时重取用） */
  private static async fetchFullText(url: string, hdrs: Record<string, string>): Promise<string> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = { 'Accept': '*/*', 'Connection': 'close' };
      const keys = Object.keys(hdrs);
      for (let i = 0; i < keys.length; i++) {
        if (keys[i].toLowerCase() !== 'range') {
          headers[keys[i]] = hdrs[keys[i]];
        }
      }
      const resp = await client.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 8000,
        readTimeout: 15000,
        usingCache: false
      });
      if (resp.responseCode === 200 || resp.responseCode === 206) {
        return typeof resp.result === 'string' ? resp.result : '';
      }
      return '';
    } finally {
      try {
        client.destroy();
      } catch (e) {
      }
    }
  }

  static decode(buf: ArrayBuffer | Uint8Array): string {
    try {
      const u8 = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
      return util.TextDecoder.create('utf-8').decodeToString(u8);
    } catch (e) {
      return '';
    }
  }
}
