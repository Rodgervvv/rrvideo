import { Site, PlayGroup } from '../model/Models';
import { PlayListParser } from '../api/CmsJsonApi';
import { CmsApi } from '../api/CmsApi';
import { AppState } from '../model/AppState';
import { Http } from '../api/Http';
import { Logger } from './Logger';

const TAG: string = 'Quality';
const PREFIX: string = 'qos_v1|';
const TTL: number = 12 * 3600 * 1000; // 12 小时：片源文件不会频繁变，但也不能永久

/**
 * 换源清晰度探测（2026-11-13 第六十二批）。
 *
 * 背景：换源列表此前只有源名/备注/延迟，用户不知道每个源实际能播多清晰。
 * 备注里的「HD」「高清」是源站手动写的，实测经常名不副实 → **不采信文字标签**，
 * 直接读播放地址的 m3u8 master 播放列表：
 *   #EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=800000,RESOLUTION=1080x608
 * 多码率时取最大宽度，按宽度归档 4K/2K/1080P/720P/480P/标清。
 *
 * 实测（2026-11-13，量子/非凡资源）：
 *   · 直链组每集就是 index.m3u8，master 头带 RESOLUTION（1080x608 → 1080P）
 *   · /share/xxx 是 HTML 分享页，不是 m3u8 → 优先选直链组
 *   · 单码率媒体列表没有 RESOLUTION → 分辨率不可知，返回空（不猜）
 *
 * 单源成本：1 次 detail（走 CmsCache 24h）+ 1 次 ~2KB 的 m3u8 头部请求；
 * 结果按 site+vodId 缓存 12h，重复开换源零成本。
 */
export class QualityInfo {
  quality: string = ''; // '4K'/'2K'/'1080P'/'720P'/'480P'/'标清'/''（未知）
  epCount: number = 0;  // 该源实际可播集数（直链组的集标签数；0 = 未知）
}

export class QualityProbe {
  /** 探测某源某片的清晰度与可播集数（带 12h 缓存） */
  static async probe(site: Site, vodId: string): Promise<QualityInfo> {
    const key = `${PREFIX}${site.key}|${vodId}`;
    const cached = QualityProbe.read(key);
    if (cached !== null) {
      return cached;
    }
    const out = new QualityInfo();
    try {
      const m = await CmsApi.detail(site, vodId);
      if (m !== null) {
        const groups = PlayListParser.parseGroups(m.playFrom, m.playUrl);
        const g = QualityProbe.pickDirect(groups);
        if (g !== null) {
          out.epCount = g.episodes.length;
          const url = g.episodes.length > 0 ? g.episodes[0].url : '';
          if (url.indexOf('.m3u8') > 0) {
            out.quality = await QualityProbe.fromM3u8(url);
          }
        }
      }
    } catch (e) {
      Logger.info(TAG, `probe fail ${site.key}|${vodId}: ${(e as Error).message}`);
    }
    if (out.quality.length > 0 || out.epCount > 0) {
      QualityProbe.write(key, out);
    }
    Logger.info(TAG, `${site.key}|${vodId}: q=${out.quality} eps=${out.epCount}`);
    return out;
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

  /** 读 m3u8 master 头部的 RESOLUTION（多档取最大宽度）；读不到返回空 */
  private static async fromM3u8(url: string): Promise<string> {
    try {
      const headers: Record<string, string> = {};
      headers['Range'] = 'bytes=0-2047'; // 只要头部；服务器不支持 Range 时也只是多收一点
      const text = await Http.getText(url, 5000, 8000, headers, '');
      let maxW = 0;
      const re = new RegExp('RESOLUTION=([0-9]+)x([0-9]+)', 'g');
      let mm = re.exec(text);
      while (mm !== null) {
        const w = Number(mm[1]);
        if (w > maxW) {
          maxW = w;
        }
        mm = re.exec(text);
      }
      return QualityProbe.labelOf(maxW);
    } catch (e) {
      return '';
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
      info.epCount = typeof o['n'] === 'number' ? o['n'] as number : 0;
      return info;
    } catch (e) {
      return null;
    }
  }

  private static write(key: string, v: QualityInfo): void {
    try {
      AppState.putString(key, JSON.stringify({ 'q': v.quality, 'n': v.epCount, '_t': Date.now() }));
    } catch (e) {
      // 缓存失败不影响结果
    }
  }
}
