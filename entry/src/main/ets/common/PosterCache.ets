import fs from '@ohos.file.fs';
import { common } from '@kit.AbilityKit';
import { Http } from '../api/Http';
import { Logger } from './Logger';

const TAG: string = 'PosterCache';

class CacheEntry {
  path: string = '';
  size: number = 0;
  atime: number = 0;
}

/**
 * 海报磁盘缓存。
 *
 * 为什么需要：ArkUI 的 `Image` 只有**内存**缓存，应用重启或久未访问后每张海报都要重新下载
 *（实测平均 ~1s/张，中位 907ms）。落盘后二次访问可直接读本地文件，基本瞬时。
 *
 * **容量控制（用户明确要求"不能设太大"）**：
 *   - 总大小上限 `MAX_BYTES`（默认 60MB，约 2000+ 张 26KB 的海报）
 *   - 每次落盘后做一次**轻量淘汰**：统计目录总大小，超限就按最后访问时间从旧到新删除，直到回到上限内
 *   - 缓存目录用 `cacheDir`（系统在存储紧张时可自行回收，不会占用用户可见空间）
 *
 * 使用方式：`hit()` 命中就直接把 `file://` 路径喂给 `Image`；未命中时先用网络地址显示，
 * 同时 `fetch()` 在后台落盘，供下次秒开。
 */
export class PosterCache {
  /** 总大小上限：60MB */
  static readonly MAX_BYTES: number = 60 * 1024 * 1024;
  /** 单张上限：超过则不入缓存（避免个别巨图挤占空间） */
  private static readonly MAX_ITEM_BYTES: number = 2 * 1024 * 1024;

  private static dir: string = '';
  private static ready: boolean = false;
  private static inflight: Set<string> = new Set<string>();
  private static ctx: common.UIAbilityContext | null = null;

  /**
   * 只记录 context，不建目录（冷启动优化 2026-10-18）：
   * 原先在 UIAbility.onCreate 里同步 accessSync/mkdirSync，叠加在首帧之前。
   * 改为首次 hit()/fetch()/trim() 时惰性 ensureReady()，绝大多数冷启动不再付这次同步 fs。
   */
  static init(ctx: common.UIAbilityContext): void {
    PosterCache.ctx = ctx;
  }

  /** 惰性建目录（幂等；失败只记录，调用方按未命中处理） */
  private static ensureReady(): boolean {
    if (PosterCache.ready) {
      return true;
    }
    const ctx = PosterCache.ctx;
    if (ctx === null) {
      return false;
    }
    try {
      PosterCache.dir = `${ctx.cacheDir}/posters`;
      if (!fs.accessSync(PosterCache.dir)) {
        fs.mkdirSync(PosterCache.dir);
      }
      PosterCache.ready = true;
      Logger.info(TAG, `init dir=${PosterCache.dir}`);
      return true;
    } catch (e) {
      Logger.error(TAG, `init: ${(e as Error).message}`);
      return false;
    }
  }

  /** djb2 哈希：稳定、无依赖，足以做文件名 */
  private static key(url: string): string {
    let h = 5381;
    for (let i = 0; i < url.length; i++) {
      h = ((h << 5) + h + url.charCodeAt(i)) | 0;
    }
    return (h >>> 0).toString(16);
  }

  private static pathOf(url: string): string {
    return `${PosterCache.dir}/${PosterCache.key(url)}.img`;
  }

  /** 命中返回 `file://` 路径（可直接喂给 Image）；未命中返回空串 */
  static hit(url: string): string {
    if (url.length === 0 || !PosterCache.ensureReady()) {
      return '';
    }
    try {
      const p = PosterCache.pathOf(url);
      if (fs.accessSync(p)) {
        return `file://${p}`;
      }
    } catch (e) {
      // 忽略：视为未命中
    }
    return '';
  }

  /** 后台下载并落盘（fire-and-forget）；同一 URL 不重复下载 */
  static fetch(url: string): void {
    if (url.length === 0 || !PosterCache.ensureReady()) {
      return;
    }
    if (PosterCache.hit(url).length > 0 || PosterCache.inflight.has(url)) {
      return;
    }
    PosterCache.inflight.add(url);
    // 豆瓣图床必须带 Referer（实测无 Referer 直接 418），否则大图封面永远入不了盘缓存
    const headers: Record<string, string> | null = url.indexOf('doubanio.com') >= 0
      ? { 'Referer': 'https://movie.douban.com/' }
      : null;
    // 注意：Http.getBytes 返回的是 Uint8Array，而 fs.writeSync 只接受 ArrayBuffer，
    // 直接传 TypedArray 会报 "Invalid arraybuffer"。这里取底层 buffer（并处理 view 偏移）。
    Http.getBytes(url, 6000, 12000, headers).then((bytes: Uint8Array) => {
      PosterCache.inflight.delete(url);
      if (bytes === null || bytes === undefined || bytes.byteLength === 0) {
        return;
      }
      if (bytes.byteLength > PosterCache.MAX_ITEM_BYTES) {
        return; // 单张过大不入缓存
      }
      // Http.getBytes 里是 `new Uint8Array(buf)`，覆盖整个底层 buffer，所以 .buffer 就是完整数据。
      // 注意：ArkTS 禁止结构化类型，bytes.buffer 是 ArrayBufferLike，必须显式断言。
      const ab = bytes.buffer as ArrayBuffer;
      try {
        const f = fs.openSync(PosterCache.pathOf(url),
          fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(f.fd, ab);
        fs.closeSync(f);
      } catch (e) {
        Logger.error(TAG, `write: ${(e as Error).message}`);
      }
      PosterCache.trim();
    }).catch(() => {
      PosterCache.inflight.delete(url);
    });
  }

  /** 超限淘汰：按最后访问时间从旧到新删除，直到回到上限以内 */
  static trim(): void {
    PosterCache.trimTo(PosterCache.MAX_BYTES);
  }

  /**
   * 按指定上限淘汰（内存压力场景由 AbilityStage.onMemoryLevel 调用）。
   * 只删磁盘缓存，不碰任何持久化数据；limit 不合法时回退默认上限。
   */
  static trimTo(limitBytes: number): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    const limit: number = limitBytes > 0 ? limitBytes : PosterCache.MAX_BYTES;
    try {
      const names = fs.listFileSync(PosterCache.dir);
      const entries: CacheEntry[] = [];
      let total = 0;
      for (let i = 0; i < names.length; i++) {
        try {
          const p = `${PosterCache.dir}/${names[i]}`;
          const st = fs.statSync(p);
          const e = new CacheEntry();
          e.path = p;
          e.size = st.size;
          e.atime = st.atime * 1000; // 秒 → 毫秒
          entries.push(e);
          total += st.size;
        } catch (e2) {
          // 单个文件读不到就跳过
        }
      }
      if (total <= limit) {
        return;
      }
      entries.sort((a: CacheEntry, b: CacheEntry) => a.atime - b.atime);
      for (let i = 0; i < entries.length && total > limit; i++) {
        try {
          fs.unlinkSync(entries[i].path);
          total -= entries[i].size;
        } catch (e3) {
          // 删除失败就继续尝试下一个
        }
      }
      Logger.info(TAG,
        `trim -> ${Math.round(total / 1048576)}MB / ${Math.round(limit / 1048576)}MB`);
    } catch (e) {
      Logger.error(TAG, `trim: ${(e as Error).message}`);
    }
  }

  /** 清空缓存（恢复默认 / 手动清理用） */
  static clear(): void {
    if (!PosterCache.ensureReady()) {
      return;
    }
    try {
      const names = fs.listFileSync(PosterCache.dir);
      for (let i = 0; i < names.length; i++) {
        try {
          fs.unlinkSync(`${PosterCache.dir}/${names[i]}`);
        } catch (e) {
          // 忽略
        }
      }
      Logger.info(TAG, 'cleared');
    } catch (e) {
      Logger.error(TAG, `clear: ${(e as Error).message}`);
    }
  }

  /** 当前占用字节数（诊断用） */
  static usedBytes(): number {
    if (!PosterCache.ensureReady()) {
      return 0;
    }
    try {
      const names = fs.listFileSync(PosterCache.dir);
      let total = 0;
      for (let i = 0; i < names.length; i++) {
        try {
          total += fs.statSync(`${PosterCache.dir}/${names[i]}`).size;
        } catch (e) {
          // 忽略
        }
      }
      return total;
    } catch (e) {
      return 0;
    }
  }
}
