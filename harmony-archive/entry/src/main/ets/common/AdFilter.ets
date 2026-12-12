/**
 * 广告识别引擎：从 HLS media 清单里识别并剔除「CDN 插播的广告分片」。
 *
 * 纯逻辑（文本进、文本出），不碰网络、不碰播放器 —— 因此可以被
 * 本机播放代理（ad/AdProxy）、运行时兜底 seek（Player）、投屏（cast/CastProxy）三处共用，
 * 保证「自动过滤」与「手动/兜底」语义完全一致。
 *
 * 事实基础（2026-11-06 **109 份真实清单**普查，18 个内置源 × 8 部片；含网页播放页解析）：
 *   注入器 A「ppvod」（❤量子资源2）：明文注释 `# ppvod-ad-injected v1`，7 段 / 25.8s
 *   注入器 B「adjump」（❤暴风资源）：分片绝对路径 `/video/adjump/time/*.ts`，9 段 / 25.8s
 *   静默型（影视|电影天堂、非凡资源部分片）：成对 DISCONTINUITY、同目录 md5 命名、无任何标记，4~5 段 / 15.8~19.1s
 *   共通：广告块整体 **4~9 段 / 15.8~25.8s**，位置在 296s / 1516s / 3834s 等（**从无片头广告**）
 *   另两类需放过：`#EXT-X-CUE-OUT/SCTE/DATERANGE` 实测 0 次；8/18 个源完全没有 DISCONTINUITY（无从识别）
 *
 * ★封装伪影（2026-11-06 新增闸门）：非凡资源部分片按「每 5 段一个 DISCONTINUITY」封装，
 *   全片 59~63 个块 / 每块约 20s，与真广告块形状完全重叠。唯一可靠区分是「候选块数量与覆盖率」：
 *   真广告 1~4 块 / 占全片 1.0~2.4%；伪影 59~63 块 / 98.9~99.8%。命中即整份放弃。
 *
 * 设计原则：**宁可漏跳过，也绝不误删正片。**
 * 所有规则按置信度分级，任何存疑情形一律走「安全闸门」放弃过滤、原样透传。
 */

const TAG: string = 'AdFilter';

/** 广告路径关键字（命中即高置信）。刻意不含 '/ad/' —— 太容易误伤正片路径 */
const AD_PATH_KEYS: string[] = [
  '/adjump/', '/advert/', '/advertisement/', '/preroll/', '/midroll/', '/ads/'
];

/** 明文广告标记：非 #EXT 注释里出现 ad-inject / ad_inject / adinject 等 */
const AD_MARK_RE: RegExp = /ad[-_ ]?inject/i;

/** 结构规则允许的广告块上限（分片数 / 时长）
 *  ★2026-11-06 按真实数据收紧：109 份真实清单里，广告块实测 4~9 段 / 15.8~25.8s，
 *    原 30 段 / 120s 给了 4~8 倍余量，等于把"误删一大段正片"的爆炸半径放大。
 *    60s 仍有 2.3 倍余量（容得下 2~3 条连播广告）。
 */
const MAX_AD_SEGS: number = 16;
const MAX_AD_MS: number = 60000;
/** 结构规则候选块的数量上限：超过即判「封装伪影」。
 *  实测分离度：真广告清单 1~4 块；非凡资源部分片的"每 5 段一个 DISCONTINUITY"封装 59~63 块。 */
const MAX_AD_BLOCKS: number = 8;
/** 结构规则候选块总时长占全片比例上限：超过同样判「封装伪影」（真广告 1.0%~2.4%，伪影 98.9%~99.8%） */
const MAX_CANDIDATE_RATIO: number = 0.2;
/** 结构规则要求：广告目录的分片数占全清单比例低于此值（防「正片中途换 CDN」被误判） */
const MAX_FOREIGN_RATIO: number = 0.2;
/** 安全闸门：剔除比例超过此值即判定误检，整体放弃 */
const ABORT_RATIO: number = 0.4;

/** 一个广告区间（**原始时间轴**坐标，ms）。未过滤播放器的坐标即此坐标。 */
export class AdRange {
  startMs: number = 0;
  endMs: number = 0;
  segCount: number = 0;
  /** 2=高置信（明文标记/广告路径/标准 CUE/同素材重复）；1=中置信（结构规则） */
  confidence: number = 0;
  /** 'marker' | 'ad-path' | 'cue' | 'repeat' | 'disc-prefix' */
  reason: string = '';
}

/** 过滤结果 */
export class AdFilterResult {
  /** 过滤后的清单文本；aborted 或未变更时为原文 */
  text: string = '';
  ads: AdRange[] = [];
  removedSegments: number = 0;
  removedMs: number = 0;
  changed: boolean = false;
  aborted: boolean = false;
  abortReason: string = '';
  isMaster: boolean = false;
  isLive: boolean = false;
  totalSegments: number = 0;
  totalMs: number = 0;
}

/** 一个分片：其前导标签行 + URI 行 */
class SegEntry {
  tags: string[] = [];
  uri: string = '';
  absUri: string = '';
  dir: string = '';
  durMs: number = 0;
  /** tags 里是否含 #EXT-X-DISCONTINUITY（即本分片开启了新块） */
  hasDisc: boolean = false;
}

/** 由 DISCONTINUITY 切出的连续分片块 */
class Block {
  start: number = 0;
  end: number = 0;       // 含
  hasLeftDisc: boolean = false;
  hasRightDisc: boolean = false;  // 右侧还有下一个切点（即「被成对包裹」）
}

export class AdFilter {
  // =====================================================================
  // 对外入口
  // =====================================================================

  /**
   * 识别并剔除广告分片。
   * @param playlistText media 清单原文（主清单会直接 aborted，由调用方另行处理变体 URI）
   * @param baseUrl      清单自身的 URL（用于把相对/根相对分片地址解析成绝对地址）
   */
  static filter(playlistText: string, baseUrl: string): AdFilterResult {
    const r = new AdFilterResult();
    const src = (playlistText === undefined || playlistText === null) ? '' : playlistText;
    r.text = src;
    if (src.length === 0 || src.indexOf('#EXTM3U') < 0) {
      r.aborted = true;
      r.abortReason = 'notm3u8';
      return r;
    }
    const hasStreamInf = src.indexOf('#EXT-X-STREAM-INF') >= 0;
    const hasExtinf = src.indexOf('#EXTINF') >= 0;
    // 闸门 1：主清单不在此过滤（只由调用方改写变体 URI）
    if (hasStreamInf && !hasExtinf) {
      r.isMaster = true;
      r.aborted = true;
      r.abortReason = 'master';
      return r;
    }
    r.isLive = src.indexOf('#EXT-X-ENDLIST') < 0;
    // 闸门 2：分片共享同一资源文件，剔除会破坏字节偏移
    if (src.indexOf('#EXT-X-BYTERANGE') >= 0) {
      r.aborted = true;
      r.abortReason = 'byterange';
      return r;
    }

    // ---- 解析 ----
    const head: string[] = [];
    const tail: string[] = [];
    const segs: SegEntry[] = [];
    const lines: string[] = src.split('\n');
    let pending: string[] = [];
    // ★ 分界点是「第一条 #EXTINF」而不是「第一条分片 URI」：
    //   #EXTINF 属于它后面那个分片的标签块。若用「是否见过分片 URI」来判断，
    //   第一条 #EXTINF 会被误归到 head，导致首个分片时长算成 0、广告区间整体偏移一个分片。
    let started = false;
    for (let i = 0; i < lines.length; i++) {
      let ln = lines[i];
      if (ln.length > 0 && ln.charAt(ln.length - 1) === '\r') {
        ln = ln.substring(0, ln.length - 1);
      }
      const t = ln.trim();
      if (t.length === 0 || t.charAt(0) === '#') {
        if (t.indexOf('#EXTINF') === 0) {
          started = true;
        }
        if (started) {
          pending.push(ln);
        } else {
          head.push(ln);
        }
        continue;
      }
      const s = new SegEntry();
      s.tags = pending;
      pending = [];
      s.uri = t;
      s.absUri = AdFilter.resolveUri(t, baseUrl);
      s.dir = AdFilter.dirOf(s.absUri);
      s.durMs = AdFilter.lastExtinfMs(s.tags);
      for (let k = 0; k < s.tags.length; k++) {
        if (s.tags[k].indexOf('#EXT-X-DISCONTINUITY') >= 0) {
          s.hasDisc = true;
          break;
        }
      }
      segs.push(s);
      started = true;
    }
    for (let i = 0; i < pending.length; i++) {
      tail.push(pending[i]);
    }

    r.totalSegments = segs.length;
    let totalMs = 0;
    for (let i = 0; i < segs.length; i++) {
      totalMs += segs[i].durMs;
    }
    r.totalMs = totalMs;
    // 闸门 7：解析异常
    if (segs.length < 2) {
      r.aborted = true;
      r.abortReason = 'unparsable';
      return r;
    }

    // ---- 分块（以「tags 含 DISCONTINUITY 的分片」为切点）----
    const cuts: number[] = [];
    for (let i = 0; i < segs.length; i++) {
      if (segs[i].hasDisc) {
        cuts.push(i);
      }
    }
    const blocks: Block[] = [];
    if (cuts.length === 0) {
      const b = new Block();
      b.start = 0;
      b.end = segs.length - 1;
      blocks.push(b);
    } else {
      if (cuts[0] > 0) {
        const b = new Block();
        b.start = 0;
        b.end = cuts[0] - 1;
        blocks.push(b);
      }
      for (let j = 0; j < cuts.length; j++) {
        const st = cuts[j];
        const en = (j + 1 < cuts.length) ? cuts[j + 1] - 1 : segs.length - 1;
        if (en < st) {
          continue;
        }
        const b = new Block();
        b.start = st;
        b.end = en;
        b.hasLeftDisc = true;
        b.hasRightDisc = (j + 1 < cuts.length);
        blocks.push(b);
      }
    }

    // ---- 主导目录（正片分片最多，其目录即主导）----
    const dirCount: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < segs.length; i++) {
      const d = segs[i].dir;
      const cur = dirCount.get(d);
      dirCount.set(d, (cur === undefined ? 0 : cur) + 1);
    }
    let dom = '';
    let domN = -1;
    dirCount.forEach((v: number, k: string) => {
      if (v > domN) {
        domN = v;
        dom = k;
      }
    });

    // ---- 同素材重复（R5）：块的 URI 序列出现 ≥2 次 ----
    const seqCount: Map<string, number> = new Map<string, number>();
    const seqKeys: string[] = [];
    for (let bi = 0; bi < blocks.length; bi++) {
      const key = AdFilter.blockKey(segs, blocks[bi]);
      seqKeys.push(key);
      const cur = seqCount.get(key);
      seqCount.set(key, (cur === undefined ? 0 : cur) + 1);
    }

    // ---- 逐块判定（第一遍：R1/R2/R3/R5 + 记录 R4 候选）----
    const isAd: boolean[] = [];
    const conf: number[] = [];
    const reason: string[] = [];
    /** R4 候选块的时长（-1 = 不是候选）。判定放第二遍，需先按全清单统计排除封装伪影 */
    const r4Ms: number[] = [];
    for (let bi = 0; bi < blocks.length; bi++) {
      const b = blocks[bi];
      const n = b.end - b.start + 1;
      let c = 0;
      let rs = '';

      // R1 明文标记（命中 ppvod 注入器）
      if (AdFilter.blockHasMarker(segs, b)) {
        c = 2;
        rs = 'marker';
      }
      // R2 广告路径字面（命中 adjump 注入器）
      if (c < 2 && AdFilter.blockHasAdPath(segs, b)) {
        c = 2;
        rs = 'ad-path';
      }
      // R3 标准 CUE / SCTE35 / DATERANGE（实测 0 次，未来兼容）
      if (c < 2 && AdFilter.blockHasCue(segs, b)) {
        c = 2;
        rs = 'cue';
      }
      // R5 同素材重复（两个注入器都命中：同一广告素材被插 2-3 次）
      if (c < 2 && n >= 2) {
        const k = seqKeys[bi];
        const cnt = seqCount.get(k);
        if (cnt !== undefined && cnt >= 2) {
          c = 2;
          rs = 'repeat';
        }
      }
      // R4 候选：**成对 DISCONTINUITY + 段数/时长在闸门内**。
      //   这里只记时长，判定放到第二遍 —— 必须先按全清单统计排除「封装伪影」（见下方闸门）。
      //
      // ★2026-10-15 真机实证：原规则额外要求"目录突变",但全哈希命名、分片躺在根目录的源
      //   目录恒同 → 规则被否决 → 明明有广告却报 clean（ffzy 36590 漏掉 19.6s / 17.4s 两段）。
      //   现改为：成对 DISCONTINUITY + 时长在闸门内即判广告；目录突变只用于升置信度。
      let cand = -1;
      if (c === 0 && b.hasLeftDisc && b.hasRightDisc && n <= MAX_AD_SEGS) {
        let d = 0;
        for (let i = b.start; i <= b.end; i++) {
          d += segs[i].durMs;
        }
        if (d <= MAX_AD_MS) {
          cand = d;
        }
      }
      r4Ms.push(cand);
      isAd.push(c > 0);
      conf.push(c);
      reason.push(rs);
    }

    // ---- 闸门 2.5：封装伪影（★2026-11-06 实测新增）----
    // 部分源把整片按「每 5 个分片一个 DISCONTINUITY」封装（非凡资源部分片）：
    // 全片 59~63 个块、每块 5 段约 20s，与真广告块（4~9 段 / 15.8~25.8s）**形状完全重叠**。
    // 唯一可靠的区分是数量与覆盖率：
    //   真广告清单：候选 1~4 块，占全片 1.0%~2.4%
    //   封装伪影：  候选 59~63 块，占全片 98.9%~99.8%
    // 命中即整份放弃结构规则（一个分片都不删）—— 宁可漏跳，绝不误删。
    // 注意：只统计「没被 R1/R2/R3/R5 命中」的候选，故带明文标记的真广告不会被这条闸门误伤。
    let r4Cnt = 0;
    let r4TotalMs = 0;
    for (let bi = 0; bi < r4Ms.length; bi++) {
      if (r4Ms[bi] >= 0) {
        r4Cnt++;
        r4TotalMs += r4Ms[bi];
      }
    }
    if (r4Cnt > 0 && (r4Cnt >= MAX_AD_BLOCKS
      || (totalMs > 0 && r4TotalMs > totalMs * MAX_CANDIDATE_RATIO))) {
      r.aborted = true;
      r.abortReason = 'packaging';
      return r;
    }

    // ---- 第二遍：对剩下的 R4 候选做结构判定 ----
    for (let bi = 0; bi < blocks.length; bi++) {
      if (r4Ms[bi] < 0) {
        continue;
      }
      const b = blocks[bi];
      let allForeign = true;
      const fDirs: string[] = [];
      for (let i = b.start; i <= b.end; i++) {
        if (segs[i].dir === dom) {
          allForeign = false;
          continue;
        }
        let hit: boolean = false;
        for (let k = 0; k < fDirs.length; k++) {
          if (fDirs[k] === segs[i].dir) {
            hit = true;
            break;
          }
        }
        if (!hit) {
          fDirs.push(segs[i].dir);
        }
      }
      // 块内"最主要的外来目录"在整条清单里有多少分片（越稀有越像广告）。
      // 取最大值是保守口径：只要有一个外来目录在清单里很常见，就不升级为高置信。
      let fn = 0;
      for (let k = 0; k < fDirs.length; k++) {
        const tot = dirCount.get(fDirs[k]);
        const v = (tot === undefined ? 0 : tot);
        if (v > fn) {
          fn = v;
        }
      }
      if (allForeign && fn < segs.length * MAX_FOREIGN_RATIO) {
        conf[bi] = 2;
        reason[bi] = 'disc-prefix';
      } else {
        conf[bi] = 1;
        reason[bi] = 'disc-block';
      }
      isAd[bi] = true;
    }

    // 闸门 3：live 滚动窗口语义敏感，只允许高置信规则
    if (r.isLive) {
      for (let bi = 0; bi < blocks.length; bi++) {
        if (conf[bi] < 2) {
          isAd[bi] = false;
          conf[bi] = 0;
          reason[bi] = '';
        }
      }
    }

    // ---- 统计 + 安全闸门 4/5 ----
    let removedSegs = 0;
    let removedMs = 0;
    for (let bi = 0; bi < blocks.length; bi++) {
      if (!isAd[bi]) {
        continue;
      }
      const b = blocks[bi];
      for (let i = b.start; i <= b.end; i++) {
        removedSegs++;
        removedMs += segs[i].durMs;
      }
    }
    if (removedSegs === 0) {
      return r; // 未检出：changed=false，原样返回（干净源的常态）
    }
    if (removedSegs >= segs.length) {
      r.aborted = true;
      r.abortReason = 'all';
      return r;
    }
    if (removedSegs > segs.length * ABORT_RATIO || (totalMs > 0 && removedMs > totalMs * ABORT_RATIO)) {
      r.aborted = true;
      r.abortReason = 'ratio';
      return r;
    }

    // ---- 重建文本 ----
    // ★2026-11-06 真机实证修正：**拼接处必须保留一条 `#EXT-X-DISCONTINUITY`**。
    //   删掉广告块后，前后正片的 PTS 是跳变的（中间少了一段），按 HLS 规范必须声明不连续；
    //   旧实现会把「下一块首分片上的那条 DISC」也剥掉，导致 AVPlayer 的总时长估算偏移
    //   （实测 3193.04s 的清单报成 3199.24s，差 6.2s），seek 跨拼接点时也可能音画不同步。
    //   现在什么都不剥：广告块自己的左 DISC 随块一起消失，下一块首分片的那条保留 —— 恰好一条。
    const out: string[] = [];
    for (let i = 0; i < head.length; i++) {
      out.push(head[i]);
    }
    // 前缀累计时长（算广告区间用）
    const prefixMs: number[] = [];
    let cum = 0;
    for (let i = 0; i < segs.length; i++) {
      prefixMs.push(cum);
      cum += segs[i].durMs;
    }
    for (let bi = 0; bi < blocks.length; bi++) {
      const b = blocks[bi];
      if (isAd[bi]) {
        const ar = new AdRange();
        ar.startMs = prefixMs[b.start];
        ar.endMs = prefixMs[b.end] + segs[b.end].durMs;
        ar.segCount = b.end - b.start + 1;
        ar.confidence = conf[bi];
        ar.reason = reason[bi];
        r.ads.push(ar);
        continue;
      }
      for (let i = b.start; i <= b.end; i++) {
        const s = segs[i];
        for (let k = 0; k < s.tags.length; k++) {
          out.push(s.tags[k]);
        }
        out.push(s.uri);
      }
    }
    for (let i = 0; i < tail.length; i++) {
      out.push(tail[i]);
    }

    r.text = out.join('\n');
    r.removedSegments = removedSegs;
    r.removedMs = removedMs;
    r.changed = true;
    return r;
  }

  // =====================================================================
  // 判定辅助
  // =====================================================================

  /** R1：块内任一标签行是「非 #EXT 注释」且匹配广告注入标记 */
  private static blockHasMarker(segs: SegEntry[], b: Block): boolean {
    for (let i = b.start; i <= b.end; i++) {
      const tags = segs[i].tags;
      for (let k = 0; k < tags.length; k++) {
        const t = tags[k].trim();
        if (t.length < 2 || t.charAt(0) !== '#') {
          continue;
        }
        if (t.indexOf('#EXT') === 0) {
          continue; // 标准标签，不是注释
        }
        if (AD_MARK_RE.test(t)) {
          return true;
        }
      }
    }
    return false;
  }

  /** R2：块内任一分片地址命中广告路径关键字 */
  private static blockHasAdPath(segs: SegEntry[], b: Block): boolean {
    for (let i = b.start; i <= b.end; i++) {
      const u = segs[i].absUri.toLowerCase();
      for (let k = 0; k < AD_PATH_KEYS.length; k++) {
        if (u.indexOf(AD_PATH_KEYS[k]) >= 0) {
          return true;
        }
      }
    }
    return false;
  }

  /** R3：块内标签含标准广告 cue / SCTE-35 / DATERANGE */
  private static blockHasCue(segs: SegEntry[], b: Block): boolean {
    for (let i = b.start; i <= b.end; i++) {
      const tags = segs[i].tags;
      for (let k = 0; k < tags.length; k++) {
        const t = tags[k];
        if (t.indexOf('#EXT-X-CUE-OUT') >= 0 || t.indexOf('#EXT-X-CUE-IN') >= 0
          || t.indexOf('#EXT-X-SCTE35') >= 0 || t.indexOf('#EXT-X-DATERANGE') >= 0
          || t.indexOf('#EXT-X-ASSET') >= 0) {
          return true;
        }
      }
    }
    return false;
  }

  /** 块的 URI 序列指纹（用于「同素材重复」判定） */
  private static blockKey(segs: SegEntry[], b: Block): string {
    let s = '';
    for (let i = b.start; i <= b.end; i++) {
      s += segs[i].absUri;
      s += '|';
    }
    return s;
  }

  // =====================================================================
  // URI 工具
  // =====================================================================

  /** 把相对 / 根相对 / 协议相对地址解析为绝对地址 */
  static resolveUri(uri: string, base: string): string {
    if (uri.indexOf('http://') === 0 || uri.indexOf('https://') === 0) {
      return uri;
    }
    const b = (base === undefined || base === null) ? '' : base;
    if (uri.indexOf('//') === 0) {
      const i = b.indexOf('://');
      return (i > 0 ? b.substring(0, i) : 'https') + ':' + uri;
    }
    const schemeEnd = b.indexOf('://');
    if (schemeEnd < 0) {
      return uri;
    }
    if (uri.charAt(0) === '/') {
      const hostEnd = b.indexOf('/', schemeEnd + 3);
      return hostEnd < 0 ? b + uri : b.substring(0, hostEnd) + uri;
    }
    const q = b.indexOf('?');
    const clean = q >= 0 ? b.substring(0, q) : b;
    const slash = clean.lastIndexOf('/');
    if (slash < 0) {
      return uri;
    }
    return clean.substring(0, slash + 1) + uri;
  }

  /** 取绝对地址的目录（含末尾 '/'），用于「目录突变」判定 */
  static dirOf(absUri: string): string {
    const q = absUri.indexOf('?');
    const clean = q >= 0 ? absUri.substring(0, q) : absUri;
    const slash = clean.lastIndexOf('/');
    return slash < 0 ? '' : clean.substring(0, slash + 1);
  }

  /** 取标签块里最后一条 #EXTINF 的时长（ms） */
  static lastExtinfMs(tags: string[]): number {
    for (let i = tags.length - 1; i >= 0; i--) {
      const t = tags[i].trim();
      if (t.indexOf('#EXTINF:') !== 0) {
        continue;
      }
      let v = t.substring(8).trim();
      const c = v.indexOf(',');
      if (c >= 0) {
        v = v.substring(0, c).trim();
      }
      const f = parseFloat(v);
      return isNaN(f) ? 0 : Math.round(f * 1000);
    }
    return 0;
  }

  /**
   * 取主清单里码率最高的变体 URI（运行时兜底需要它才能拿到 media 清单）。
   * 取不到返回空串。
   */
  static firstVariant(text: string): string {
    const lines: string[] = text.split('\n');
    let best = '';
    let bestBw = -1;
    let cur = -1;
    for (let i = 0; i < lines.length; i++) {
      const s = lines[i].trim();
      if (s.indexOf('#EXT-X-STREAM-INF') === 0) {
        const m = /BANDWIDTH=(\d+)/.exec(s);
        cur = m === null ? 0 : parseInt(m[1], 10);
        if (isNaN(cur)) {
          cur = 0;
        }
      } else if (s.length > 0 && s.charAt(0) !== '#' && cur >= 0) {
        if (cur > bestBw) {
          bestBw = cur;
          best = s;
        }
        cur = -1;
      }
    }
    return best;
  }

  /** 该地址是否像 HLS 清单（仅按扩展名粗判，供调用方决定要不要走代理） */
  static looksHls(url: string): boolean {
    const u = (url === undefined || url === null) ? '' : url.toLowerCase();
    const q = u.indexOf('?');
    const clean = q >= 0 ? u.substring(0, q) : u;
    return clean.indexOf('.m3u8') >= 0 || clean.indexOf('/hls/') >= 0 || clean.indexOf('m3u') >= 0;
  }
}
