import { Logger } from '../common/Logger';
import { CastDevice, CastPosition, CastTransport } from './CastTypes';
import { DlnaControl } from './DlnaControl';
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG: string = 'CastSession';
const POLL_MS: number = 1500;
const POLL_FAST: number = 1000;   // 设备响应快时提高轮询密度
const POLL_SLOW: number = 2500;   // 响应慢/失败时降低轮询压力

/**
 * 进度对齐：插值在两次轮询之间是连续推进的，若电视值一有小差异就强行拉回，
 * 进度条会来回跳。只有差值超过此阈值（电视端被拖过 / 自行跳转）才以电视为准。
 */
const DRIFT_TOLERANCE_MS: number = 1200;
/** 连续报 0 多少次判定为「该电视压根不上报进度」（小米 hyperDLNA 恒回 00:00:00） */
const ZERO_RUNS: number = 3;
/** seek 后多久校验电视是否真的跳到位 */
const SEEK_CONFIRM_MS: number = 2600;
/** seek 校验容差（电视 Seek 有吸附误差，按 ±3s 算到位） */
const SEEK_CONFIRM_TOL: number = 3000;
/**
 * 断连判定的「宽限期」：上次成功查询后若连续失败，但未超过此时长，一律不判定断开。
 *
 * ★设计原则（用户 2026-10-15 明确要求）：**手机不得为了同步进度而打断电视播放**。
 *   电视放高码率流时，本机的 SOAP 查询可能因 WiFi 竞争而超时——这属于"查不到"，
 *   不等于"电视断了"。宽限期内只静默重试、保持上次已知状态，
 *   期间进度按本地时钟继续插值推进，**绝不下发任何控制命令**。
 */
const LOST_GRACE_MS: number = 30000;
/** 宽限期走完后再连续失败多少次，才真正判定断开（宽限期已很长，这里只做兜底确认） */
const LOST_FAIL_RUNS: number = 3;

/**
 * 投屏会话：连接设备、下发媒体、控制播放，轮询电视进度并用本地时钟插值。
 * 电视端自解码播放（资源投播），音画同步由电视保证；本类只做控制与信息同步。
 */
export class CastSession {
  device: CastDevice | null = null;
  state: string = '';
  durationMs: number = -1;

  // 插值基准：最近一次电视回包的位置 + 本地时间戳
  private baseMs: number = 0;
  private baseAt: number = 0;
  private ticking: boolean = false;
  private pollTimer: number = -1;
  private pollFail: number = 0;
  /** 上次成功查询到电视状态的时刻（断连判定的宽限期起点，见 LOST_GRACE_MS） */
  private lastOkAt: number = 0;
  private hadMedia: boolean = false;
  private tickCount: number = 0;

  onState: (s: string) => void = () => {};
  onEnded: () => void = () => {};
  onLost: (msg: string) => void = () => {};
  onRefused: (msg: string) => void = () => {}; // 电视明确拒播（格式不支持，且 mime 降级重试也失败）

  // 最近下发的媒体（部分电视不支持起播后 Seek → 回落重投用）
  private lastUrl: string = '';
  private lastTitle: string = '';
  private lastMime: string = '';
  private seekVerifyTimer: number = -1;
  private seekArmedUntil: number = 0; // 起播 Seek 后的观察窗口（此期间 STOPPED = 电视不支持 Seek）
  private seekUnsupported: boolean = false; // 本会话已确认该电视不支持起播 Seek
  private startAt: number = 0; // 本次媒体开始下发时刻（识别"起播即拒"用）
  private mimeFallback: boolean = false; // 已用 video/mp4 降级重试过（每条媒体一次）

  // ── 进度统一 ──
  private alwaysZero: boolean = false;   // 该电视恒报 0（小米 hyperDLNA）→ 走纯本地插值
  private zeroRuns: number = 0;          // 连续报 0 次数（用于识别 alwaysZero）
  private lastTvMs: number = -1;         // 电视最近一次真实上报的位置（seek 校验用）
  private fastRuns: number = 0;          // 连续快响应次数（轮询频率自适应）
  private slowRuns: number = 0;          // 连续慢响应次数
  private lastDevice: CastDevice | null = null; // 断线重连用（stop() 故意不清除）
  private seekConfirm: number = -1;      // seek 校验看门狗
  private seekTarget: number = -1;       // 待校验的 seek 目标（-1 = 无待校验）
  private seekRetry: number = 0;         // 已重试次数
  onNetDown: () => void = () => {};      // 电视连续无响应（供上层提示/自动重连）
  onSeekDone: (ok: boolean) => void = () => {}; // seek 校验结果（供 UI 显示"跳转中…"）

  // ── 网络感知 / 回前台校正 ──
  private lastTickAt: number = 0;   // 上次轮询时刻（回前台判断是否被系统冻结）
  private netDown: boolean = false; // 网络已断（暂停 SOAP，避免误判断连）
  private netWatchOn: boolean = false;
  private netConn: connection.NetConnection | null = null;

  isPlaying(): boolean {
    return this.state === CastTransport.PLAYING;
  }

  // 电视当前位置（本地插值，播放中随时间推进）
  positionMs(): number {
    if (this.baseMs < 0) {
      return 0;
    }
    if (this.state !== CastTransport.PLAYING) {
      return this.baseMs;
    }
    return this.baseMs + (Date.now() - this.baseAt);
  }

  // 纯插值（不看播放态）：漂移比较用，暂停时本来就不该动
  private interpMs(): number {
    if (this.baseMs < 0) {
      return 0;
    }
    if (this.state !== CastTransport.PLAYING) {
      return this.baseMs;
    }
    return this.baseMs + (Date.now() - this.baseAt);
  }

  // 连接（device 已完成描述解析）
  async connect(d: CastDevice): Promise<boolean> {
    this.disconnectTimers();
    this.device = d;
    this.lastDevice = d; // 断线重连要用
    this.state = '';
    this.durationMs = -1;
    this.baseMs = 0;
    this.baseAt = Date.now();
    this.pollFail = 0;
    this.lastOkAt = Date.now();
    this.hadMedia = false;
    const st = await DlnaControl.getTransportState(d.avTransportUrl);
    if (st.length === 0) {
      return false;
    }
    this.state = st;
    this.startNetWatch();
    Logger.info(TAG, `connected ${d.name} state=${st}`);
    return true;
  }

  // 下发媒体并开始播放（url 已是投屏可用地址：代理或直链）
  async startPlayback(url: string, title: string, mime: string, startMs: number = 0): Promise<boolean> {
    const d = this.device;
    if (d === null) {
      return false;
    }
    this.lastUrl = url;
    this.lastTitle = title;
    this.lastMime = mime;
    const ok = await DlnaControl.setUri(d.avTransportUrl, url, title, mime);
    if (!ok) {
      return false;
    }
    const played = await DlnaControl.play(d.avTransportUrl);
    if (!played) {
      return false;
    }
    this.state = CastTransport.PLAYING;
    this.hadMedia = true;
    this.startAt = Date.now();
    this.mimeFallback = false;
    // 新一集/新媒体：重置进度对齐判定（设备是否恒报 0 需重新观察，避免上一集的结论带错）
    this.alwaysZero = false;
    this.zeroRuns = 0;
    this.lastTvMs = -1;
    this.fastRuns = 0;
    this.slowRuns = 0;
    this.pollFail = 0;
    this.lastOkAt = Date.now();
    this.seekTarget = -1;
    this.baseMs = startMs > 0 ? startMs : 0;
    this.baseAt = Date.now();
    this.onState(this.state);
    this.startPolling();
    // SetAVTransportURI 后电视总是从 0 开始；从本地进度继续需显式 Seek（稍等起播后执行）
    // 已确认该设备不支持起播 Seek 时跳过（避免每次都被打断）
    if (startMs > 1000 && !this.seekUnsupported) {
      setTimeout(() => {
        this.seek(startMs).then(() => {
          Logger.info(TAG, `cast seek to ${startMs}`);
        }).catch(() => {});
      }, 1500);
      this.seekArmedUntil = Date.now() + 40000;
      this.armSeekVerify();
    }
    return true;
  }

  async play(): Promise<void> {
    const d = this.device;
    if (d === null) {
      return;
    }
    if (await DlnaControl.play(d.avTransportUrl)) {
      this.state = CastTransport.PLAYING;
      this.baseAt = Date.now();
      this.onState(this.state);
      this.startPolling();
    }
  }

  async pause(): Promise<void> {
    const d = this.device;
    if (d === null) {
      return;
    }
    if (await DlnaControl.pause(d.avTransportUrl)) {
      // 冻结插值位置
      this.baseMs = this.positionMs();
      this.state = CastTransport.PAUSED;
      this.onState(this.state);
    }
  }

  async toggle(): Promise<void> {
    if (this.isPlaying()) {
      await this.pause();
    } else {
      await this.play();
    }
  }

  async seek(ms: number): Promise<void> {
    const d = this.device;
    if (d === null) {
      return;
    }
    if (await DlnaControl.seek(d.avTransportUrl, ms)) {
      this.baseMs = ms;
      this.baseAt = Date.now();
      this.armSeekConfirm(ms);
    }
  }

  // seek 后校验：部分电视 SOAP 报成功但并不真的跳（尤其起播 Seek）。
  // 给了时间让电视生效后再比对真实位置，差太多就补一次；仍不行只记日志，不打断播放。
  private armSeekConfirm(target: number): void {
    if (this.seekConfirm >= 0) {
      clearTimeout(this.seekConfirm);
      this.seekConfirm = -1;
    }
    this.seekTarget = target;
    this.seekRetry = 0;
    this.armSeekConfirmTimer();
  }

  // 单次校验窗口：超时后若还没重试过就补一次并再等一轮；两轮都没到位则放弃并回报 UI
  private armSeekConfirmTimer(): void {
    this.seekConfirm = setTimeout(() => {
      this.seekConfirm = -1;
      if (this.seekTarget < 0 || this.device === null) {
        return;
      }
      if (this.seekRetry < 1) {
        this.seekRetry++;
        Logger.info(TAG, `seek confirm miss (want ${this.seekTarget}), retry once`);
        const d = this.device;
        if (d !== null) {
          DlnaControl.seek(d.avTransportUrl, this.seekTarget).then((ok: boolean) => {
            if (ok && this.device !== null) {
              this.baseMs = this.seekTarget >= 0 ? this.seekTarget : this.baseMs;
              this.baseAt = Date.now();
            }
          }).catch(() => {});
        }
        this.armSeekConfirmTimer();
        return;
      }
      Logger.info(TAG, `seek confirm gave up (want ${this.seekTarget})`);
      this.seekTarget = -1;
      this.onSeekDone(false);
    }, SEEK_CONFIRM_MS);
  }

  /**
   * 断线重连（WiFi 抖动 / 电视短时无响应）：保留会话与媒体，只重走控制通道。
   * lastDevice 由 stop() 故意保留，只有真正的 release() 才清。
   */
  async reconnect(): Promise<boolean> {
    const d = this.lastDevice;
    if (d === null) {
      return false;
    }
    this.disconnectTimers();
    this.device = d;
    this.state = '';
    this.pollFail = 0;
    this.lastOkAt = Date.now();
    const st = await DlnaControl.getTransportState(d.avTransportUrl);
    if (st.length === 0) {
      Logger.error(TAG, `reconnect fail: ${d.name}`);
      return false;
    }
    this.state = st;
    Logger.info(TAG, `reconnected ${d.name} state=${st}`);
    return true;
  }

  /**
   * 回前台校正：息屏较久被系统冻结时轮询停止、baseAt 不再更新 → 亮屏后位置会跳。
   * 距上次轮询超过阈值则立即重拉一次电视位置（恢复插值基准）。
   */
  resumeTick(): void {
    if (!this.ticking || this.device === null) {
      return;
    }
    const gap = Date.now() - this.lastTickAt;
    if (gap > 10000) {
      Logger.info(TAG, `resume after ${gap}ms gap -> force refresh`);
      this.tickNow().catch(() => {});
    }
  }

  /** 网络感知：WiFi 断开即暂停轮询（避免误判断连），恢复后自动重连 */
  private startNetWatch(): void {
    if (this.netWatchOn) {
      return;
    }
    try {
      // ★on/off 在 NetConnection 实例上（connection 命名空间本身没有这两个方法）
      const nc = connection.createNetConnection();
      nc.on('netLost', this.onNetLost);
      nc.on('netAvailable', this.onNetBack);
      nc.register((err: BusinessError) => {
        if (err) {
          Logger.error(TAG, `net register fail: ${err.code}`);
        }
      });
      this.netConn = nc;
      this.netWatchOn = true;
      Logger.info(TAG, 'net watch on');
    } catch (e) {
      Logger.error(TAG, `netWatch on fail: ${(e as Error).message}`);
    }
  }

  private stopNetWatch(): void {
    const nc = this.netConn;
    if (nc === null) {
      return;
    }
    try {
      // ★本 SDK 的 NetConnection 没有 off()：unregister() 会移除该连接上的全部监听
      nc.unregister((err: BusinessError) => {
        if (err) {
          Logger.error(TAG, `net unregister fail: ${err.code}`);
        }
      });
    } catch (e) {
      Logger.error(TAG, `netWatch off fail: ${(e as Error).message}`);
    }
    this.netConn = null;
    this.netWatchOn = false;
    this.netDown = false;
  }

  private onNetLost = (h: connection.NetHandle): void => {
    this.netDown = true;
    Logger.info(TAG, `network lost (${h.netId}) -> pause polling`);
    this.onNetDown();
  };

  private onNetBack = (h: connection.NetHandle): void => {
    this.netDown = false;
    Logger.info(TAG, `network back (${h.netId}) -> reconnect`);
    if (this.device !== null || this.lastDevice !== null) {
      this.reconnect().catch(() => {});
    }
  };

  // 真正释放（退出播放页）：设备与连接信息一并清掉，避免无谓内存驻留
  release(): void {
    this.device = null;
    this.lastDevice = null;
    this.disconnectTimers();
    this.stopNetWatch();
  }

  // 退出投屏：取回电视最终位置供手机侧同步，并停止电视播放。
  // 电视不报位置时（小米 hyperDLNA 恒 00:00:00）用本地插值兜底，避免进度凭空丢失。
  async stop(): Promise<number> {
    const d = this.device;
    let finalMs = -1;
    if (d !== null) {
      const pos = await DlnaControl.getPosition(d.avTransportUrl);
      if (pos.positionMs >= 0) {
        finalMs = pos.positionMs;
      }
      await DlnaControl.stop(d.avTransportUrl);
    }
    if (finalMs < 0 && this.baseMs > 0) {
      finalMs = this.positionMs();
    }
    this.disconnectTimers();
    this.stopNetWatch();
    this.device = null;
    this.state = '';
    Logger.info(TAG, `stopped at ${finalMs}`);
    return finalMs;
  }

  // 起播 Seek 后 8 秒验证：部分电视不支持起播后 Seek 会清媒体回到 STOPPED，
  // 此时回落为"从 0 重投"保证有画面（放弃续播位置，保成功率）
  private armSeekVerify(): void {
    if (this.seekVerifyTimer >= 0) {
      clearTimeout(this.seekVerifyTimer);
    }
    this.seekVerifyTimer = setTimeout(() => {
      this.seekVerifyTimer = -1;
      const d = this.device;
      if (d === null || this.state !== CastTransport.STOPPED) {
        return;
      }
      Logger.info(TAG, 'device rejected start-seek, recast from 0');
      this.recastFromZero().catch(() => {});
    }, 8000);
  }

  // 从 0 重新下发并播放。两种回落共用：① Seek 不被支持；② 起播即被拒（换
  // video/mp4 通用 mime 重试——严格校验 DLNA profile 的电视对 mkv/HLS mime 会直接拒）。
  private async recastFromZero(mimeOverride: string = ''): Promise<boolean> {
    const d = this.device;
    if (d === null) {
      return false;
    }
    if (mimeOverride.length > 0) {
      this.lastMime = mimeOverride;
    }
    this.hadMedia = false;
    this.baseMs = 0;
    this.baseAt = Date.now();
    this.startAt = Date.now();
    // 干净重投：先 Stop 清掉电视侧的半损坏会话，再下发（部分电视 Seek 失败后需 Stop 才能恢复）
    await DlnaControl.stop(d.avTransportUrl);
    await CastSession.sleep(400);
    const ok = await DlnaControl.setUri(d.avTransportUrl, this.lastUrl, this.lastTitle, this.lastMime);
    if (!ok) {
      return false;
    }
    await CastSession.sleep(400);
    await DlnaControl.play(d.avTransportUrl);
    this.state = CastTransport.PLAYING;
    this.hadMedia = true;
    this.onState(this.state);
    Logger.info(TAG, 'recast from 0 ok');
    // 重投路径（tickNow 的 STOPPED 分支 / Seek 看门狗）进来时原循环已无待触发
    // 定时器，必须重启轮询，否则进度/状态从此不再更新
    this.startPolling();
    return true;
  }

  // 外部触发一次「从 0 干净重投」（换集投屏失败 / 用户手动重试）
  async retryFromZero(): Promise<boolean> {
    return this.recastFromZero();
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private disconnectTimers(): void {
    this.ticking = false;
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.seekVerifyTimer >= 0) {
      clearTimeout(this.seekVerifyTimer);
      this.seekVerifyTimer = -1;
    }
    if (this.seekConfirm >= 0) {
      clearTimeout(this.seekConfirm);
      this.seekConfirm = -1;
    }
    this.seekTarget = -1;
    this.seekArmedUntil = 0;
  }

  private startPolling(): void {
    this.ticking = true;
    // 已有待触发的定时器（如 Seek 看门狗重投时有在途 tick）就不重复排程，
    // 否则会出现两条并行的轮询循环
    if (this.pollTimer >= 0) {
      return;
    }
    this.pollTimer = setTimeout(() => {
      this.tickNow().catch(() => {});
    }, POLL_MS);
  }

  private async tickNow(): Promise<void> {
    if (!this.ticking) {
      return;
    }
    this.pollTimer = -1;
    const t0 = Date.now();
    this.lastTickAt = t0;
    const d = this.device;
    if (d === null) {
      this.ticking = false;
      return;
    }
    // 网络已断（WiFi 断开/切换）：不发 SOAP、保持上次状态、稍后重试——
    // 避免"断网期间的查询失败"被误判成"电视断开"而结束会话。
    if (this.netDown) {
      if (this.ticking && this.pollTimer < 0) {
        this.pollTimer = setTimeout(() => {
          this.tickNow().catch(() => {});
        }, POLL_SLOW);
      }
      return;
    }
    try {
      // 两个查询并行：串行时失败路径每轮要等两倍超时，断连判定被拉长一倍
      const both = await Promise.all([
        DlnaControl.getPosition(d.avTransportUrl),
        DlnaControl.getTransportState(d.avTransportUrl)
      ]);
      const pos: CastPosition = both[0];
      const st: string = both[1];
      this.tickCount++;
      if (this.tickCount % 20 === 0) {
        Logger.info(TAG, `poll#${this.tickCount} st='${st}' pos=${pos.positionMs}`);
      }
      if (pos.positionMs < 0 && st.length === 0) {
        // 两个请求都拿不到数据。
        // ★这里必须区分「查询失败」与「电视真的断开」：
        //   电视正在跑高码率流时，同一 WiFi 下的 SOAP 查询可能被挤到超时，
        //   但电视其实播得好好的。此时若按「连续失败 N 次」判定断连，
        //   就会给用户弹「连接中断」并结束投屏会话（cleanupCastUi），
        //   相当于**手机为了同步进度把一次正常播放打断**——这是要坚决避免的。
        //   策略：只有「持续失败超过宽限期」才判定断开，宽限期内静默重试，
        //   期间保持上一次已知状态（进度照常插值推进），不动电视一个字节。
        this.pollFail++;
        Logger.info(TAG, `poll empty ${this.pollFail}`);
        const graceLeft = LOST_GRACE_MS - (Date.now() - this.lastOkAt);
        if (graceLeft > 0) {
          // 宽限期内：仅告警，不升级为断连
          Logger.info(TAG, `poll soft-fail ${this.pollFail}, grace ${graceLeft}ms left`);
          return;
        }
        if (this.pollFail >= LOST_FAIL_RUNS) {
          this.ticking = false;
          this.onNetDown();
          this.onLost('与投屏设备的连接中断');
          return;
        }
      } else {
        this.pollFail = 0;
        this.lastOkAt = Date.now();
      }
      // ── 进度对齐（两端统一的核心）──
      const tvMs = pos.positionMs;
      const interp = this.interpMs();
      if (tvMs < 0) {
        // 电视未给位置（弱网/丢包）：保持插值，不用旧值硬拉
      } else if (tvMs === 0) {
        // 报 0 有两种完全不同的含义：
        //   ① 该电视压根不上报进度（小米 hyperDLNA 恒回 00:00:00）
        //   ② 真的回到了开头（用户在电视端拖回起点 / 电视自行重播）
        // 用「连续报 0 且插值已远超前」区分二者，且**只在本来就贴近起点时才采信 0**：
        // 若 interp 很大还采信，恒报 0 的设备会把续播位置/插值进度反复拽回起点
        // （旧实现就是这个坑：进度永远卡在 0-1.5s）。
        this.zeroRuns++;
        if (!this.alwaysZero && this.zeroRuns >= ZERO_RUNS && interp > 5000) {
          this.alwaysZero = true;
          Logger.info(TAG, 'device always reports 0 -> pure local interpolation');
        } else if (interp < DRIFT_TOLERANCE_MS * 2) {
          this.zeroRuns = 0;
          this.baseMs = 0;
          this.baseAt = Date.now();
        }
        // 其余情况（interp 明显超前但电视仍报 0）：先不动，攒够 ZERO_RUNS 再判定。
        // 期间若电视恢复上报真实位置，下面的 else 分支会立即清零判定并拉回正确位置。
      } else {
        this.zeroRuns = 0;
        this.alwaysZero = false;
        this.lastTvMs = tvMs;
        // seek 校验：电视真实位置已接近目标就算生效（撤掉看门狗）
        if (this.seekTarget >= 0 && Math.abs(tvMs - this.seekTarget) <= SEEK_CONFIRM_TOL) {
          this.seekTarget = -1;
          this.onSeekDone(true);
        }
        const drift = tvMs - interp;
        // 小漂移不拉回：插值本身连续推进，强行校正会让进度条来回跳；
        // 只有明显不同步（电视被拖过 / 自行跳转）才以电视为准
        if (this.baseMs === 0 || Math.abs(drift) >= DRIFT_TOLERANCE_MS) {
          this.baseMs = tvMs;
          this.baseAt = Date.now();
        }
      }
      if (pos.durationMs > 0) {
        this.durationMs = pos.durationMs;
      }
      if (st.length > 0 && st !== this.state) {
        const prev = this.state;
        this.state = st;
        Logger.info(TAG, `state ${prev} -> ${st} pos=${this.baseMs}`);
        this.onState(st);
        // 播放结束：STOPPED 且此前有媒体
        if (st === CastTransport.STOPPED && this.hadMedia && prev === CastTransport.PLAYING) {
          if (Date.now() < this.seekArmedUntil) {
            // 起播 Seek 导致电视放弃（清媒体回 STOPPED）→ 判定不支持，从 0 重投
            this.seekUnsupported = true;
            this.seekArmedUntil = 0;
            Logger.info(TAG, 'device dropped after start-seek, recast from 0');
            this.recastFromZero().catch(() => {});
            return;
          }
          // 起播后短时间内回到 STOPPED 且位置≈0：电视拒播该媒体。
          // 先用通用 video/mp4 mime 重试一次（严格电视按 DLNA profile 校验
          // protocolInfo，对 x-matroska / mpegurl 会直接拒）；再失败才报不支持。
          const early = Date.now() - this.startAt < 12000;
          if (early && this.baseMs < 1000) {
            if (!this.mimeFallback && this.lastMime !== 'video/mp4') {
              this.mimeFallback = true;
              Logger.info(TAG, `device refused ${this.lastMime}, retry with video/mp4`);
              this.recastFromZero('video/mp4').catch(() => {});
              return;
            }
            this.hadMedia = false;
            this.ticking = false;
            this.onRefused('该设备不支持此视频格式');
            return;
          }
          this.hadMedia = false;
          this.ticking = false;
          this.onEnded();
          return;
        }
      }
    } catch (e) {
      this.pollFail++;
      Logger.error(TAG, `poll fail ${this.pollFail}: ${(e as Error).message}`);
      if (this.pollFail >= 3) {
        this.ticking = false;
        this.onLost('与投屏设备的连接中断');
        return;
      }
    }
    // 轮询频率自适应：设备响应快就提高密度（进度更跟手），慢/失败就降下来减压力
    const took = Date.now() - t0;
    if (took < 900) {
      this.slowRuns = 0;
      this.fastRuns++;
    } else if (took > 2000) {
      this.fastRuns = 0;
      this.slowRuns++;
    } else {
      this.fastRuns = 0;
      this.slowRuns = 0;
    }
    let next = POLL_MS;
    if (this.pollFail > 0) {
      next = POLL_SLOW;
    } else if (this.fastRuns >= 3) {
      next = POLL_FAST;
    } else if (this.slowRuns >= 2) {
      next = POLL_SLOW;
    }
    if (this.ticking && this.pollTimer < 0) {
      this.pollTimer = setTimeout(() => {
        this.tickNow().catch(() => {});
      }, next);
    }
  }
}
