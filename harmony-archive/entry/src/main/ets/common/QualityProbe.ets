import { Site, PlayGroup } from '../model/Models';
import { PlayListParser } from '../api/CmsJsonApi';
import { CmsApi } from '../api/CmsApi';
import { AppState } from '../model/AppState';
import { Http } from '../api/Http';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { Logger } from './Logger';

const TAG: string = 'Quality';
const PREFIX: string = 'qos_v3|';
const TTL: number = 12 * 3600 * 1000; // 12 小时：片源文件不会频繁变，但也不能永久

/** 单源探测硬上限：任何一步悬挂（readTimeout 偶发失效）都必须在这里被砍断 */
const HARD_TIMEOUT_MS: number = 8000;
/** m3u8 头只有 ~2KB，短超时足够；慢的直接放弃，不拖队列 */
const M3U8_CONNECT: number = 3000;
const M3U8_READ: number = 4000;
/** 分片头部只需覆盖 PAT/PMT/首个 PES（实测 SPS 在第 1~2 个 TS 包内） */
const SEG_CONNECT: number = 4000;
const SEG_READ: number = 5000;
const SEG_PROBE_BYTES: number = 32768;

/**
 * 换源分辨率探测（2026-11-13 第六十二批，第六十三批两次重写）。
 *
 * ★三级取数（越靠前越便宜，取不到才降级）：
 *   1. m3u8 master 的 #EXT-X-STREAM-INF RESOLUTION —— 1 次 ~2KB 请求，最便宜
 *   2. 单码率 m3u8 → 取首个 .ts 分片头部 → AES-128 解密 → 解析 TS 里 H.264 SPS
 *      （实测：光速 1920×1080、新浪 720×944；这才是"实际编码分辨率"，
 *        比 master 的 RESOLUTION 还准 —— 那个常是裁剪前的档位标注）
 *   3. 播放时 videoSizeChange 回填（连分片都拿不到的源兜底）
 *
 * ★为什么需要第 2 级：大量源（光速/新浪/暴风/百度…）的 m3u8 是**单码率媒体列表**，
 *   文件里只有 #EXTINF + .ts，没有 RESOLUTION；但每个 .ts 都是 MPEG-TS，
 *   里面 H.264 的 SPS 含真实宽高 —— 解出来即可，无需播放。
 *
 * 实测格式（2026-11-13）：
 *   #EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x0000…（相对路径，取 m3u8 同目录）
 *   #EXTINF:… \n https://cdn/…/plist0.ts
 *   TS：sync 0x47 / 188 字节包，PAT(PID0) → PMT → stream_type 0x1B(H.264) → PES → SPS
 */
export class QualityInfo {
  quality: string = ''; // 档位标签（'4K'/'1080P'/…）；仅内部兜底，UI 显示宽高
  width: number = 0;    // 实测最大宽度（0 = 未知）
  height: number = 0;   // 与宽度同一档的高度
  epCount: number = 0;  // 该源实际可播集数（直链组的集标签数；0 = 未知）

  /** UI 文案：1920×1080；未知返回空 */
  label(): string {
    if (this.width <= 0 || this.height <= 0) {
      return '';
    }
    return `${this.width}×${this.height}`;
  }
}

/** m3u8 头部解析结果 */
class M3u8Head {
  width: number = 0;
  height: number = 0;
  keyUri: string = '';
  ivHex: string = '';
  seg: string = '';
  fmp4: boolean = false; // #EXT-X-MAP：初始化段分离，SPS 在 init 里，本版不解析
}

/** 位读取器（SPS 解析用，exp-golomb） */
class BitReader {
  private b: Uint8Array;
  private pos: number = 0;

  constructor(b: Uint8Array) {
    this.b = b;
  }

  u(n: number): number {
    let v: number = 0;
    for (let i = 0; i < n; i++) {
      const byte = this.b[this.pos >> 3];
      const bit = (byte >> (7 - (this.pos & 7))) & 1;
      v = (v << 1) | bit;
      this.pos++;
    }
    return v;
  }

  ue(): number {
    let lz: number = 0;
    while (this.u(1) === 0) {
      lz++;
      if (lz > 32) {
        return 0;
      }
    }
    if (lz === 0) {
      return 0;
    }
    return (1 << lz) - 1 + this.u(lz);
  }

  se(): number {
    const k = this.ue();
    return (k & 1) === 1 ? (k + 1) / 2 : -(k / 2);
  }
}

export class QualityProbe {
  /**
   * 探测（首选路径）：直接用搜索结果里的播放地址，零 detail 往返。
   */
  static async probePlay(siteKey: string, vodId: string, playFrom: string,
    playUrl: string): Promise<QualityInfo> {
    const key = `${PREFIX}${siteKey}|${vodId}`;
    const cached = QualityProbe.read(key);
    // 完整命中才直接返回；只有集数没分辨率说明上次失败（如分片超时）→ 允许重探，
    // 否则一条失败记录会锁住 12 小时（实测百度源一次超时后一直空白）。
    if (cached !== null && cached.width > 0) {
      return cached;
    }
    if (cached !== null && QualityProbe.failed.get(key) === true) {
      return cached; // 本次会话已重试过仍失败，别再打
    }
    const out = new QualityInfo();
    if (cached !== null) {
      out.epCount = cached.epCount; // 先沿用已知集数
    }
    if (playUrl.length === 0) {
      return out;
    }
    try {
      const r = await QualityProbe.withDeadline(() => QualityProbe.inspect(playFrom, playUrl), out);
      if (r.epCount === 0 && cached !== null) {
        r.epCount = cached.epCount;
      }
      QualityProbe.cache(key, r);
      if (r.width <= 0) {
        QualityProbe.failed.set(key, true);
      }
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

  /** 解析分组 → 选直链组 → 集数 + 分辨率（master 优先，单码率降级到分片 SPS） */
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
      const head = await QualityProbe.readM3u8(url);
      out.width = head.width;
      out.height = head.height;
      // 单码率列表没有 RESOLUTION → 取首个分片解 SPS（真实编码分辨率）
      if (out.width === 0 && !head.fmp4 && head.seg.length > 0) {
        const wh = await QualityProbe.fromTs(head, url);
        out.width = wh[0];
        out.height = wh[1];
      }
      out.quality = QualityProbe.labelOf(out.width);
    }
    return out;
  }

  /**
   * 播放时回填（第 3 级兜底）：
   * 极少数源连分片都拿不到（防盗链/加密方式未知），只有真解码后才知道分辨率，
   * 由播放器 videoSizeChange 回填，下次开换源就能看到宽高。
   * 已有分辨率的缓存不覆盖。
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
  /** 本次会话探测失败过的 key：避免同一片反复重试拖慢列表 */
  private static failed: Map<string, boolean> = new Map<string, boolean>();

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

  /** 读 m3u8 头部：master 的 RESOLUTION + 单码率时的首个分片/密钥信息 */
  private static async readM3u8(url: string): Promise<M3u8Head> {
    const head = new M3u8Head();
    try {
      const headers: Record<string, string> = {};
      headers['Range'] = 'bytes=0-4095';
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
      head.width = maxW;
      head.height = maxH;

      if (text.indexOf('#EXT-X-MAP') >= 0) {
        head.fmp4 = true;
        return head;
      }
      // 密钥（相对路径按 m3u8 同目录解析）
      const km = new RegExp('URI="([^"]+)"').exec(text);
      if (text.indexOf('#EXT-X-KEY') >= 0 && km !== null) {
        head.keyUri = QualityProbe.absUrl(url, km[1]);
        const im = new RegExp('IV=0x([0-9a-fA-F]+)').exec(text);
        head.ivHex = im !== null ? im[1] : '';
      }
      // 首个分片（跳过 #EXT-X-BYTERANGE 之类，取第一行非注释）
      const lines: string[] = text.split('\n');
      for (let i = 0; i < lines.length; i++) {
        const ln = lines[i].trim();
        if (ln.length > 0 && ln.charAt(0) !== '#') {
          head.seg = QualityProbe.absUrl(url, ln);
          break;
        }
      }
      Logger.info(TAG, `m3u8 res=${maxW}x${maxH} fmp4=${head.fmp4} ` +
        `seg=${head.seg.length > 0} key=${head.keyUri.length > 0} len=${text.length}`);
      return head;
    } catch (e) {
      return head;
    }
  }

  /** 取分片头部 → 必要时 AES-128-CBC 解密 → 解析 TS 的 H.264 SPS，返回 [宽, 高] */
  private static async fromTs(head: M3u8Head, m3u8Url: string): Promise<number[]> {
    try {
      const headers: Record<string, string> = {};
      headers['Range'] = `bytes=0-${SEG_PROBE_BYTES - 1}`;
      const raw = await Http.getBytes(head.seg, SEG_CONNECT, SEG_READ, headers, '');
      if (raw.length < 376) {
        return [0, 0];
      }
      let data: Uint8Array = raw;
      if (head.keyUri.length > 0) {
        const keyBytes = await Http.getBytes(head.keyUri, SEG_CONNECT, SEG_READ, null, '');
        if (keyBytes.length !== 16) {
          return [0, 0];
        }
        data = QualityProbe.aesDecrypt(raw, keyBytes, head.ivHex);
        if (data.length < 376) {
          return [0, 0];
        }
      }
      return QualityProbe.parseTsSps(data);
    } catch (e) {
      Logger.info(TAG, `ts probe fail: ${(e as Error).message}`);
      return [0, 0];
    }
  }

  /** AES-128-CBC 无填充解密（只解完整的 16 字节块；失败返回空数组） */
  private static aesDecrypt(enc: Uint8Array, keyBytes: Uint8Array, ivHex: string): Uint8Array {
    try {
      const n = Math.floor(enc.length / 16) * 16;
      if (n === 0) {
        return new Uint8Array(0);
      }
      const body = enc.subarray(0, n);
      const iv = new Uint8Array(16);
      if (ivHex.length === 32) {
        for (let i = 0; i < 16; i++) {
          iv[i] = parseInt(ivHex.substring(i * 2, i * 2 + 2), 16);
        }
      }
      const gen = cryptoFramework.createSymKeyGenerator('AES128');
      const symKey = gen.convertKeySync({ data: keyBytes } as cryptoFramework.DataBlob);
      const cipher = cryptoFramework.createCipher('AES128|CBC|NoPadding');
      const spec: cryptoFramework.IvParamsSpec = {
        algName: 'IvParamsSpec',
        iv: { data: iv } as cryptoFramework.DataBlob
      };
      cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, spec);
      const out = cipher.doFinalSync({ data: body } as cryptoFramework.DataBlob);
      return new Uint8Array(out.data);
    } catch (e) {
      Logger.info(TAG, `aes fail: ${(e as Error).message}`);
      return new Uint8Array(0);
    }
  }

  /** MPEG-TS：PAT → PMT → H.264 ES → 去 PES 头 → 找 SPS(type 7) → 解宽高 */
  private static parseTsSps(ts: Uint8Array): number[] {
    const PKT = 188;
    let pmtPid = -1;
    let elemPid = -1;
    let streamType = 0;

    for (let off = 0; off + PKT <= ts.length; off += PKT) {
      if (ts[off] !== 0x47) {
        continue;
      }
      const pid = ((ts[off + 1] & 0x1F) << 8) | ts[off + 2];
      const pusi = (ts[off + 1] & 0x40) !== 0;
      const afc = (ts[off + 3] >> 4) & 0x3;
      let p = off + 4;
      if ((afc & 0x2) !== 0) {
        p += 1 + ts[off + 4];
      }
      if ((afc & 0x1) === 0 || pid !== 0 || !pusi) {
        continue;
      }
      const ptr = ts[p];
      const sec = p + 1 + ptr;
      const seclen = ((ts[sec + 1] & 0x0F) << 8) | ts[sec + 2];
      let j = sec + 8;
      const end = sec + 3 + seclen - 4;
      while (j + 4 <= end) {
        const prog = (ts[j] << 8) | ts[j + 1];
        const epid = ((ts[j + 2] & 0x1F) << 8) | ts[j + 3];
        if (prog !== 0) {
          pmtPid = epid;
          break;
        }
        j += 4;
      }
      if (pmtPid >= 0) {
        break;
      }
    }
    if (pmtPid < 0) {
      return [0, 0];
    }

    for (let off = 0; off + PKT <= ts.length; off += PKT) {
      if (ts[off] !== 0x47) {
        continue;
      }
      const pid = ((ts[off + 1] & 0x1F) << 8) | ts[off + 2];
      const pusi = (ts[off + 1] & 0x40) !== 0;
      const afc = (ts[off + 3] >> 4) & 0x3;
      let p = off + 4;
      if ((afc & 0x2) !== 0) {
        p += 1 + ts[off + 4];
      }
      if ((afc & 0x1) === 0 || pid !== pmtPid || !pusi) {
        continue;
      }
      const ptr = ts[p];
      const sec = p + 1 + ptr;
      const seclen = ((ts[sec + 1] & 0x0F) << 8) | ts[sec + 2];
      const pil = ((ts[sec + 10] & 0x0F) << 8) | ts[sec + 11];
      let j = sec + 12 + pil;
      const end = sec + 3 + seclen - 4;
      while (j + 5 <= end) {
        const st = ts[j];
        const epid = ((ts[j + 1] & 0x1F) << 8) | ts[j + 2];
        const esil = ((ts[j + 3] & 0x0F) << 8) | ts[j + 4];
        if (st === 0x1B || st === 0x24) {
          streamType = st;
          elemPid = epid;
          break;
        }
        j += 5 + esil;
      }
      if (elemPid >= 0) {
        break;
      }
    }
    // 只支持 H.264（HEVC 的 SPS 结构不同，本版不解析，交给播放回填）
    if (elemPid < 0 || streamType !== 0x1B) {
      return [0, 0];
    }

    const eb = new Uint8Array(SEG_PROBE_BYTES);
    let n = 0;
    for (let off = 0; off + PKT <= ts.length && n < eb.length - PKT; off += PKT) {
      if (ts[off] !== 0x47) {
        continue;
      }
      const pid = ((ts[off + 1] & 0x1F) << 8) | ts[off + 2];
      if (pid !== elemPid) {
        continue;
      }
      const pusi = (ts[off + 1] & 0x40) !== 0;
      const afc = (ts[off + 3] >> 4) & 0x3;
      let p = off + 4;
      if ((afc & 0x2) !== 0) {
        p += 1 + ts[off + 4];
      }
      if ((afc & 0x1) === 0) {
        continue;
      }
      let start = p;
      const pend = off + PKT;
      if (pusi && pend - p >= 9 && ts[p] === 0 && ts[p + 1] === 0 && ts[p + 2] === 1) {
        const hdrLen = ts[p + 8];
        start = p + 9 + hdrLen;
      }
      for (let k = start; k < pend && n < eb.length; k++) {
        eb[n] = ts[k];
        n++;
      }
    }

    // 找 SPS NAL（00 00 01 后 type=7）
    let spsStart = -1;
    for (let i = 0; i + 4 < n; i++) {
      if (eb[i] === 0 && eb[i + 1] === 0 && eb[i + 2] === 1) {
        if ((eb[i + 3] & 0x1F) === 7) {
          spsStart = i + 3;
          break;
        }
      }
    }
    if (spsStart < 0) {
      return [0, 0];
    }
    // 去 emulation prevention 0x00 0x00 0x03
    const rb = new Uint8Array(512);
    let rn = 0;
    let zeros = 0;
    for (let i = spsStart; i < n && rn < rb.length; i++) {
      const b = eb[i];
      if (zeros >= 2 && b === 3) {
        zeros = 0;
        continue;
      }
      rb[rn] = b;
      rn++;
      zeros = b === 0 ? zeros + 1 : 0;
    }
    if (rn < 4) {
      return [0, 0];
    }
    return QualityProbe.spsSize(rb.subarray(1, rn));
  }

  /** 解 H.264 SPS 的编码宽高（含 frame_crop 修正） */
  private static spsSize(rbsp: Uint8Array): number[] {
    const r = new BitReader(rbsp);
    const profile = r.u(8);
    r.u(8);
    r.u(8);
    r.ue(); // seq_parameter_set_id
    let chroma = 1;
    if (profile === 100 || profile === 110 || profile === 122 || profile === 244 || profile === 44 ||
      profile === 83 || profile === 86 || profile === 118 || profile === 128 ||
      profile === 138 || profile === 139 || profile === 134 || profile === 135) {
      chroma = r.ue();
      if (chroma === 3) {
        r.u(1);
      }
      r.ue(); // bit_depth_luma_minus8
      r.ue(); // bit_depth_chroma_minus8
      r.u(1); // qpprime_y_zero_transform_bypass
      if (r.u(1) === 1) { // seq_scaling_matrix_present
        const cnt = chroma === 3 ? 12 : 8;
        for (let i = 0; i < cnt; i++) {
          if (r.u(1) === 1) {
            const size = i < 6 ? 16 : 64;
            let last = 8;
            let next = 8;
            for (let j = 0; j < size; j++) {
              if (next !== 0) {
                const d = r.se();
                next = (last + d + 256) % 256;
              }
              last = next !== 0 ? next : last;
            }
          }
        }
      }
    }
    r.ue(); // log2_max_frame_num_minus4
    const poc = r.ue();
    if (poc === 0) {
      r.ue();
    } else if (poc === 1) {
      r.u(1);
      r.se();
      r.se();
      const cnt = r.ue();
      for (let i = 0; i < cnt && i < 256; i++) {
        r.se();
      }
    }
    r.ue(); // max_num_ref_frames
    r.u(1); // gaps_in_frame_num
    const wMbs = r.ue() + 1;
    const hMbs = r.ue() + 1;
    const frameMbsOnly = r.u(1);
    if (frameMbsOnly === 0) {
      r.u(1);
    }
    r.u(1); // direct_8x8_inference
    const crop = r.u(1);
    let cl = 0;
    let cr = 0;
    let ct = 0;
    let cb = 0;
    if (crop === 1) {
      cl = r.ue();
      cr = r.ue();
      ct = r.ue();
      cb = r.ue();
    }
    // chroma_format_idc: 1=4:2:0(2,2) 2=4:2:2(2,1) 3=4:4:4(1,1) 0=mono(1,1)
    const cw = chroma === 1 || chroma === 2 ? 2 : 1;
    const ch = chroma === 1 ? 2 : 1;
    const width = wMbs * 16 - (cl + cr) * cw;
    const height = (2 - frameMbsOnly) * hMbs * 16 - (ct + cb) * ch * (2 - frameMbsOnly);
    if (width <= 0 || height <= 0 || width > 8192 || height > 8192) {
      return [0, 0];
    }
    return [width, height];
  }

  /** 相对 URL → 绝对（m3u8 里的 enc.key / plist0.ts 都是同目录相对路径） */
  private static absUrl(base: string, rel: string): string {
    if (rel.indexOf('http://') === 0 || rel.indexOf('https://') === 0) {
      return rel;
    }
    const protoEnd = base.indexOf('://');
    if (rel.charAt(0) === '/') {
      const slash = base.indexOf('/', protoEnd + 3);
      return slash > 0 ? base.substring(0, slash) + rel : base;
    }
    const q = base.indexOf('?');
    const clean = q >= 0 ? base.substring(0, q) : base;
    const last = clean.lastIndexOf('/');
    return last > protoEnd + 3 ? clean.substring(0, last + 1) + rel : rel;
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
