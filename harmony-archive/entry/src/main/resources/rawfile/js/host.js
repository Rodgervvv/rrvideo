/*
 * TVBox 蜘蛛宿主 API（HarmonyOS 原生实现）
 *
 * 由 ArkTS 层在每次 eval 前拼接在脚本顶部。只依赖 js_engine.cpp 暴露的 __native* 原语：
 *   __nativeReq(reqJson) -> respJson      阻塞式 HTTP（JS 线程挂起，ArkTS 主线程发请求）
 *   __nativeLog(level, msg)               日志
 *   __nativeReadFile / __nativeWriteFile / __nativeFileExists
 *   __nativeTimeMs()
 *
 * 对外暴露 Spider 生态约定的全局：req / http / local / console / print / atob / btoa /
 * TextDecoder / TextEncoder / setTimeout / setInterval / pdfa / pdfh / pd / jsp / jq
 */
(function () {
  'use strict';

  // ------------------------------------------------------------ 字节 / 编码工具

  var B64CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  var B64LOOKUP = (function () {
    var t = new Int16Array(256);
    for (var i = 0; i < 256; i++) t[i] = -1;
    for (var j = 0; j < 64; j++) t[B64CHARS.charCodeAt(j)] = j;
    return t;
  })();

  function base64ToBytes(b64) {
    var len = b64.length;
    var pad = 0;
    while (len > 0 && b64.charCodeAt(len - 1) === 61) { len--; pad++; }
    var out = new Uint8Array(((len * 6) >> 3));
    var acc = 0, bits = 0, o = 0;
    for (var i = 0; i < len; i++) {
      var v = B64LOOKUP[b64.charCodeAt(i)];
      if (v < 0) continue;
      acc = (acc << 6) | v;
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out[o++] = (acc >> bits) & 0xff;
      }
    }
    return out.subarray(0, o);
  }

  function bytesToBase64(bytes) {
    var out = '';
    var i = 0;
    var n = bytes.length;
    for (; i + 2 < n; i += 3) {
      var v = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
      out += B64CHARS[(v >> 18) & 63] + B64CHARS[(v >> 12) & 63] + B64CHARS[(v >> 6) & 63] + B64CHARS[v & 63];
    }
    if (i + 1 === n) {
      var v1 = bytes[i] << 16;
      out += B64CHARS[(v1 >> 18) & 63] + B64CHARS[(v1 >> 12) & 63] + '==';
    } else if (i + 2 === n) {
      var v2 = (bytes[i] << 16) | (bytes[i + 1] << 8);
      out += B64CHARS[(v2 >> 18) & 63] + B64CHARS[(v2 >> 12) & 63] + B64CHARS[(v2 >> 6) & 63] + '=';
    }
    return out;
  }

  /** 严格 UTF-8 校验（同时可解码）；非法即判定为非 UTF-8 页面 */
  function utf8Decode(bytes, validateOnly) {
    var out = validateOnly ? null : [];
    var i = 0;
    var n = bytes.length;
    while (i < n) {
      var c = bytes[i++];
      if (c < 0x80) {
        if (out) out.push(c);
        continue;
      }
      var need, cp;
      if ((c & 0xe0) === 0xc0) { need = 1; cp = c & 0x1f; if (c < 0xc2) return null; }
      else if ((c & 0xf0) === 0xe0) { need = 2; cp = c & 0x0f; }
      else if ((c & 0xf8) === 0xf0) { need = 3; cp = c & 0x07; if (c > 0xf4) return null; }
      else return null;
      if (i + need > n) return null;
      for (var k = 0; k < need; k++) {
        var cc = bytes[i++];
        if ((cc & 0xc0) !== 0x80) return null;
        cp = (cp << 6) | (cc & 0x3f);
      }
      if (cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) return null;
      if (out) {
        if (cp > 0xffff) {
          cp -= 0x10000;
          out.push(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
        } else {
          out.push(cp);
        }
      }
    }
    if (out === null) return '';
    var CH = 8192, s = '';
    for (var p = 0; p < out.length; p += CH) {
      s += String.fromCharCode.apply(null, out.slice(p, p + CH));
    }
    return s;
  }

  function utf8Encode(str) {
    var out = [];
    for (var i = 0; i < str.length; i++) {
      var c = str.charCodeAt(i);
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
      else if (c >= 0xd800 && c <= 0xdbff && i + 1 < str.length) {
        var c2 = str.charCodeAt(i + 1);
        if (c2 >= 0xdc00 && c2 <= 0xdfff) {
          var cp = 0x10000 + ((c - 0xd800) << 10) + (c2 - 0xdc00);
          out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
          i++;
          continue;
        }
        out.push(0xef, 0xbf, 0xbd);
      } else if (c >= 0xd800 && c <= 0xdfff) {
        out.push(0xef, 0xbf, 0xbd);
      } else out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return new Uint8Array(out);
  }

  /**
   * 非 UTF-8 页面（GBK/GB2312 等）：转成 %XX%XX 形态字符串。
   * 这是生态约定——gbkTool().decode() 正是消费这种形态（见 js/lib/gbk.js）。
   */
  function percentEncodeBytes(bytes) {
    var out = '';
    for (var i = 0; i < bytes.length; i++) {
      var b = bytes[i];
      if (b >= 0x20 && b < 0x7f && b !== 0x25) out += String.fromCharCode(b);
      else if (b === 0x09 || b === 0x0a || b === 0x0d) out += String.fromCharCode(b);
      else out += '%' + (b < 16 ? '0' : '') + b.toString(16).toUpperCase();
    }
    return out;
  }

  function decodeBody(b64, wantBase64) {
    var bytes = base64ToBytes(b64);
    if (wantBase64) return b64;
    var text = utf8Decode(bytes);
    if (text !== null) return text;
    return percentEncodeBytes(bytes);
  }

  // ------------------------------------------------------------ HTTP

  function formEncode(data) {
    if (typeof data === 'string') return data;
    var parts = [];
    for (var k in data) {
      if (!Object.prototype.hasOwnProperty.call(data, k)) continue;
      parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(data[k]));
    }
    return parts.join('&');
  }

  /**
   * 底层 HTTP。返回 {ok, status, headers, content, url}
   * buffer===2 时 content 为 base64 原文。
   */
  globalThis.http = function (url, options) {
    options = options || {};
    var method = (options.method || 'GET').toUpperCase();
    var headers = options.headers || {};
    var body = '';
    if (typeof options.body === 'string') body = options.body;
    else if (options.body && typeof options.body === 'object') body = formEncode(options.body);
    else if (typeof options.data === 'string') body = options.data;
    else if (options.data && typeof options.data === 'object') body = formEncode(options.data);

    var reqObj = {
      url: String(url),
      method: method,
      headers: headers,
      body: body,
      timeout: options.timeout || 15000,
      redirect: options.redirect === 0 || options.redirect === false ? false : true,
      buffer: options.buffer === 2 || options.toBase64 ? 2 : 0
    };

    var resp;
    try {
      resp = JSON.parse(globalThis.__nativeReq(JSON.stringify(reqObj)));
    } catch (e) {
      return { ok: false, status: 0, headers: {}, content: '', url: url, error: String(e && e.message || e) };
    }

    if (!resp.ok) {
      return {
        ok: false,
        status: resp.status || 0,
        headers: resp.headers || {},
        content: '',
        url: resp.url || url,
        error: resp.error || 'request failed'
      };
    }
    return {
      ok: true,
      status: resp.status || 200,
      headers: resp.headers || {},
      content: decodeBody(resp.body || '', reqObj.buffer === 2),
      url: resp.url || url
    };
  };

  /** Spider 生态的 req()：同步返回 {content, headers} */
  globalThis.req = function (url, options) {
    options = options || {};
    var r = globalThis.http(url, options);
    return { content: r.content, headers: r.headers, status: r.status, ok: r.ok, url: r.url };
  };

  globalThis.post = function (url, options) {
    options = options || {};
    options.method = 'POST';
    return globalThis.req(url, options);
  };

  // ------------------------------------------------------------ URL 工具

  /**
   * 宿主级 URL 拼接（TVBox 由 Java 侧注入，这里用纯 JS 等价实现）。
   * drpy2 的 urljoin() 就是本函数的包装，规则脚本大量依赖它。
   */
  globalThis.joinUrl = function (base, rel) {
    base = (base === undefined || base === null) ? '' : String(base);
    rel = (rel === undefined || rel === null) ? '' : String(rel);
    if (!rel) return base;
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(rel)) return rel;  // 已是绝对 URL
    var m = base.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^\/?#]*)([^?#]*)/);
    if (!m) return rel;
    var origin = m[1];
    var path = m[2] || '';
    if (rel.indexOf('//') === 0) {  // 协议相对
      var pm = base.match(/^[a-zA-Z][a-zA-Z0-9+.-]*:/);
      return (pm ? pm[0] : 'https:') + rel;
    }
    if (rel.charAt(0) === '/') return origin + rel;
    var dir = path.replace(/[^\/]*$/, '');
    var parts = (dir + rel).split('/');
    var out = [];
    for (var i = 0; i < parts.length; i++) {
      var seg = parts[i];
      if (seg === '' || seg === '.') continue;
      if (seg === '..') { if (out.length) out.pop(); continue; }
      out.push(seg);
    }
    return origin + '/' + out.join('/');
  };

  /** 播放地址代理：本机播放器自带请求头能力（media.createMediaSourceWithUrl），无需重写 */
  globalThis.getProxyUrl = function (url) { return url; };

  // ------------------------------------------------------------ 日志

  function toLogText(a) {
    if (typeof a === 'string') return a;
    if (a === null || a === undefined) return String(a);
    try { return JSON.stringify(a); } catch (e) { return String(a); }
  }

  globalThis.print = function () {
    var parts = [];
    for (var i = 0; i < arguments.length; i++) parts.push(toLogText(arguments[i]));
    globalThis.__nativeLog('info', parts.join(' '));
  };

  function mkLog(level) {
    return function () {
      var parts = [];
      for (var i = 0; i < arguments.length; i++) parts.push(toLogText(arguments[i]));
      globalThis.__nativeLog(level, parts.join(' '));
    };
  }

  globalThis.console = {
    log: mkLog('info'),
    info: mkLog('info'),
    debug: mkLog('debug'),
    warn: mkLog('warn'),
    error: mkLog('error')
  };
  globalThis.log = globalThis.console.log;

  // ------------------------------------------------------------ 持久化缓存

  globalThis.local = (function () {
    var storePath = globalThis.__filesDir + '/spider_store.json';
    var cache = null;
    function load() {
      if (cache !== null) return cache;
      var raw = null;
      try { raw = globalThis.__nativeReadFile(storePath); } catch (e) { raw = null; }
      try { cache = raw ? JSON.parse(raw) : {}; } catch (e) { cache = {}; }
      if (cache === null || typeof cache !== 'object' || Array.isArray(cache)) cache = {};
      return cache;
    }
    function save() {
      try { globalThis.__nativeWriteFile(storePath, JSON.stringify(cache)); } catch (e) { /* 忽略写入失败 */ }
    }
    return {
      get: function (key, def) {
        var c = load();
        var v = c[key];
        if (v === undefined || v === null) return def === undefined ? '' : def;
        return v;
      },
      set: function (key, value) {
        var c = load();
        c[key] = value;
        save();
      },
      del: function (key) {
        var c = load();
        if (key in c) { delete c[key]; save(); }
      },
      keys: function () { return Object.keys(load()); },
      clear: function () { cache = {}; save(); }
    };
  })();

  // ------------------------------------------------------------ 定时器（确定性泵）

  var NEXT_TIMER_ID = 1;
  var TIMERS = [];

  globalThis.setTimeout = function (fn, ms) {
    var id = NEXT_TIMER_ID++;
    TIMERS.push({ id: id, fn: fn, at: Date.now() + (ms || 0), interval: 0 });
    return id;
  };
  globalThis.setInterval = function (fn, ms) {
    var id = NEXT_TIMER_ID++;
    TIMERS.push({ id: id, fn: fn, at: Date.now() + (ms || 0), interval: Math.max(ms || 1, 1) });
    return id;
  };
  globalThis.clearTimeout = function (id) {
    for (var i = 0; i < TIMERS.length; i++) if (TIMERS[i].id === id) { TIMERS.splice(i, 1); return; }
  };
  globalThis.clearInterval = globalThis.clearTimeout;

  /** 由 native 在每次 job 队列排空后调用；返回是否还有待执行定时器 */
  globalThis.__pumpTimers = function () {
    if (TIMERS.length === 0) return false;
    var due = TIMERS.filter(function (t) { return t.at <= Date.now(); });
    var pending = 0;
    for (var i = 0; i < TIMERS.length; i++) if (TIMERS[i].at > Date.now()) pending++;
    for (var j = 0; j < due.length; j++) {
      var t = due[j];
      if (t.interval) t.at = Date.now() + t.interval;
      else globalThis.clearTimeout(t.id);
      try { t.fn(); } catch (e) { globalThis.console.error('timer callback error: ' + (e && e.message || e)); }
    }
    return pending > 0 || TIMERS.length > 0;
  };

  // ------------------------------------------------------------ 兼容 shim

  globalThis.btoa = function (s) { return bytesToBase64(utf8Encode(String(s))); };
  globalThis.atob = function (s) {
    var bytes = base64ToBytes(String(s));
    var out = '';
    for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
    return out;
  };

  if (typeof globalThis.TextEncoder !== 'function') {
    globalThis.TextEncoder = function () {};
    globalThis.TextEncoder.prototype.encode = function (s) { return utf8Encode(String(s)); };
  }
  if (typeof globalThis.TextDecoder !== 'function') {
    globalThis.TextDecoder = function (label) { this.encoding = (label || 'utf-8').toLowerCase(); };
    globalThis.TextDecoder.prototype.decode = function (buf) {
      var bytes = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
      var text = utf8Decode(bytes);
      return text === null ? percentEncodeBytes(bytes) : text;
    };
  }

  globalThis.__bytesToBase64 = bytesToBase64;
  globalThis.__base64ToBytes = base64ToBytes;
  globalThis.__utf8Decode = utf8Decode;
  globalThis.__utf8Encode = utf8Encode;

  // 纯 JS 环境没有的 os 模块：给出明确错误而不是静默错值
  if (typeof globalThis.os === 'undefined') {
    globalThis.os = {
      open: function () { throw new Error('os.open is not available on HarmonyOS runtime'); },
      read: function () { throw new Error('os.read is not available on HarmonyOS runtime'); },
      close: function () { return 0; }
    };
  }

  // ------------------------------------------------------------ cat.js 懒加载（pdfa/pdfh/pd 等旧式全局）

  var catPromise = null;
  globalThis.__loadCat = function () {
    if (!catPromise) {
      catPromise = import('assets://js/lib/cat.js').then(function (m) {
        globalThis.CAT = m;
        return m;
      });
    }
    return catPromise;
  };
  globalThis.__loadCat();

  function requireCat(name) {
    if (!globalThis.CAT) {
      throw new Error('cat.js not loaded yet; use `import {html} from "assets://js/lib/cat.js"` instead of global ' + name);
    }
    return globalThis.CAT;
  }

  globalThis.pdfh = function (html, rule, base) {
    return requireCat('pdfh').html.pdfh(html, rule, base);
  };
  globalThis.pdfa = function (html, rule, base) {
    return requireCat('pdfa').html.pdfa(html, rule, base);
  };
  globalThis.pd = function (html, rule, base) {
    return requireCat('pd').html.pdfh(html, rule, base);
  };
})();
