import fs from '@ohos.file.fs';
import { common } from '@kit.AbilityKit';
import { Http } from '../api/Http';
import { Logger } from './Logger';

const TAG: string = 'PosterCache';

/** 缓存分层：低清（源站/网格）与高清（Hero 大图）分开记账、分开淘汰 */
export enum CacheTier {
  LOW = 0,
  HIGH = 1
}

/** 对外暴露的两池占用（设置页显示用） */
export class PoolUsage {
  low: number = 0;
  high: number = 0;
  total: number = 0;
}

class Pool {
  name: string = '';
  dir: string = '';
  maxBytes: number = 0;
  maxItemBytes: number = 0;
  minItemBytes: number = 0;
  /** 内存计数；-1 = 尚未校准（此时**禁止** trim，避免用错误值批量误删） */
  used: number = -1;
  /** 本会话命中过的文件名：淘汰时优先保护 */
  touched: Set<string> = new Set<string>();
  trimTimer: number = -1;
}

class CacheEntry {
  path: string = '';
  name: string = '';
  size: number = 0;
  mtime: number = 0;
}

class FetchJob {
  url: string = '';
  tier: CacheTier = CacheTier.LOW;
  resolve: (p: string) => void = (p: string): void => {
    p = p;
  };
}

/**
 * 海报磁盘缓存（**双池**）。
 *
 * 为什么需要：ArkUI 的 `Image` 只有**内存**缓存，应用重启或久未访问后每张海报都要重新下载
 *（实测平均 ~1s/张，中位 907ms）。落盘后二次访问可直接读本地文件，基本瞬时。
 *
 * ★2026-11-06 分池改造（用户要求「不能无限量存储」）：
 *   · LOW 池 `cacheDir/posters`      40MB / 单张 1.5MB —— 网格卡片、详情缩略图
 *   · HIGH 池 `cacheDir/posters_hd`  80MB / 单张 3MB  —— 首屏 Hero 大图（1080×1620 约 200~400KB）
 *   分开记账的原因：高清单张体积是低清的 8~10 倍，共用一池时高清会把低清全部挤掉，
 *   表现为「回首页白屏、滚动反复重下」。`hit()` 先查 HIGH 再查 LOW（双池回落），
 *   **不清空旧缓存**，覆盖安装后老图继续命中。
 *
 * 可靠性（旧实现的三个真实缺陷，本轮一并修掉）：
 *   ① `hit()` 只判存在 → 图床返回的 HTML 错误页、写一半的截断文件会被**永久**当成命中；
 *      现在写入前做魔数白名单校验，命中时校验文件大小，异常即删并按未命中处理。
 *   ② 每次写入都 `listFileSync + statSync × N` 全量扫描 → 图多时是可见卡顿；
 *      现在内存计数 + 超预算 110% 才合并一次延后 trim。
 *   ③ 按 `atime` 淘汰在 relatime 下不可靠（一天才更新一次）→ 常用图被当旧图删掉；
 *      现在按 `mtime` + 「本会话命中集合」排序。
 */
export class PosterCache {
  /** 低清池预算 40MB */
  static readonly MAX_LOW_BYTES: number = 40 * 1024 * 1024;
  /** 高清池预算 80MB */
  static readonly MAX_HIGH_BYTES: number = 80 * 1024 * 1024;
  /** 两池合计（兼容旧引用） */
  static readonly MAX_BYTES: number = PosterCache.MAX_LOW_BYTES + PosterCache.MAX_HIGH_BYTES;

  private static pools: Pool[] = [new Pool(), new Pool()];
  private static ready: boolean = false;
  private static ctx: common.UIAbilityContext | null = null;
  private static warnedNoCtx: boolean = false;
  private static sweepTimer: number = -1;
  private static queues: FetchJob[][] = [[], []];
  private static running: number[] = [0, 0];
  /** 并发上限：低清 4 / 高清 2（高清单张更大，避免抢占带宽与解码） */
  private static caps: number[] = [4, 2];
  private static inflight: Map<string, Promise<string>> = new Map<string, Promise<string>>();

  /**
   * 只记录 context，不建目录（冷启动优化 2026-10-18）：
   * 原先在 UIAbility.onCreate 里同步 accessSync/mkdirSync，叠加在首帧之前。
   * 改为首次 hit()/fetch()/trim() 时惰性 ensureReady()。
   *
   * ★并在这里预约一次「启动清扫」（1.2s 后，避开首帧）：校验完整性、修掉半截文件、
   *   校准两池的占用计数。这也是 `used` 的唯一可信来源。
   */
  static init(ctx: common.UIAbilityContext): void {
    PosterCache.ctx = ctx;
    if (PosterCache.sweepTimer < 0) {
      PosterCache.sweepTimer = setTimeout(() => {
        PosterCache.sweepTimer = -1;
        PosterCache.sweep();
      }, 1200);
    }
  }

  /** 惰性建目录（幂等；失败只记录，调用方按未命中处理） */
  private static ensureReady(): boolean {
    if (PosterCache.ready) {
      return true;
    }
    const ctx = PosterCache.ctx;
    if (ctx === null) {
      if (!PosterCache.warnedNoCtx) {
        PosterCache.warnedNoCtx = true;
        Logger.error(TAG, 'ensureReady: ctx is null（EntryAbility.onCreate 未调用 init？）');
      }
      return false;
    }
    try {
      const low = PosterCache.pools[CacheTier.LOW];
      low.name = 'low';
      low.dir = `${ctx.cacheDir}/posters`;
      low.maxBytes = PosterCache.MAX_LOW_BYTES;
      low.maxItemBytes = 1536 * 1024;
      low.minItemBytes = 1024;

      const high = PosterCache.pools[CacheTier.HIGH];
      high.name = 'high';
      high.dir = `${ctx.cacheDir}/posters_hd`;
      high.maxBytes = PosterCache.MAX_HIGH_BYTES;
      high.maxItemBytes = 3 * 1024 * 1024;
      high.minItemBytes = 4096;

      for (let i = 0; i < 2; i++) {
        const p = PosterCache.pools[i];
        // ★不要用 accessSync 判断存在：它在部分 API 版本上路径不存在时是**抛异常**而不是返回 false，
        //   被外层 catch 吞掉后表现成「缓存永远不生效、目录从不创建」（本次真机就是这个问题）。
        //   statSync + catch 在两种语义下都可靠。
        let exists: boolean = true;
        try {
          fs.statSync(p.dir);
        } catch (e0) {
          exists = false;
        }
        if (!exists) {
          fs.mkdirSync(p.dir);
        }
      }
      PosterCache.ready = true;
      Logger.info(TAG, `init low=${low.dir} high=${high.dir}`);
      return true;
    } catch (e) {
      Logger.error(TAG, `init: ${(e as Error).message}`);
      return false;
    }
  }

  /** djb2 哈希：稳定、无依赖，足以做文件名（★保持不变，否则旧缓存全部失效） */
  private static key(url: string): string {
    let h = 5381;
    for (let i = 0; i < url.length; i++) {
      h = ((h << 5) + h + url.charCodeAt(i)) | 0;
    }
    return (h >>> 0).toString(16);
  }

  private static pathIn(pool: Pool, url: string): string {
    return `${pool.dir}/${PosterCache.key(url)}.img`;
  }

  /**
   * 命中返回 `file://` 路径（可直接喂给 Image）；未命中返回空串。
   * 先查 HIGH 再查 LOW：同一 URL 只可能在一个池里，顺序只是让高清更早命中。
   */
  static hit(url: string): string {
    if (url.length === 0 || !PosterCache.ensureReady()) {
      return '';
    }
    const name = `${PosterCache.key(url)}.img`;
    for (let i = 0; i < 2; i++) {
      const pool = PosterCache.pools[i];
      const p = `${pool.dir}/${name}`;
      try {
        const st = fs.statSync(p);
        if (st.size < pool.minItemBytes) {
          // 截断/错误页：删掉当月未命中，下次访问重新下载
          try {
            fs.unlinkSync(p);
          } catch (e2) {
            // 忽略
          }
          if (pool.used >= 0) {
            pool.used -= st.size;
          }
          continue;
        }
        if (pool.touched.size > 3000) {
          pool.touched.clear();
        }
        pool.touched.add(name);
        return `file://${p}`;
      } catch (e) {
        // 该池没有，继续下一个
      }
    }
    return '';
  }

  /**
   * 后台下载并落盘（fire-and-forget）；同一 URL 不重复下载。
   * `tier` 默认 LOW，保持对既有调用方（PosterImage）的向后兼容。
   */
  static fetch(url: string, tier: CacheTier = CacheTier.LOW): void {
    PosterCache.fetchTo(url, tier).catch(() => {
    });
  }

  /**
   * 落盘并等待结果：成功返回 `file://<path>`，失败返回空串。
   * 供封面链做「下载成功才算命中」的验证（拼出 URL 不等于能看）。
   */
  static fetchTo(url: string, tier: CacheTier = CacheTier.LOW): Promise<string> {
    if (url.length === 0 || !PosterCache.ensureReady()) {
      return Promise.resolve('');
    }
    const cached = PosterCache.hit(url);
    if (cached.length > 0) {
      return Promise.resolve(cached);
    }
    const k = `${tier}|${url}`;
    const existing = PosterCache.inflight.get(k);
    if (existing !== undefined) {
      return existing;
    }
    const p = PosterCache.enqueue(url, tier);
    PosterCache.inflight.set(k, p);
    p.then((r: string) => {
      PosterCache.inflight.delete(k);
      r = r;
    }).catch(() => {
      PosterCache.inflight.delete(k);
    });
    return p;
  }

  private static enqueue(url: string, tier: CacheTier): Promise<string> {
    return new Promise<string>((resolve: (p: string) => void) => {
      const job = new FetchJob();
      job.url = url;
      job.tier = tier;
      job.resolve = resolve;
      PosterCache.queues[tier].push(job);
      PosterCache.pump(tier);
    });
  }

  private static pump(tier: CacheTier): void {
    const cap = PosterCache.caps[tier];
    const q = PosterCache.queues[tier];
    while (PosterCache.running[tier] < cap && q.length > 0) {
      const job = q.shift();
      if (job === undefined) {
        return;
      }
      PosterCache.running[tier]++;
      PosterCache.download(job).then((p: string) => {
        PosterCache.running[tier]--;
        job.resolve(p);
        PosterCache.pump(tier);
      }).catch(() => {
        PosterCache.running[tier]--;
        job.resolve('');
        PosterCache.pump(tier);
      });
    }
  }

  private static download(job: FetchJob): Promise<string> {
    const pool = PosterCache.pools[job.tier];
    // 豆瓣图床必须带 Referer（实测无 Referer 直接 418），否则大图封面永远入不了盘缓存
    const headers: Record<string, string> | null = job.url.indexOf('doubanio.com') >= 0
      ? { 'Referer': 'https://movie.douban.com/' }
      : null;
    return Http.getBytes(job.url, 6000, 12000, headers).then((bytes: Uint8Array) => {
      if (bytes === null || bytes === undefined || bytes.byteLength === 0) {
        return '';
      }
      if (bytes.byteLength > pool.maxItemBytes) {
        return ''; // 单张过大不入缓存
      }
      // ★魔数校验：图床返回 HTML 错误页（200 但内容不是图）时绝不落盘，
      //   否则这张「图」会被 hit() 永久命中，表现为海报一直是灰块且重下也没用。
      if (PosterCache.sniff(bytes, pool.minItemBytes).length === 0) {
        Logger.info(TAG, `sniff reject ${bytes.byteLength}B ${job.url.substring(0, 64)}`);
        return '';
      }
      // Http.getBytes 里是 `new Uint8Array(buf)`，覆盖整个底层 buffer；
      // 仍按 byteOffset/byteLength 兜一次，避免将来换实现后写进脏数据。
      const full = bytes.buffer as ArrayBuffer;
      const ab = (bytes.byteOffset === 0 && bytes.byteLength === full.byteLength)
        ? full
        : full.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
      const path = PosterCache.pathIn(pool, job.url);
      const tmp = `${path}.tmp`;
      try {
        const f = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(f.fd, ab);
        fs.closeSync(f.fd);
        // ★原子替换：进程被杀时只可能留下 .tmp，绝不会留下半截 .img
        fs.renameSync(tmp, path);
      } catch (e) {
        Logger.error(TAG, `write: ${(e as Error).message}`);
        try {
          fs.unlinkSync(tmp);
        } catch (e2) {
          // 忽略
        }
        return '';
      }
      PosterCache.onWritten(pool, bytes.byteLength);
      return `file://${path}`;
    });
  }

  /** 魔数白名单：返回 '' 表示不是可解码图片 */
  private static sniff(b: Uint8Array, minBytes: number): string {
    if (b.length < minBytes || b.length < 12) {
      return '';
    }
    if (b[0] === 0xFF && b[1] === 0xD8 && b[2] === 0xFF) {
      return 'jpg';
    }
    if (b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4E && b[3] === 0x47) {
      return 'png';
    }
    if (b[0] === 0x47 && b[1] === 0x49 && b[2] === 0x46) {
      return 'gif';
    }
    if (b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46
      && b[8] === 0x57 && b[9] === 0x45 && b[10] === 0x42 && b[11] === 0x50) {
      return 'webp';
    }
    return '';
  }

  private static onWritten(pool: Pool, size: number): void {
    if (pool.used >= 0) {
      pool.used += size;
    }
    if (pool.used < 0) {
      return; // 未校准：等 sweep 给出可信值，期间不 trim（防误删）
    }
    if (pool.used > pool.maxBytes * 1.1) {
      PosterCache.scheduleTrim(pool);
    }
  }

  /** 合并多次写入后的 trim：延后 1.5s，避开渲染帧 */
  private static scheduleTrim(pool: Pool): void {
    if (pool.trimTimer >= 0) {
      return;
    }
    pool.trimTimer = setTimeout(() => {
      pool.trimTimer = -1;
      PosterCache.trimPool(pool, pool.maxBytes);
    }, 1500);
  }

  /** 超限淘汰（默认预算） */
  static trim(): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    for (let i = 0; i < 2; i++) {
      PosterCache.trimPool(PosterCache.pools[i], PosterCache.pools[i].maxBytes);
    }
  }

  /**
   * 按总上限做**一次性**淘汰（两池按 1:2 分摊，不改默认预算）。
   * 保留旧签名：内存压力场景仍可调用。
   */
  static trimTo(limitBytes: number): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    const limit: number = limitBytes > 0 ? limitBytes : PosterCache.MAX_BYTES;
    const low = Math.floor(limit / 3);
    PosterCache.trimPool(PosterCache.pools[CacheTier.LOW], low);
    PosterCache.trimPool(PosterCache.pools[CacheTier.HIGH], limit - low);
  }

  /** 按比例收缩（onMemoryLevel 用）：0.5 = 两池各砍一半 */
  static trimToRatio(ratio: number): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    const r = (ratio > 0 && ratio < 1) ? ratio : 0.5;
    PosterCache.trimPool(PosterCache.pools[CacheTier.LOW],
      Math.floor(PosterCache.MAX_LOW_BYTES * r));
    PosterCache.trimPool(PosterCache.pools[CacheTier.HIGH],
      Math.floor(PosterCache.MAX_HIGH_BYTES * r));
  }

  private static trimPool(pool: Pool, limit: number): void {
    try {
      const names = fs.listFileSync(pool.dir);
      const entries: CacheEntry[] = [];
      let total = 0;
      for (let i = 0; i < names.length; i++) {
        const p = `${pool.dir}/${names[i]}`;
        if (names[i].endsWith('.tmp')) {
          try {
            fs.unlinkSync(p);
          } catch (e0) {
            // 忽略
          }
          continue;
        }
        try {
          const st = fs.statSync(p);
          const e = new CacheEntry();
          e.path = p;
          e.name = names[i];
          e.size = st.size;
          e.mtime = st.mtime * 1000; // 秒 → 毫秒
          entries.push(e);
          total += st.size;
        } catch (e1) {
          // 单个文件读不到就跳过
        }
      }
      if (total <= limit) {
        pool.used = total;
        return;
      }
      // ★本会话命中过的优先保留；同组内按 mtime 从旧到新删。
      //   不用 atime：relatime 下它一天才更新一次，会把常用图当旧图删掉。
      entries.sort((a: CacheEntry, b: CacheEntry): number => {
        const ta: number = pool.touched.has(a.name) ? 1 : 0;
        const tb: number = pool.touched.has(b.name) ? 1 : 0;
        if (ta !== tb) {
          return ta - tb;
        }
        return a.mtime - b.mtime;
      });
      const now = Date.now();
      let refreshed = 0;
      for (let i = 0; i < entries.length && total > limit; i++) {
        const e = entries[i];
        try {
          fs.unlinkSync(e.path);
          total -= e.size;
          pool.touched.delete(e.name);
        } catch (e3) {
          // 删除失败就继续尝试下一个
        }
      }
      // 幸存的常用图刷新一次 mtime，避免下次冷启动又被当旧图（失败不影响淘汰）
      for (let i = 0; i < entries.length && refreshed < 20; i++) {
        const e = entries[i];
        if (!pool.touched.has(e.name) || now - e.mtime < 3600 * 1000) {
          continue;
        }
        try {
          fs.utimes(e.path, Math.floor(now / 1000));
          refreshed++;
        } catch (e4) {
          break; // 该 API 不可用就整批放弃，不做无谓重试
        }
      }
      pool.used = total;
      Logger.info(TAG,
        `${pool.name} trim -> ${Math.round(total / 1048576)}MB / ${Math.round(limit / 1048576)}MB`);
    } catch (e) {
      Logger.error(TAG, `${pool.name} trim: ${(e as Error).message}`);
    }
  }

  /**
   * 启动清扫（首帧后 1.2s）：删 .tmp / 尺寸越界 / 魔数不符，校准两池占用，最后按预算淘汰。
   * 这是 `used` 的唯一可信来源；旧实现里那个「写一半的截断文件永久命中」也在这里被兜住。
   */
  private static sweep(): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    let lowSum = 0;
    let highSum = 0;
    for (let i = 0; i < 2; i++) {
      const pool = PosterCache.pools[i];
      let sum = 0;
      try {
        const names = fs.listFileSync(pool.dir);
        for (let k = 0; k < names.length; k++) {
          const p = `${pool.dir}/${names[k]}`;
          if (names[k].endsWith('.tmp')) {
            try {
              fs.unlinkSync(p);
            } catch (e0) {
              // 忽略
            }
            continue;
          }
          try {
            const st = fs.statSync(p);
            if (st.size < pool.minItemBytes || st.size > pool.maxItemBytes || !PosterCache.magicOk(p)) {
              fs.unlinkSync(p);
              continue;
            }
            sum += st.size;
          } catch (e1) {
            // 忽略单个文件
          }
        }
      } catch (e2) {
        Logger.error(TAG, `${pool.name} sweep: ${(e2 as Error).message}`);
      }
      pool.used = sum;
      if (i === 0) {
        lowSum = sum;
      } else {
        highSum = sum;
      }
      PosterCache.trimPool(pool, pool.maxBytes);
    }
    Logger.info(TAG,
      `sweep: low=${Math.round(lowSum / 1048576)}MB high=${Math.round(highSum / 1048576)}MB`);
  }

  /** 只读文件头 12 字节做魔数复核 */
  private static magicOk(path: string): boolean {
    let fd = -1;
    try {
      const buf = new ArrayBuffer(12);
      const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
      fd = f.fd;
      const n = fs.readSync(fd, buf, { offset: 0, length: 12 });
      fs.closeSync(fd);
      fd = -1;
      if (n < 12) {
        return false;
      }
      return PosterCache.sniff(new Uint8Array(buf, 0, 12), 12).length > 0;
    } catch (e) {
      if (fd >= 0) {
        try {
          fs.closeSync(fd);
        } catch (e2) {
          // 忽略
        }
      }
      return true; // 读不到就不要误删，留给下一次
    }
  }

  /** 清空两池（恢复默认 / 手动清理用） */
  static clear(): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    for (let i = 0; i < 2; i++) {
      const pool = PosterCache.pools[i];
      try {
        const names = fs.listFileSync(pool.dir);
        for (let k = 0; k < names.length; k++) {
          try {
            fs.unlinkSync(`${pool.dir}/${names[k]}`);
          } catch (e) {
            // 忽略
          }
        }
        pool.touched.clear();
        pool.used = 0;
      } catch (e2) {
        Logger.error(TAG, `${pool.name} clear: ${(e2 as Error).message}`);
      }
    }
    Logger.info(TAG, 'cleared');
  }

  /** 真实占用（未校准时扫盘） */
  private static usedOf(pool: Pool): number {
    if (pool.used >= 0) {
      return pool.used;
    }
    let total = 0;
    try {
      const names = fs.listFileSync(pool.dir);
      for (let i = 0; i < names.length; i++) {
        try {
          total += fs.statSync(`${pool.dir}/${names[i]}`).size;
        } catch (e) {
          // 忽略
        }
      }
    } catch (e2) {
      return 0;
    }
    return total;
  }

  /** 两池合计占用字节（诊断用） */
  static usedBytes(): number {
    if (!PosterCache.ensureReady()) {
      return 0;
    }
    return PosterCache.usedOf(PosterCache.pools[CacheTier.LOW])
      + PosterCache.usedOf(PosterCache.pools[CacheTier.HIGH]);
  }

  /** 分池占用（设置页显示用） */
  static usedBreakdown(): PoolUsage {
    const u = new PoolUsage();
    if (!PosterCache.ensureReady()) {
      return u;
    }
    u.low = PosterCache.usedOf(PosterCache.pools[CacheTier.LOW]);
    u.high = PosterCache.usedOf(PosterCache.pools[CacheTier.HIGH]);
    u.total = u.low + u.high;
    return u;
  }
}
