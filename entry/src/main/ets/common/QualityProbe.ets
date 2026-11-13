import { Site, PlayGroup } from '../model/Models';
import { PlayListParser } from '../api/CmsJsonApi';
import { CmsApi } from '../api/CmsApi';
import { AppState } from '../model/AppState';
import { Http } from '../api/Http';
import { Logger } from './Logger';

const TAG: string = 'Quality';
const PREFIX: string = 'qos_v2|';
const TTL: number = 12 * 3600 * 1000; // 12 小时：片源文件不会频繁变，但也不能永久

/** 单源探测硬上限：任何一步悬挂（readTimeout 偶发失效）都必须在这里被砍断 */
const HARD_TIMEOUT_MS: number = 8000;
/** m3u8 头只有 ~2KB，短超时足够；慢的直接放弃，不拖队列 */
const M3U8_CONNECT: number = 3000;
const M3U8_READ: number = 4000;

/**
 * 换源清晰度探测（2026-11-13 第六十二批，第六十三批重写）。
 *
 * 背景：换源列表此前只有源名/备注/延迟，用户不知道每个源实际能播多清晰。
 * 备注里的「HD」「高清」是源站手动写的，实测经常名不副实 → **不采信文字标签**，
 * 直接读播放地址的 m3u8 master 播放列表：
 *   #EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=800000,RESOLUTION=1080x608
 * 多码率时取最大宽度，**按真实像素显示 宽×高**（如 1080×608，不做 1080P 之类归一化）。
 *
 * ★性能关键（2026-11-13 真机 45 秒延迟复盘）：
 *   搜索接口 ac=videolist&wd= 的返回**本身就带 vod_play_url/vod_play_from**
 *   （实测量子 2601B、非凡 2921B，含全集直链）。
 *   所以探测不需要再发一次 detail —— 直接用搜索拿到的播放地址解析分组，
 *   只需 1 次 ~2KB 的 m3u8 头请求。此前 probe 前置 + detail 重复请求是慢的根因。
 *
 * 实测（2026-11-13，量子/非凡资源）：
 *   · 直链组每集就是 index.m3u8，master 头带 RESOLUTION（1080x608）
 *   · /share/xxx 是 HTML 分享页，不是 m3u8 → 优先选直链组
 *   · 单码率媒体列表没有 RESOLUTION → 分辨率不可知，返回空（不猜）
 */
export class QualityInfo {
  quality: string = ''; // 档位标签（'4K'/'1080P'/…）；仅内部排序/兜底，UI 显示宽高
  width: number = 0;    // master 实测最大宽度（0 = 未知）
  height: number = 0;   // 与该宽度同一档的高度
  epCount: number = 0;  // 该源实际可播集数（直链组的集标签数；0 = 未知）

  /** UI 文案：1920×1080；未知返回空 */
  label(): string {
    if (this.width <= 0 || this.height <= 0) {
      return '';
    }
    return `${this.width}×${this.height}`;
  }
}

export class QualityProbe {
  /**
   * 探测（首选路径）：直接用搜索结果里的播放地址，零 detail 往返。
   * @param siteKey 源标识（缓存键）
   * @param vodId  源内影片 ID（缓存键）
   * @param playFrom vod_play_from（'$$$' 分隔）
   * @param playUrl  vod_play_url（'$$$' 分组、'#' 分集）
   */
  static async probePlay(siteKey: string, vodId: string, playFrom: string,
    playUrl: string): Promise<QualityInfo> {
    const key = `${PREFIX}${siteKey}|${vodId}`;
    const cached = QualityProbe.read(key);
    if (cached !== null) {
      return cached;
    }
    const out = new QualityInfo();
    if (playUrl.length === 0) {
      return out;
    }
    try {
      const r = await QualityProbe.withDeadline(() => QualityProbe.inspect(playFrom, playUrl), out);
      QualityProbe.cache(key, r);
      return r;
    } catch (e) {
      Logger.info(TAG, `probe timeout ${siteKey}|${vodId}`);
      return out;
    }
  }

  /** 回退路径：只有 vodId、没有播放地址时（老调用方）走一次 detail */
  static async probe(site: Site, vodId: string): Promise<QualityInfo> {
    const key = `${PREFIX}${site.key}|${vodId}`;
    const cached = QualityProbe.read(key);
    if (cached !== null) {
      return cached;
    }
    const out = new QualityInfo();
    try {
      const r = await QualityProbe.withDeadline(async (): Promise<QualityInfo> => {
        const m = await CmsApi.detail(site, vodId);
        if (m === null) {
          return out;
        }
        return await QualityProbe.inspect(m.playFrom, m.playUrl);
      }, out);
      QualityProbe.cache(key, r);
      return r;
    } catch (e) {
      Logger.info(TAG, `probe timeout(detail) ${site.key}|${vodId}`);
      return out;
    }
  }

  /** 解析分组 → 选直链组 → 集数 + 首集 m3u8 分辨率 */
  private static async inspect(playFrom: string, playUrl: string): Promise<QualityInfo> {
    const out = new QualityInfo();
    const groups = PlayListParser.parseGroups(playFrom, playUrl);
    const g = QualityProbe.pickDirect(groups);
    if (g === null) {
      return out;
    }
    out.epCount = g.episodes.length;
    const url = g.episodes.length > 0 ? g.episodes[0].url : '';
    if (url.indexOf('.m3u8') > 0) {
      const res = await QualityProbe.fromM3u8(url);
      out.width = res[0];
      out.height = res[1];
      out.quality = QualityProbe.labelOf(res[0]);
    }
    return out;
  }

  /**
   * 播放时回填（2026-11-13 用户要求"必须知道实际清晰度"）：
   * 大量源（光速/新浪等）的 m3u8 是单码率媒体列表，文件里没有 RESOLUTION ——
   * 元数据层面永远读不到。这类源只有在真正解码后才知道分辨率，
   * 由播放器 videoSizeChange 回填，下次开换源就能看到宽高。
   * 已有分辨率的缓存不覆盖（避免把 1080×608 的准确值改成某种转码尺寸）。
   */
  static remember(siteKey: string, vodId: string, w: number, h: number): void {
    if (w <= 0 || h <= 0 || siteKey.length === 0 || vodId.length === 0) {
      return;
    }
    const key = `${PREFIX}${siteKey}|${vodId}`;
    if (QualityProbe.mem.get(key) === true) {
      return; // 本次运行已回填过，别每集都读一遍 prefs
    }
    const old = QualityProbe.read(key);
    if (old !== null && old.width > 0) {
      QualityProbe.mem.set(key, true);
      return; // 已有实测值，不被播放期尺寸覆盖
    }
    const info = new QualityInfo();
    info.width = w;
    info.height = h;
    info.quality = QualityProbe.labelOf(w);
    info.epCount = old !== null ? old.epCount : 0;
    QualityProbe.write(key, info);
    QualityProbe.mem.set(key, true);
    Logger.info(TAG, `played-size ${key}: ${w}×${h}`);
  }

  private static mem: Map<string, boolean> = new Map<string, boolean>();

  /** 硬超时包装：Promise 不 resolve 也不会堵住探测队列（readTimeout 偶发失效的兜底） */
  private static withDeadline(fn: () => Promise<QualityInfo>, fallback: QualityInfo): Promise<QualityInfo> {
    return new Promise<QualityInfo>((resolve: (v: QualityInfo) => void) => {
      let settled = false;
      const timer = setTimeout(() => {
        if (!settled) {
          settled = true;
          resolve(fallback);
        }
      }, HARD_TIMEOUT_MS);
      fn()
        .then((v: QualityInfo) => {
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            resolve(v);
          }
        })
        .catch(() => {
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            resolve(fallback);
          }
        });
    });
  }

  /** 选组：直链媒体组优先（share/play 是 HTML 分享页，读不到分辨率），退而求其次用第一组 */
  private static pickDirect(groups: PlayGroup[]): PlayGroup | null {
    let fallback: PlayGroup | null = null;
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      if (g.episodes.length === 0) {
        continue;
      }
      const u = g.episodes[0].url;
      if (u.indexOf('.m3u8') > 0 || u.indexOf('.mp4') > 0) {
        return g;
      }
      if (fallback === null) {
        fallback = g;
      }
    }
    return fallback;
  }

  /** 读 m3u8 master 头部的 RESOLUTION（多档取最大宽度）；返回 [宽, 高]，读不到 [0, 0] */
  private static async fromM3u8(url: string): Promise<number[]> {
    try {
      const headers: Record<string, string> = {};
      headers['Range'] = 'bytes=0-2047'; // 只要头部；服务器不支持 Range 时也只是多收一点
      const text = await Http.getText(url, M3U8_CONNECT, M3U8_READ, headers, '');
      let maxW = 0;
      let maxH = 0;
      const re = new RegExp('RESOLUTION=([0-9]+)x([0-9]+)', 'g');
      let mm = re.exec(text);
      while (mm !== null) {
        const w = Number(mm[1]);
        const h = Number(mm[2]);
        if (w > maxW) {
          maxW = w;
          maxH = h;
        }
        mm = re.exec(text);
      }
      return [maxW, maxH];
    } catch (e) {
      return [0, 0];
    }
  }

  private static labelOf(w: number): string {
    if (w >= 3800) {
      return '4K';
    }
    if (w >= 2500) {
      return '2K';
    }
    if (w >= 1900) {
      return '1080P';
    }
    if (w >= 1260) {
      return '720P';
    }
    if (w >= 850) {
      return '480P';
    }
    if (w > 0) {
      return '标清';
    }
    return ''; // 单码率列表：分辨率不可知，不猜
  }

  private static cache(key: string, v: QualityInfo): void {
    if (v.width > 0 || v.epCount > 0) {
      QualityProbe.write(key, v);
    }
    Logger.info(TAG, `${key}: ${v.label()} eps=${v.epCount}`);
  }

  private static read(key: string): QualityInfo | null {
    const raw = AppState.getString(key, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      if (Date.now() - t > TTL) {
        return null;
      }
      const info = new QualityInfo();
      info.quality = typeof o['q'] === 'string' ? o['q'] as string : '';
      info.width = typeof o['w'] === 'number' ? o['w'] as number : 0;
      info.height = typeof o['h'] === 'number' ? o['h'] as number : 0;
      info.epCount = typeof o['n'] === 'number' ? o['n'] as number : 0;
      return info;
    } catch (e) {
      return null;
    }
  }

  private static write(key: string, v: QualityInfo): void {
    try {
      AppState.putString(key, JSON.stringify({
        'q': v.quality, 'w': v.width, 'h': v.height, 'n': v.epCount, '_t': Date.now()
      }));
    } catch (e) {
      // 缓存失败不影响结果
    }
  }
}
