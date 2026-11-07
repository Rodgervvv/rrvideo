import { Logger } from '../common/Logger';
import { AppState } from '../model/AppState';
import { Movie } from '../model/Models';
import { PosterCache, CacheTier } from '../common/PosterCache';
import { DoubanApi, DoubanInfo } from './DoubanApi';
import { BaikeApi, BaikeInfo } from './BaikeApi';
import { TvmazeApi, TvmazeShow } from './TvmazeApi';

const TAG: string = 'Cover';
const HIT_PREFIX: string = 'cover_v1|';
const TTL_HIT: number = 7 * 24 * 3600 * 1000;
const HIT_MAX: number = 300;

/** 一个候选封面（尚未验证可下载） */
export class CoverCandidate {
  url: string = '';
  source: string = ''; // origin | douban | baike | tvmaze
  confidence: number = 0;
}

/** 单次解析的过程状态（由调用方持有，跨多次 next() 复用） */
export class CoverResult {
  reason: string = 'no-source'; // no-source | rate-limited | network | timeout
}

/**
 * 封面源链（2026-11-06）。
 *
 * 背景：首屏大图原先把「高清」绑死在豆瓣一条路上，还要求 `confidence>=2` + URL 含
 * `l_ratio_poster`。任一条不满足就永久停在源站 270×405（用户报障「等很久也不变高清」）。
 *
 * 现在的顺序（每一步都可能提前返回）：
 *   ① 源站 URL 原地升清（0 网络）
 *   ② 豆瓣缓存（0 网络）
 *   ③ 豆瓣匹配（≤2 请求，受限流与 heroTried 控制）
 *   ④ 百度百科（≤2 请求，中文覆盖好、224ms）
 *   ⑤ TVmaze（≤1 请求，无需 key，海报 1250×1800）
 *   ⑥ 放弃，保留低清（fail-open）
 *
 * ★任何候选都必须**下载成功**才算命中：豆瓣 l_ratio 有概率 403/404，
 *   拼出 URL 不等于能看。验证与落盘统一在 `materialize()`。
 * ★每个源独立记否定：豆瓣没收录**不会**把百科/TVmaze 也锁死。
 */
export class CoverApi {
  /** 零网络：读上一次解析成功的结果 */
  static cached(siteKey: string, vodId: string): CoverCandidate | null {
    const key = `${HIT_PREFIX}${siteKey}|${vodId}`;
    const raw = AppState.getString(key, '');
    if (raw.length === 0) {
      return null;
    }
    try {
      const o = JSON.parse(raw) as Record<string, Object>;
      const t = typeof o['_t'] === 'number' ? o['_t'] as number : 0;
      if (Date.now() - t >= TTL_HIT) {
        return null;
      }
      const url = `${o['url']}` === 'undefined' ? '' : `${o['url']}`;
      if (url.length === 0) {
        return null;
      }
      const c = new CoverCandidate();
      c.url = url;
      c.source = `${o['src']}` === 'undefined' ? '' : `${o['src']}`;
      c.confidence = 2;
      return c;
    } catch (e) {
      return null;
    }
  }

  private static commit(m: Movie, c: CoverCandidate): void {
    try {
      AppState.putString(`${HIT_PREFIX}${m.siteKey}|${m.vodId}`,
        JSON.stringify({ 'url': c.url, 'src': c.source, '_t': Date.now() }));
      AppState.trimCache(HIT_PREFIX, HIT_MAX);
    } catch (e) {
      // 静默：缓存只是省请求
    }
  }

  /** 源站 URL 原地升清（0 网络，纯字符串） */
  static upgradeInPlace(u: string): string {
    if (u.length === 0) {
      return u;
    }
    if (u.indexOf('doubanio.com') >= 0) {
      return DoubanApi.largerCover(u);
    }
    if (u.indexOf('bcebos.com') >= 0) {
      return BaikeApi.largerCover(u);
    }
    return u; // 采集站自托管图无通用升清规则，交给后续源
  }

  /**
   * 取下一个候选；`tried` 由调用方持有（同一次解析内去重、失败源跳过）。
   * 返回 null 时看 `result.reason`：`rate-limited` 表示被豆瓣限流卡住（调用方应暂停并返还预算）。
   */
  static async next(m: Movie, tried: Set<string>, result: CoverResult): Promise<CoverCandidate | null> {
    result.reason = 'no-source';

    // ① 源站升清（豆瓣/百科自家图床才有规则）
    if (!tried.has('origin')) {
      tried.add('origin');
      const up = CoverApi.upgradeInPlace(m.pic);
      if (up.length > 0 && up !== m.pic) {
        const c = new CoverCandidate();
        c.url = up;
        c.source = 'origin';
        c.confidence = 2;
        return c;
      }
    }

    // ② 豆瓣缓存 ③ 豆瓣匹配
    if (!tried.has('douban')) {
      const cached = DoubanApi.cachedOnly(m.siteKey, m.vodId);
      if (cached !== null) {
        tried.add('douban');
        const c = CoverApi.fromDouban(cached);
        if (c !== null) {
          return c;
        }
      } else if (DoubanApi.rateLimited()) {
        // ★不写 tried：限流期过了还能再来；但百科/TVmaze 是独立源，继续走
        result.reason = 'rate-limited';
      } else {
        tried.add('douban');
        const info = await DoubanApi.cachedMatch(m, 0);
        if (info !== null) {
          const c = CoverApi.fromDouban(info);
          if (c !== null) {
            return c;
          }
        }
      }
    }

    // ④ 百度百科
    if (!tried.has('baike')) {
      tried.add('baike');
      const bk: BaikeInfo | null = await BaikeApi.cachedMatch(m);
      if (bk !== null && bk.coverUrl.length > 0 && bk.confidence >= 2) {
        const c = new CoverCandidate();
        c.url = BaikeApi.largerCover(bk.coverUrl);
        c.source = 'baike';
        c.confidence = bk.confidence;
        return c;
      }
    }

    // ⑤ TVmaze（放链尾：国内可达性未在移动网络验证，失败只影响自己）
    if (!tried.has('tvmaze')) {
      tried.add('tvmaze');
      const show: TvmazeShow | null = await TvmazeApi.match(m);
      if (show !== null && show.image.length > 0) {
        const c = new CoverCandidate();
        c.url = show.image;
        c.source = 'tvmaze';
        c.confidence = 2;
        return c;
      }
    }

    return null;
  }

  /**
   * 验证 + 落盘：下载成功返回 `file://<path>` 并写 `cover_v1|`，失败返回空串。
   * ★必须先落盘再换 UI：这样换 URL 时命中本地文件，解码快、不闪网络等待。
   */
  static async materialize(m: Movie, c: CoverCandidate): Promise<string> {
    const local = await PosterCache.fetchTo(c.url, CacheTier.HIGH);
    if (local.length > 0) {
      CoverApi.commit(m, c);
    }
    return local;
  }

  /** 豆瓣封面闸门：confidence≥2，或「标题精确 + 年份相同」的 coverOk */
  private static fromDouban(info: DoubanInfo): CoverCandidate | null {
    if (info.coverUrl.length === 0) {
      return null;
    }
    if (!info.coverOk && info.confidence < 2) {
      return null;
    }
    const up = DoubanApi.largerCover(info.coverUrl);
    if (up.indexOf('l_ratio_poster') < 0) {
      // 非豆瓣图床（或形态不是 l_ratio）：内容仍是原图，不保证比源站大，保守放弃
      return null;
    }
    const c = new CoverCandidate();
    c.url = up;
    c.source = 'douban';
    c.confidence = info.confidence;
    Logger.info(TAG, `douban cover: ${info.title} coverOk=${info.coverOk} conf=${info.confidence}`);
    return c;
  }
}
