import jspider from 'libjspider.so';
import http from '@ohos.net.http';
import util from '@ohos.util';
import fs from '@ohos.file.fs';
import { common } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { Logger } from '../common/Logger';

const TAG: string = 'JsBridge';

/** JS 侧发起的请求（由 host.js 组装） */
interface SpiderReq {
  url: string;
  method?: string;
  headers?: Record<string, string>;
  body?: string;
  timeout?: number;
  redirect?: boolean;
  buffer?: number;
}

/** 回给 JS 的响应：body 为 base64，解码策略由 host.js 决定（UTF-8 / %XX 字节串） */
interface SpiderResp {
  ok: boolean;
  status: number;
  headers: Record<string, string>;
  body: string;
  url: string;
  error?: string;
}

interface PendingEval {
  resolve: (v: string) => void;
  reject: (e: Error) => void;
  timer: number;
}

/** 待派发的 JS 任务 */
interface QueuedJob {
  code: string;
  filename: string;
  timeoutMs: number;
  resolve: (v: string) => void;
  reject: (e: Error) => void;
}

/**
 * QuickJS 蜘蛛引擎的 ArkTS 宿主。
 *
 * 分工：原生侧负责 VM/线程/模块加载；本类负责网络与资源落地——
 * 因为只有 ArkTS 侧才有 net.http（含 TLS、重定向、代理）。
 */
export class JsBridge {
  private static ready: boolean = false;
  private static prelude: string = '';
  private static filesDir: string = '';
  private static pending: Map<string, PendingEval> = new Map<string, PendingEval>();
  private static b64: util.Base64Helper = new util.Base64Helper();
  // JS 线程单线程串行：任务排队执行，保证 init/规则状态不被并发调用互相覆盖
  private static queue: QueuedJob[] = [];
  private static busy: boolean = false;

  static isReady(): boolean {
    return JsBridge.ready;
  }

  /** 初始化：落地内置库 → 配置原生引擎 → 注册回调 */
  static init(ctx: common.Context): void {
    if (JsBridge.ready) {
      return;
    }
    try {
      JsBridge.filesDir = ctx.filesDir;
      JsBridge.deployAssets(ctx);
      jspider.configure(ctx.filesDir, ctx.cacheDir);
      jspider.setSinks(
        (id: string, reqJson: string) => {
          JsBridge.onHttp(id, reqJson);
        },
        (level: string, msg: string) => {
          if (level === 'error' || level === 'warn') {
            Logger.error(TAG, `[spider] ${msg}`);
          } else {
            Logger.info(TAG, `[spider] ${msg}`);
          }
        },
        (taskId: string, resultJson: string) => {
          JsBridge.onDone(taskId, resultJson);
        }
      );
      JsBridge.ready = true;
      Logger.info(TAG, 'js engine bridge ready');
    } catch (e) {
      Logger.error(TAG, `init failed: ${(e as Error).message}`);
    }
  }

  /**
   * 把 rawfile 里的 js 库落到沙箱：assets://js/lib/x.js → <filesDir>/assets/js/lib/x.js
   * 只在内置文件缺失或大小变化时重写，避免每次启动都写 1MB+。
   */
  private static deployAssets(ctx: common.Context): void {
    const mgr: resourceManager.ResourceManager = ctx.resourceManager;
    // 落地根 = <filesDir>/assets/js：与原生模块加载器一致
    // （assets://js/lib/x.js → <filesDir>/assets/js/lib/x.js，见 js_engine.cpp FetchModule）
    JsBridge.copyDir(mgr, 'js', `${ctx.filesDir}/assets/js`);
    JsBridge.prelude = JsBridge.readRawText(mgr, 'js/host.js');
    if (JsBridge.prelude.length === 0) {
      throw new Error('host.js missing in rawfile');
    }
  }

  private static copyDir(mgr: resourceManager.ResourceManager, rawDir: string, dstRoot: string): void {
    let names: string[] = [];
    try {
      try {
        names = mgr.getRawFileListSync(`${rawDir}/`);
      } catch (e1) {
        names = mgr.getRawFileListSync(rawDir);
      }
    } catch (e) {
      Logger.error(TAG, `list rawfile ${rawDir} failed: ${(e as Error).message}`);
      return;
    }
    for (const name of names) {
      const rawPath: string = `${rawDir}/${name}`;
      const dstPath: string = `${dstRoot}/${name}`;
      // 子目录递归落地。★不能拿"内容读取失败"探目录——此前平铺实现把 js/lib
      // 当文件读，真机上整个内置库（cat.js/cheerio 等）从未落地过（离线测试台
      // 不走这条路径，掩盖了它）
      let sub: string[] | null = null;
      try {
        sub = mgr.getRawFileListSync(`${rawPath}/`);
      } catch (e) {
        sub = null;
      }
      if (sub !== null && sub.length > 0) {
        JsBridge.ensureDir(dstPath);
        JsBridge.copyDir(mgr, rawPath, dstPath);
        continue;
      }
      try {
        const content: Uint8Array = mgr.getRawFileContentSync(rawPath);
        if (JsBridge.sameFile(dstPath, content.byteLength)) {
          continue;
        }
        const slash: number = dstPath.lastIndexOf('/');
        if (slash > 0) {
          JsBridge.ensureDir(dstPath.substring(0, slash));
        }
        const file = fs.openSync(dstPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, content.buffer as ArrayBuffer);
        fs.closeSync(file);
      } catch (e) {
        Logger.error(TAG, `deploy ${rawPath} failed: ${(e as Error).message}`);
      }
    }
  }

  private static sameFile(path: string, size: number): boolean {
    try {
      if (!fs.accessSync(path)) {
        return false;
      }
      return fs.statSync(path).size === size;
    } catch (e) {
      return false;
    }
  }

  private static ensureDir(path: string): void {
    try {
      if (!fs.accessSync(path)) {
        fs.mkdirSync(path, true);
      }
    } catch (e) {
      // 目录已存在或并发创建，忽略
    }
  }

  private static readRawText(mgr: resourceManager.ResourceManager, path: string): string {
    try {
      const bytes: Uint8Array = mgr.getRawFileContentSync(path);
      return util.TextDecoder.create('utf-8').decodeToString(bytes);
    } catch (e) {
      Logger.error(TAG, `read rawfile ${path} failed: ${(e as Error).message}`);
      return '';
    }
  }

  /**
   * 执行一段 JS（自动前置 host.js）。resolve 为结果值的 JSON 文本。
   *
   * 单线程串行：快速切换/批量探测会一次性排很多任务，若在提交时就起算超时，
   * 排在后面的任务会被前面的耗时挤到误判超时。因此这里自带 FIFO 队列，
   * 超时从任务真正派发时开始计。
   */
  static eval(code: string, filename: string, timeoutMs: number = 30000): Promise<string> {
    return new Promise<string>((resolve, reject) => {
      JsBridge.queue.push({ code: code, filename: filename, timeoutMs: timeoutMs, resolve: resolve, reject: reject });
      JsBridge.pump();
    });
  }

  private static pump(): void {
    if (JsBridge.busy || JsBridge.queue.length === 0) {
      return;
    }
    if (!JsBridge.ready) {
      const job = JsBridge.queue.shift();
      if (job !== undefined) {
        job.reject(new Error('JsBridge not initialized'));
      }
      return;
    }
    const job = JsBridge.queue.shift() as QueuedJob;
    JsBridge.busy = true;
    const full: string = `globalThis.__filesDir=${JSON.stringify(JsBridge.filesDir)};\n`
      + `${JsBridge.prelude}\n;(async function(){\n${job.code}\n})();`;
    const taskId: string = jspider.evalAsync(full, job.filename);
    const timer: number = setTimeout(() => {
      JsBridge.pending.delete(taskId);
      jspider.interrupt();
      JsBridge.finish();
      job.reject(new Error(`spider eval timeout after ${job.timeoutMs}ms`));
    }, job.timeoutMs);
    JsBridge.pending.set(taskId, { resolve: job.resolve, reject: job.reject, timer: timer });
  }

  /** 一个任务收尾：释放串行位并推进队列 */
  private static finish(): void {
    JsBridge.busy = false;
    JsBridge.pump();
  }

  /** 清空 VM 状态（切换配置源时调用，避免旧蜘蛛的缓存串味） */
  static reset(): void {
    for (const entry of JsBridge.pending.values()) {
      clearTimeout(entry.timer);
      entry.reject(new Error('engine reset'));
    }
    JsBridge.pending.clear();
    for (const job of JsBridge.queue) {
      job.reject(new Error('engine reset'));
    }
    JsBridge.queue = [];
    JsBridge.busy = false;
    jspider.reset();
  }

  /** 供设置页自检显示：原生库是否已加载 */
  static engineVersion(): string {
    return JsBridge.ready ? 'QuickJS 2024-01-13 (arm64)' : '未初始化';
  }

  // ------------------------------------------------------------ 回调落地

  private static onDone(taskId: string, resultJson: string): void {
    const entry = JsBridge.pending.get(taskId);
    if (entry === undefined) {
      return;
    }
    JsBridge.pending.delete(taskId);
    clearTimeout(entry.timer);
    JsBridge.finish();
    try {
      const env = JSON.parse(resultJson) as EvalEnvelope;
      if (env.ok) {
        entry.resolve(env.value === undefined ? 'null' : JSON.stringify(env.value));
      } else {
        entry.reject(new Error(env.error ?? 'spider eval failed'));
      }
    } catch (e) {
      entry.reject(new Error(`bad eval envelope: ${(e as Error).message}`));
    }
  }

  private static onHttp(id: string, reqJson: string): void {
    JsBridge.perform(reqJson)
      .then((resp: SpiderResp) => {
        jspider.resolveHttp(id, JSON.stringify(resp));
      })
      .catch((e: Error) => {
        const resp: SpiderResp = {
          ok: false, status: 0, headers: {}, body: '', url: '', error: e.message
        };
        jspider.resolveHttp(id, JSON.stringify(resp));
      });
  }

  // ------------------------------------------------------------ 网络

  private static async perform(reqJson: string): Promise<SpiderResp> {
    let req: SpiderReq;
    try {
      req = JSON.parse(reqJson) as SpiderReq;
    } catch (e) {
      return { ok: false, status: 0, headers: {}, body: '', url: '', error: 'bad request json' };
    }
    if (req.url === undefined || req.url.length === 0) {
      return { ok: false, status: 0, headers: {}, body: '', url: '', error: 'empty url' };
    }

    const headers: Record<string, string> = {};
    const src = req.headers ?? {};
    let hasUa: boolean = false;
    for (const k of Object.keys(src)) {
      const v = src[k];
      if (v === undefined || v === null) {
        continue;
      }
      headers[k] = `${v}`;
      if (k.toLowerCase() === 'user-agent') {
        hasUa = true;
      }
    }
    if (!hasUa) {
      headers['User-Agent'] = 'Mozilla/5.0 (Linux; Android 13; HarmonyOS) AppleWebKit/537.36 ' +
        '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';
    }
    if (headers['Accept'] === undefined) {
      headers['Accept'] = '*/*';
    }

    const method: string = (req.method ?? 'GET').toUpperCase();
    const timeout: number = req.timeout !== undefined && req.timeout > 0 ? req.timeout : 15000;
    const options: http.HttpRequestOptions = {
      method: JsBridge.methodOf(method),
      header: headers,
      connectTimeout: timeout,
      readTimeout: Math.max(timeout, 30000),
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: false,
      maxLimit: 64 * 1024 * 1024
    };
    if (req.body !== undefined && req.body.length > 0 && method !== 'GET' && method !== 'HEAD') {
      options.extraData = req.body;
    }

    const client = http.createHttp();
    try {
      const resp = await client.request(req.url, options);
      const code: number = resp.responseCode;
      const respHeaders: Record<string, string> = JsBridge.headersOf(resp.header);
      const buf = resp.result as ArrayBuffer;
      let b64: string = '';
      if (buf !== undefined && buf !== null) {
        b64 = JsBridge.b64.encodeToStringSync(new Uint8Array(buf));
      }
      return {
        ok: code >= 200 && code < 400,
        status: code,
        headers: respHeaders,
        body: b64,
        url: req.url,
        error: code >= 400 ? `HTTP ${code}` : undefined
      };
    } catch (e) {
      const err = e as BusinessError;
      return {
        ok: false, status: 0, headers: {}, body: '', url: req.url,
        error: `${err.code ?? ''} ${err.message ?? ''}`.trim()
      };
    } finally {
      client.destroy();
    }
  }

  private static methodOf(method: string): http.RequestMethod {
    if (method === 'POST') {
      return http.RequestMethod.POST;
    }
    if (method === 'HEAD') {
      return http.RequestMethod.HEAD;
    }
    if (method === 'PUT') {
      return http.RequestMethod.PUT;
    }
    if (method === 'DELETE') {
      return http.RequestMethod.DELETE;
    }
    return http.RequestMethod.GET;
  }

  private static headersOf(header: Object): Record<string, string> {
    const out: Record<string, string> = {};
    if (header === undefined || header === null) {
      return out;
    }
    try {
      const raw = JSON.parse(JSON.stringify(header)) as Record<string, Object>;
      for (const k of Object.keys(raw)) {
        const v = raw[k];
        out[k] = Array.isArray(v) ? (v as string[]).join('; ') : `${v}`;
      }
    } catch (e) {
      Logger.error(TAG, `parse response headers failed: ${(e as Error).message}`);
    }
    return out;
  }
}

interface EvalEnvelope {
  ok: boolean;
  value?: string;
  error?: string;
}

interface BusinessError {
  code?: number;
  message?: string;
}
