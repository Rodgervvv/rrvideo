import http from '@ohos.net.http';
import { socket, connection } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { Logger } from '../common/Logger';
import { AdFilter } from '../common/AdFilter';
import { AppState } from '../model/AppState';

const TAG: string = 'CastProxy';
const SEND_CHUNK: number = 512 * 1024; // 回发给电视的单块上限
const MAX_PLAYLIST_CHARS: number = 4 * 1024 * 1024; // 播放列表累积上限（防异常大响应）
const SNIFF_BYTES: number = 16; // #EXTM3U 魔数判定所需最小字节数（含 BOM 余量）

/**
 * 投屏本地 HTTP 代理（防盗链源兼容）：
 *   电视 → http://手机IP:端口/s/<短引用>?h=<头集id> → 本代理按头集注入 Referer/UA 拉上游 → 回发
 * - **流式转发**：requestInStream 边收边发，起播延迟只含首块到达时间（不再整段缓冲，
 *   也没有上游响应大小上限）；仅前 16 字节用于判型。
 * - 播放列表：#EXTM3U 魔数嗅探判定（不依赖 Content-Type/后缀），分片/子列表 URI
 *   与 #EXT-X-KEY/#EXT-X-MAP 的 URI 属性全部重写为代理地址。
 * - 短引用：URL 压成 i<十进制id>（hex 会把长度翻倍，token 长链可能超出电视 URI 上限），
 *   hex 形式继续兼容。
 * - Range 透传（206/Content-Range，电视拖进度条依赖）；上游未带 Content-Length 时
 *   对电视走 chunked。
 * - 仅本机局域网可达；随投屏会话启停。
 */
export class CastProxy {
  private server: socket.TCPSocketServer | null = null;
  private port: number = 0;
  private lanIp: string = '';
  private headerSets: Record<string, string>[] = [];
  // 短引用映射（会话内有效；stop() 清空）
  private urlIds: Map<string, number> = new Map<string, number>();
  private idUrls: Map<number, string> = new Map<number, string>();
  private nextUrlId: number = 1;

  isRunning(): boolean {
    return this.server !== null && this.port > 0 && this.lanIp.length > 0;
  }

  async start(): Promise<boolean> {
    if (this.isRunning()) {
      return true;
    }
    await this.stop();
    const ip = CastProxy.detectLanIp();
    if (ip.length === 0) {
      Logger.error(TAG, 'no lan ip');
      return false;
    }
    const srv = socket.constructTCPSocketServerInstance();
    try {
      await srv.listen({ address: '0.0.0.0', port: 0, family: 1 });
      const addr = await srv.getLocalAddress();
      this.port = addr.port !== undefined ? addr.port : 0;
    } catch (e) {
      Logger.error(TAG, `listen fail: ${(e as Error).message}`);
      return false;
    }
    if (this.port <= 0) {
      return false;
    }
    this.server = srv;
    this.lanIp = ip;
    srv.on('connect', (conn: socket.TCPSocketConnection) => {
      this.handle(conn);
    });
    Logger.info(TAG, `proxy up: ${this.lanIp}:${this.port}`);
    return true;
  }

  stop(): void {
    const srv = this.server;
    this.server = null;
    this.port = 0;
    this.headerSets = [];
    this.urlIds.clear();
    this.idUrls.clear();
    this.nextUrlId = 1;
    if (srv !== null) {
      try {
        srv.off('connect');
        srv.close();
      } catch (e) {
        Logger.info(TAG, `close: ${(e as Error).message}`);
      }
    }
  }

  // 生成供电视播放的代理地址（referer/ua 复用本机播放头策略）
  async urlFor(url: string, referer: string, ua: string): Promise<string> {
    const ok = await this.start();
    if (!ok) {
      return url; // 代理起不来：退回直链（行为等同未开启兼容）
    }
    const hdrs: Record<string, string> = {};
    if (referer.length > 0) {
      hdrs['Referer'] = referer;
    }
    if (ua.length > 0) {
      hdrs['User-Agent'] = ua;
    }
    let id = -1;
    for (let i = 0; i < this.headerSets.length; i++) {
      const h = this.headerSets[i];
      if (h['Referer'] === hdrs['Referer'] && h['User-Agent'] === hdrs['User-Agent']) {
        id = i;
        break;
      }
    }
    if (id < 0) {
      this.headerSets.push(hdrs);
      id = this.headerSets.length - 1;
    }
    return `http://${this.lanIp}:${this.port}/s/${this.shortRef(url)}?h=${id}`;
  }

  // ===== 电视侧连接处理 =====

  private handle(conn: socket.TCPSocketConnection): void {
    let buf: string = '';
    let started: boolean = false;
    // 30s 没发出完整请求就断开（半开连接不清理会慢慢堆积）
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
      buf += CastProxy.decode(v.message);
      const idx = buf.indexOf('\r\n\r\n');
      if (idx < 0) {
        if (buf.length > 16384) {
          clearTimeout(idleTimer);
          conn.close();
        }
        return;
      }
      started = true;
      clearTimeout(idleTimer);
      this.serve(conn, buf.substring(0, idx)).catch((e: Error) => {
        Logger.error(TAG, `serve: ${e.message}`);
        try {
          conn.close();
        } catch (e2) {
        }
      });
    });
    conn.on('error', (e: Error) => {
      clearTimeout(idleTimer);
      Logger.info(TAG, `conn err: ${e.message}`);
    });
    conn.on('close', () => {
      clearTimeout(idleTimer);
    });
  }

  private async serve(conn: socket.TCPSocketConnection, head: string): Promise<void> {
    const lines = head.split('\r\n');
    const parts = lines[0].split(' ');
    if (parts.length < 2 || parts[0] !== 'GET') {
      await CastProxy.sendText(conn, 400, 'Bad Request', 'text/plain', 'only GET');
      return;
    }
    const target = parts[1];
    let range = '';
    let hdrId = '0';
    for (let i = 1; i < lines.length; i++) {
      const line = lines[i];
      const ci = line.indexOf(':');
      if (ci <= 0) {
        continue;
      }
      const k = line.substring(0, ci).trim().toLowerCase();
      const val = line.substring(ci + 1).trim();
      if (k === 'range') {
        range = val;
      }
    }
    // 路径: /s/<ref>?h=<id>（ref = i<十进制id> 短引用，或 hex 兼容形式）
    if (target.indexOf('/s/') !== 0) {
      await CastProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'not found');
      return;
    }
    const q = target.indexOf('?');
    const ref = q > 0 ? target.substring(3, q) : target.substring(3);
    if (q > 0) {
      const query = target.substring(q + 1);
      const hi = query.indexOf('h=');
      if (hi >= 0) {
        hdrId = query.substring(hi + 2);
      }
    }
    const url = this.resolveRef(ref);
    if (url.length === 0) {
      await CastProxy.sendText(conn, 404, 'Not Found', 'text/plain', 'stale ref');
      return;
    }
    const idNum = parseInt(hdrId);
    const hdrSet: Record<string, string> | null =
      (!isNaN(idNum) && idNum >= 0 && idNum < this.headerSets.length) ? this.headerSets[idNum] : null;
    const urlLooksPlaylist = CastProxy.stripQuery(url).toLowerCase().endsWith('.m3u8') ||
      CastProxy.stripQuery(url).toLowerCase().endsWith('.m3u');

    // ---- 流式转发管线：判型需要先缓冲 SNIFF_BYTES，其余边收边发 ----
    const client = http.createHttp();
    let respCode = 0;
    let connClosed = false;
    let headerSent = false;
    let decided = false;
    let isPlaylist = false;
    let playlistText = '';
    let pending: ArrayBuffer[] = [];
    let pendingBytes = 0;
    let contentLength = -1; // -1 = 上游未给（对电视走 chunked）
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
    const sendHead = async (code: number, ctypeOut: string, crangeOut: string, len: number): Promise<void> => {
      if (headerSent || connClosed) {
        return;
      }
      let h = `HTTP/1.1 ${code} ${CastProxy.reasonOf(code)}\r\n` +
        `Content-Type: ${ctypeOut}\r\n`;
      if (len >= 0) {
        h += `Content-Length: ${len}\r\n`;
      } else {
        h += `Transfer-Encoding: chunked\r\n`;
      }
      h += `Accept-Ranges: bytes\r\n` +
        `transferMode.dlna.org: Streaming\r\n` +
        `contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n`;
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
      const pre = CastProxy.encode(`${n.toString(16)}\r\n`);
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
        ctype = CastProxy.headerValue(rec, 'content-type');
        crange = CastProxy.headerValue(rec, 'content-range');
        const cl = CastProxy.headerValue(rec, 'content-length');
        const n = parseInt(cl);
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
        // await requestInStream 尚未返回：先缓冲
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
        const headText = CastProxy.decode(pending[0].slice(0, SNIFF_BYTES));
        decided = true;
        isPlaylist = headText.indexOf('#EXTM3U') >= 0;
        if (isPlaylist) {
          for (const p of pending) {
            if (playlistText.length < MAX_PLAYLIST_CHARS) {
              playlistText += CastProxy.decode(p);
            }
          }
          pending = [];
          return;
        }
        // 媒体流：立即回响应头（先 flush 判型期间缓冲的字节）
        writeChain = writeChain.then(async () => {
          await sendHead(respCode, ctype.length > 0 ? ctype : 'application/octet-stream', crange, contentLength);
          for (const p of pending) {
            await forward(p);
          }
          pending = [];
        }).catch(fail);
        return;
      }
      if (isPlaylist) {
        if (playlistText.length < MAX_PLAYLIST_CHARS) {
          playlistText += CastProxy.decode(data);
        }
        return;
      }
      writeChain = writeChain.then(() => {
        return forward(data);
      }).catch(fail);
    });
    client.on('dataEnd', () => {
      writeChain = writeChain.then(async () => {
        if (respCode < 200 || respCode >= 300) {
          closeConn();
          return;
        }
        if (!decided) {
          // 小响应（含空体）到这里才判型
          if (pending.length > 0) {
            const headText = CastProxy.decode(pending[0].slice(0, SNIFF_BYTES));
            isPlaylist = headText.indexOf('#EXTM3U') >= 0 || urlLooksPlaylist;
          } else {
            isPlaylist = urlLooksPlaylist;
          }
          decided = true;
        }
        if (isPlaylist) {
          // dataReceive 已累积过的话 pending 为空，此处补齐小响应的字节
          for (const p of pending) {
            if (playlistText.length < MAX_PLAYLIST_CHARS) {
              playlistText += CastProxy.decode(p);
            }
          }
          pending = [];
          const rewritten = this.rewritePlaylist(playlistText, url, hdrId);
          const out = CastProxy.encode(rewritten);
          const outCt = ctype.toLowerCase().indexOf('mpegurl') >= 0
            ? ctype : 'application/vnd.apple.mpegurl';
          await sendHead(respCode, outCt, crange, out.byteLength);
          await sendRaw(out.buffer.slice(out.byteOffset, out.byteOffset + out.byteLength));
        } else if (!headerSent) {
          await sendHead(respCode, ctype.length > 0 ? ctype : 'application/octet-stream', crange, 0);
        } else if (contentLength < 0) {
          await conn.send({ data: '0\r\n\r\n' }); // 收尾 chunked
        }
        closeConn();
      }).catch(fail).then(() => {
        try {
          client.destroy();
        } catch (e) {
        }
      });
    });

    // 拉上游
    try {
      const headers: Record<string, string> = {
        'Accept': '*/*',
        'Connection': 'close'
      };
      if (hdrSet !== null) {
        const keys = Object.keys(hdrSet);
        for (let i = 0; i < keys.length; i++) {
          headers[keys[i]] = hdrSet[keys[i]];
        }
      }
      if (range.length > 0) {
        headers['Range'] = range;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 8000,
        readTimeout: 25000,
        usingCache: false
      };
      respCode = await client.requestInStream(url, options);
    } catch (e) {
      fail();
      Logger.error(TAG, `upstream: ${(e as Error).message} ${url.substring(0, 80)}`);
      if (!connClosed) {
        await CastProxy.sendText(conn, 502, 'Bad Gateway', 'text/plain', 'upstream error');
      }
      return;
    }
    if (respCode < 200 || respCode >= 300) {
      Logger.info(TAG, `upstream ${respCode} ${url.substring(0, 80)}`);
      try {
        client.destroy(); // 错误响应不取 body
      } catch (e) {
      }
      if (!connClosed) {
        await CastProxy.sendText(conn, respCode === 0 ? 502 : respCode, 'Upstream Error',
          'text/plain', `upstream ${respCode}`);
      }
    }
  }

  // 播放列表分片/子列表 URL 重写为代理地址（递归拉取自然生效）
  private rewritePlaylist(text: string, baseUrl: string, hdrId: string): string {
    // 先剔除 CDN 插播的广告分片（与本机播放共用同一套识别引擎，保证语义一致）。
    // 主清单会被 AdFilter 直接 abort 并原样返回；任何异常也原样返回 —— 投屏不受影响。
    let body = text;
    try {
      if (AppState.adSkip()) {
        const r = AdFilter.filter(text, baseUrl);
        if (r.changed) {
          body = r.text;
          Logger.info(TAG, `ad removed ${r.removedSegments}seg/${r.removedMs}ms blocks=${r.ads.length}`);
        }
      }
    } catch (e) {
      Logger.error(TAG, `ad filter: ${(e as Error).message}`);
    }
    const lines = body.split('\n');
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const raw = lines[i];
      const line = raw.trim();
      if (line.length === 0) {
        out.push(raw);
        continue;
      }
      if (line.startsWith('#')) {
        // 标签行：#EXT-X-KEY / #EXT-X-MAP / #EXT-X-I-FRAME-STREAM-INF 等的 URI 属性
        // 也要走代理（密钥/初始化段直连源站会被防盗链 403）
        out.push(this.rewriteTagUris(raw, baseUrl, hdrId));
        continue;
      }
      const abs = CastProxy.resolveUri(line, baseUrl);
      out.push(`/s/${this.shortRef(abs)}?h=${hdrId}`);
    }
    return out.join('\n');
  }

  // 重写标签行内所有 URI="..." 属性（大小写两种写法都认）
  private rewriteTagUris(line: string, baseUrl: string, hdrId: string): string {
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
      if (uri.length > 0 && uri.indexOf('/s/') !== 0 && !uri.startsWith('data:')) {
        const abs = CastProxy.resolveUri(uri, baseUrl);
        out += `http://${this.lanIp}:${this.port}/s/${this.shortRef(abs)}?h=${hdrId}`;
      } else {
        out += uri;
      }
      rest = rest.substring(vEnd); // 保留闭引号，继续找下一个属性
    }
    return out;
  }

  // ===== 短引用 =====

  // hex 会把 URL 长度翻倍，token 化长链可能超出部分电视的 URI 长度上限；
  // 会话内映射表把 URL 压成 i<十进制id>（'i' 不是 hex 字符，两种形式无歧义）
  private shortRef(url: string): string {
    const existing = this.urlIds.get(url);
    if (existing !== undefined) {
      return `i${existing}`;
    }
    const id = this.nextUrlId;
    this.nextUrlId++;
    this.urlIds.set(url, id);
    this.idUrls.set(id, url);
    return `i${id}`;
  }

  private resolveRef(ref: string): string {
    if (ref.length === 0) {
      return '';
    }
    if (ref.charAt(0) === 'i') {
      const id = parseInt(ref.substring(1));
      if (isNaN(id)) {
        return '';
      }
      const u = this.idUrls.get(id);
      return u === undefined ? '' : u;
    }
    return CastProxy.hexDecode(ref);
  }

  // ===== 响应工具 =====

  private static async sendText(conn: socket.TCPSocketConnection, code: number, reason: string,
    ctype: string, body: string): Promise<void> {
    const b = CastProxy.encode(body);
    await CastProxy.sendBytes(conn, code, ctype, b, '', b.byteLength, reason);
  }

  private static async sendBytes(conn: socket.TCPSocketConnection, code: number, ctype: string,
    body: Uint8Array, contentRange: string, totalLen: number, reason: string = ''): Promise<void> {
    let rs = reason;
    if (rs.length === 0) {
      rs = CastProxy.reasonOf(code);
    }
    let head = `HTTP/1.1 ${code} ${rs}\r\n` +
      `Content-Type: ${ctype}\r\n` +
      `Content-Length: ${body.byteLength}\r\n` +
      `Accept-Ranges: bytes\r\n` +
      `transferMode.dlna.org: Streaming\r\n` +
      `contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n`;
    if (contentRange.length > 0) {
      head += `Content-Range: ${contentRange}\r\n`;
    }
    head += 'Connection: close\r\n\r\n';
    try {
      await conn.send({ data: head });
      // 分块回发（大分片避免单次 send 过大）
      let off = 0;
      const total = body.byteLength;
      while (off < total) {
        const end = Math.min(off + SEND_CHUNK, total);
        const slice = body.buffer.slice(body.byteOffset + off, body.byteOffset + end);
        await conn.send({ data: slice });
        off = end;
      }
      conn.close();
    } catch (e) {
      Logger.info(TAG, `send: ${(e as Error).message}`);
      try {
        conn.close();
      } catch (e2) {
      }
    }
  }

  private static reasonOf(code: number): string {
    const reasons: Record<number, string> = {
      200: 'OK', 206: 'Partial Content', 400: 'Bad Request', 403: 'Forbidden',
      404: 'Not Found', 500: 'Internal Server Error', 502: 'Bad Gateway'
    };
    const r = reasons[code];
    return r !== undefined ? r : 'OK';
  }

  // 响应头取值（键大小写不敏感；值可能是数组——ohos http 对重复头会返回数组）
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

  // ===== 工具 =====

  private static stripQuery(u: string): string {
    const q = u.indexOf('?');
    return q > 0 ? u.substring(0, q) : u;
  }

  // 相对 URI → 绝对（基于播放列表自身地址）
  static resolveUri(uri: string, baseUrl: string): string {
    if (uri.startsWith('http://') || uri.startsWith('https://')) {
      return uri;
    }
    const schemeEnd = baseUrl.indexOf('://');
    if (schemeEnd < 0) {
      return uri;
    }
    const pathStart = baseUrl.indexOf('/', schemeEnd + 3);
    const origin = pathStart < 0 ? baseUrl : baseUrl.substring(0, pathStart);
    if (uri.startsWith('/')) {
      return origin + uri;
    }
    const base = CastProxy.stripQuery(baseUrl);
    const dir = base.substring(0, base.lastIndexOf('/') + 1);
    return dir + uri;
  }

  static isPrivateV4(addr: string): boolean {
    if (addr.indexOf(':') >= 0) {
      return false;
    }
    if (addr.startsWith('192.168.') || addr.startsWith('10.')) {
      return true;
    }
    const parts = addr.split('.');
    if (parts.length === 4 && parts[0] === '172') {
      const n = parseInt(parts[1]);
      return n >= 16 && n <= 31;
    }
    return false;
  }

  private static detectLanIp(): string {
    try {
      const handle = connection.getDefaultNetSync();
      const props = connection.getConnectionPropertiesSync(handle);
      const list = props.linkAddresses;
      for (let i = 0; i < list.length; i++) {
        const a = list[i].address.address;
        if (CastProxy.isPrivateV4(a)) {
          return a;
        }
      }
    } catch (e) {
      Logger.error(TAG, `lan ip: ${(e as Error).message}`);
    }
    return '';
  }

  // hex 编解码（URL 查询参数安全，无依赖）
  static hexEncode(s: string): string {
    const b = CastProxy.encode(s);
    let out = '';
    const HEX = '0123456789abcdef';
    for (let i = 0; i < b.length; i++) {
      const v = b[i];
      out += HEX.charAt((v >> 4) & 0xf) + HEX.charAt(v & 0xf);
    }
    return out;
  }

  static hexDecode(h: string): string {
    if (h.length === 0 || h.length % 2 !== 0) {
      return '';
    }
    const bytes = new Uint8Array(h.length / 2);
    for (let i = 0; i < bytes.length; i++) {
      const n = parseInt(h.substring(i * 2, i * 2 + 2), 16);
      if (isNaN(n)) {
        return '';
      }
      bytes[i] = n;
    }
    return CastProxy.decode(bytes.buffer as ArrayBuffer);
  }

  static encode(s: string): Uint8Array {
    return new util.TextEncoder().encodeInto(s);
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
