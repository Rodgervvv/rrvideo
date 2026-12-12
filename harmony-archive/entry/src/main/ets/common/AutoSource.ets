import { Site, Movie, PlayGroup } from '../model/Models';
import { AppState } from '../model/AppState';
import { CmsApi } from '../api/CmsApi';
import { PlayListParser } from '../api/CmsJsonApi';
import { TitleKey } from './TitleKey';
import { LinkCheck } from './LinkCheck';
import { Logger } from './Logger';

/**
 * §2.1 播放失败自动换源（影视仓 AutoChangeParseManager 的机制移植）：
 * 聚合搜索全部可用源 → 命中项按响应延迟排序 → 逐个 detail 取**当前集数**的播放地址 →
 * 直链有效性校验（LinkCheck）→ 回调宿主完成就地切换（保持集数与进度）。
 *
 * 策略护栏：
 * - 每片每次播放会话最多尝试 3 个源（防雪崩）；失败源进本次会话黑名单；
 * - 换片/换集重置会话；用户手动操作（换集/换线路/退出）调 cancel() 作废在途流水线（代次号）；
 * - AutoSource 不反向依赖页面：切换结果通过 onSwitched 回调交还宿主执行。
 */
const TAG: string = 'AutoSource';

/** 宿主注入的上下文与回调（Player） */
export class AutoSourceCtx {
  siteKey: string = '';       // 当前源（排除）
  vodName: string = '';       // 片名（聚合搜索关键词 + 归一化匹配）
  episodeIndex: number = 0;   // 当前集数（切源后保持）
  positionMs: number = 0;     // 当前播放位置（切源后续播）
  /** 进度文案；空串 = 清除进度显示 */
  onProgress: (text: string) => void = () => {};
  /** 切换成功：宿主负责就地重载（site/groups/groupIndex/episodeIndex/续播位置） */
  onSwitched: (site: Site, vodId: string, name: string, groups: PlayGroup[],
    groupIndex: number, episodeIndex: number, positionMs: number) => void = () => {};
}

class AutoCandidate {
  site: Site = new Site();
  vodId: string = '';
  name: string = '';
  probeMs: number = -1; // -1=探测失败沉底
}

const MAX_TRIES: number = 3;      // 每会话最多尝试的源数
const SEARCH_CONC: number = 6;    // 聚合搜索并发
const PROBE_CONC: number = 4;     // 命中延迟探测并发
const MAX_CANDIDATES: number = 12; // 参与测速的命中上限（防大配置拖长流水线）

export class AutoSource {
  private static seq: number = 0;           // 代次号：cancel/新会话使在途回调作废
  private static sessionKey: string = '';
  private static tried: number = 0;
  private static blacklist: Set<string> = new Set<string>();

  /** 用户手动操作（换集/换线路/退出播放页）时作废在途流水线 */
  static cancel(): void {
    AutoSource.seq++;
  }

  static async tryAutoSwitch(ctx: AutoSourceCtx): Promise<boolean> {
    if (!AppState.playAutoSource()) {
      return false;
    }
    if (ctx.vodName.length === 0) {
      return false;
    }
    const gen = ++AutoSource.seq;
    // 换片/换集重置会话计数与黑名单（同一片同一集的多次失败共享一次会话额度）
    const key = `${TitleKey.seriesKey(ctx.vodName)}|ep${ctx.episodeIndex}`;
    if (key !== AutoSource.sessionKey) {
      AutoSource.sessionKey = key;
      AutoSource.tried = 0;
      AutoSource.blacklist = new Set<string>();
    }
    if (AutoSource.tried >= MAX_TRIES) {
      Logger.info(TAG, `tries exhausted (${AutoSource.tried}/${MAX_TRIES}), give up`);
      return false;
    }

    // 1. 聚合搜索：跳过当前源/黑名单/置底/不可运行源
    ctx.onProgress('播放失败，正在查找备用源...');
    const sites: Site[] = [];
    for (let i = 0; i < AppState.sites.length; i++) {
      const s = AppState.sites[i];
      if (!s.searchable || !s.runnable || s.key === ctx.siteKey) {
        continue;
      }
      if (AppState.isSiteDemoted(s.key) || AutoSource.blacklist.has(s.key)) {
        continue;
      }
      sites.push(s);
    }
    const hits: AutoCandidate[] = [];
    let next = 0;
    let done = 0;
    const worker = async (): Promise<void> => {
      while (true) {
        if (gen !== AutoSource.seq) {
          return;
        }
        const i = next;
        next++;
        if (i >= sites.length) {
          return;
        }
        const site = sites[i];
        try {
          const vp = await CmsApi.search(site, ctx.vodName, 1);
          if (gen !== AutoSource.seq) {
            return;
          }
          for (let k = 0; k < vp.list.length; k++) {
            const m = vp.list[k];
            if (AutoSource.matchName(ctx.vodName, m.name)) {
              const c = new AutoCandidate();
              c.site = site;
              c.vodId = m.vodId;
              c.name = m.name;
              if (hits.length < MAX_CANDIDATES) {
                hits.push(c);
              }
              break; // 每源只取第一条命中
            }
          }
        } catch (e) {
          // 单源搜索失败忽略（自动换源场景源质量参差，逐个放弃即可）
        }
        done++;
        if (done % 8 === 0 && gen === AutoSource.seq) {
          ctx.onProgress(`已搜索 ${done}/${sites.length} 个源...`);
        }
      }
    };
    const workers: Promise<void>[] = [];
    const n = Math.min(SEARCH_CONC, sites.length);
    for (let w = 0; w < n; w++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    if (gen !== AutoSource.seq || hits.length === 0) {
      return false;
    }

    // 2. 命中项按源响应延迟排序（并发 4；失败的沉底）
    ctx.onProgress(`找到 ${hits.length} 个备用源，正在测速...`);
    await AutoSource.probeAll(hits, gen);
    if (gen !== AutoSource.seq) {
      return false;
    }
    hits.sort((a: AutoCandidate, b: AutoCandidate) => a.probeMs - b.probeMs);

    // 3. 逐候选：detail → 选集 → 直链校验 → 切换（受会话尝试数约束）
    for (let i = 0; i < hits.length; i++) {
      if (gen !== AutoSource.seq) {
        return false;
      }
      if (AutoSource.tried >= MAX_TRIES) {
        break;
      }
      AutoSource.tried++;
      const c = hits[i];
      ctx.onProgress(`正在切换到「${c.site.name}」...`);
      Logger.info(TAG, `try #${AutoSource.tried}: ${c.site.name} ${c.name}`);
      const prepared = await AutoSource.prepareCandidate(c, ctx.episodeIndex);
      if (gen !== AutoSource.seq) {
        return false;
      }
      if (prepared !== null) {
        ctx.onProgress('');
        ctx.onSwitched(c.site, c.vodId, c.name, prepared.groups, prepared.groupIndex,
          prepared.episodeIndex, ctx.positionMs);
        return true;
      }
      AutoSource.blacklist.add(c.site.key); // 本次会话不再碰它
    }
    ctx.onProgress('');
    return false;
  }

  private static async probeAll(hits: AutoCandidate[], gen: number): Promise<void> {
    let next = 0;
    const worker = async (): Promise<void> => {
      while (true) {
        if (gen !== AutoSource.seq) {
          return;
        }
        const i = next;
        next++;
        if (i >= hits.length) {
          return;
        }
        const c = hits[i];
        try {
          const ms = await CmsApi.probe(c.site);
          c.probeMs = ms >= 0 ? ms : -1;
        } catch (e) {
          c.probeMs = -1;
        }
      }
    };
    const workers: Promise<void>[] = [];
    for (let w = 0; w < Math.min(PROBE_CONC, hits.length); w++) {
      workers.push(worker());
    }
    await Promise.all(workers);
  }

  private static async prepareCandidate(c: AutoCandidate, episodeIndex: number): Promise<Prepared | null> {
    try {
      const m: Movie | null = await CmsApi.detail(c.site, c.vodId, true);
      if (m === null) {
        return null;
      }
      const groups = AutoSource.preferDirect(PlayListParser.parseGroups(m.playFrom, m.playUrl));
      if (groups.length === 0) {
        return null;
      }
      const groupIndex = 0;
      const eps = groups[groupIndex].episodes;
      if (eps.length === 0) {
        return null;
      }
      const idx = Math.min(Math.max(episodeIndex, 0), eps.length - 1);
      // type3 源的选集是待解析的 Spider 入参，不是直链——交给 Player 正常解析链路，
      // 这里跳过直链校验（校验了反而要把 play() 跑两遍）
      if (c.site.type !== 3) {
        const url = eps[idx].url;
        const headers: Record<string, string> = {};
        const origin = url.indexOf('//');
        if (origin > 0) {
          const slash = url.indexOf('/', origin + 2);
          const o = slash > 0 ? url.substring(0, slash) : url;
          headers['Referer'] = `${o}/`;
        }
        const playable = await LinkCheck.ok(url, Object.keys(headers).length > 0 ? headers : null);
        if (!playable) {
          Logger.info(TAG, `candidate dead link: ${c.site.name} ${url.substring(0, 80)}`);
          return null;
        }
      }
      const p = new Prepared();
      p.groups = groups;
      p.groupIndex = groupIndex;
      p.episodeIndex = idx;
      return p;
    } catch (e) {
      Logger.info(TAG, `candidate failed: ${c.site.name} ${(e as Error).message}`);
      return null;
    }
  }

  /** 有直链组（m3u8/mp4）时只保留直链组——与 Detail.preferDirect 同一语义 */
  private static preferDirect(groups: PlayGroup[]): PlayGroup[] {
    const direct: PlayGroup[] = [];
    for (let i = 0; i < groups.length; i++) {
      const g = groups[i];
      if (g.episodes.length === 0) {
        continue;
      }
      const u = g.episodes[0].url.toLowerCase();
      if (u.indexOf('.m3u8') > 0 || u.indexOf('.mp4') > 0) {
        direct.push(g);
      }
    }
    return direct.length > 0 ? direct : groups;
  }

  // 片名匹配：与 Detail.matchName 同一语义（归一化后相等，或双向包含且短边 ≥4 字）
  static matchName(query: string, result: string): boolean {
    const q = AutoSource.normName(query);
    const r = AutoSource.normName(result);
    if (q.length === 0 || r.length === 0) {
      return false;
    }
    if (q === r) {
      return true;
    }
    if (r.indexOf(q) >= 0 || q.indexOf(r) >= 0) {
      return Math.min(q.length, r.length) >= 4;
    }
    return false;
  }

  private static normName(s: string): string {
    const puncts: string[] = [' ', '\t', '\r', '\n', '(', ')', '[', ']', '{', '}', '<', '>',
      '《', '》', '「', '」', '【', '】', '·', '•', '-', '_', '—', '.', ',', '!', '?', ';', ':',
      '\'', '"', '|', '/', '\\', '~', '`', '@', '#', '$', '%', '^', '&', '*', '+', '=',
      '，', '。', '！', '？', '；', '：', '、', '“', '”', '‘', '’', '…'];
    let out = '';
    for (let i = 0; i < s.length; i++) {
      const code = s.charCodeAt(i);
      let ch = s.charAt(i);
      if (code >= 0xFF01 && code <= 0xFF5E) {
        ch = String.fromCharCode(code - 0xFEE0); // 全角 ASCII → 半角
      } else if (code === 0x3000) {
        ch = ' ';
      }
      if (puncts.indexOf(ch) < 0) {
        out += ch.toLowerCase();
      }
    }
    return out;
  }
}

class Prepared {
  groups: PlayGroup[] = [];
  groupIndex: number = 0;
  episodeIndex: number = 0;
}
