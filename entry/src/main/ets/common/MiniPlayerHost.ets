import { media } from '@kit.MediaKit';
import { Episode, PlayGroup, PlayerParams } from '../model/Models';
import { AppState } from '../model/AppState';
import { CastSession } from '../cast/CastSession';
import { NavStack } from './NavStack';
import { MediaSession } from './MediaSession';
import { Logger } from './Logger';
import { CastKeepAlive } from './CastKeepAlive';

const TAG: string = 'MiniHost';

/** 悬浮播放的上下文快照（移交 / 恢复 / 挤占共用） */
export class MiniHostData {
  title: string = '';
  poster: string = '';
  url: string = '';
  playing: boolean = false;
  curMs: number = 0;
  durMs: number = 0;
  epIndex: number = 0;
  resumeKey: string = '';
  pSiteKey: string = '';
  pVodId: string = '';
  pVodName: string = '';
  pPlayFlag: string = '';
  groupIdx: number = 0;
  episodes: Episode[] = [];
  groups: PlayGroup[] = [];
  // 投屏悬浮（阶段 2 同批实现）
  castDeviceName: string = '';
  castPosMs: number = 0;
  castDurMs: number = -1;
  // 画幅状态（跨悬浮往返保留）：videoW/H 只由 videoSizeChange 事件填充，
  // 恢复时事件不会重发，不还原会归零 → "适应"退化为拉伸（用户报障）。
  ratioMode: number = 0;
  videoW: number = 0;
  videoH: number = 0;
}

/**
 * 应用内悬浮播放宿主（迷你播放条）——全局单例。
 *
 * 机制（2026-10-15 实施）：
 *  - 播放页点"悬浮"：把 AVPlayer / CastSession 实例与上下文快照移交宿主；页面销毁（pop）
 *    但不释放播放器、事件回调继续工作（页面实例由 pageRef 引用保活——进度保存、自动连播
 *    等业务逻辑不断），surface 由迷你条接管（onMiniSurfaceReady → surfaceSink 回写页面实例，
 *    换集后画面继续从迷你条小窗输出）。
 *  - 迷你条 UI 订阅 AppStorage['miniOn']；进度/状态由组件 1s 轮询（本机读 AVPlayer，
 *    投屏读 castSession 插值位置）。
 *  - 恢复：点迷你条 → push Player(fromMini) → 页面 adoptMiniSession() 接管实例与状态。
 *  - 挤占：新视频进入播放页（非 fromMini）→ dispose() 释放旧实例。
 *
 * ★本文件不能 import Player（避免循环依赖）——页面需要的能力全部以闭包/静态回调注入。
 */
export class MiniHost {
  static active: boolean = false;
  static player: media.AVPlayer | null = null;
  static castSession: CastSession | null = null;
  static data: MiniHostData = new MiniHostData();
  /** 页面实例保活引用（不直接调用；仅防止 GC 回收其仍绑定在播放器上的事件回调） */
  static pageRef: object | null = null;
  /** surface 同步通道：迷你条 surface 就绪时通知页面实例更新 surfaceId 字段 */
  static surfaceSink: (id: string) => void = () => {};
  /** 移交：播放页在"悬浮"时调用（随后 pop；aboutToDisappear 走轻清理） */
  static handoff(player: media.AVPlayer | null, castSession: CastSession | null, data: MiniHostData): void {
    MiniHost.player = player;
    MiniHost.castSession = castSession;
    MiniHost.data = data;
    MiniHost.active = true;
    AppStorage.setOrCreate('miniOn', true);
    // 投屏会话的保活由页面通过 adoptKeepAlive() 转移进来（见 Player.handoffToMini），
    // 这里不再自行 start，避免与页面侧 stop/start 竞态。
    Logger.info(TAG, `handoff cast=${castSession !== null} title=${data.title}`);
  }

  /** 是否投屏悬浮中 */
  static isCasting(): boolean {
    return MiniHost.castSession !== null;
  }

  /** 迷你条 surface 就绪：画面切到小窗，并把新 surfaceId 同步给仍存活的页面实例 */
  static onMiniSurfaceReady(id: string): void {
    const p = MiniHost.player;
    if (p === null || id.length === 0) {
      return;
    }
    p.surfaceId = id;
    MiniHost.surfaceSink(id);
    Logger.info(TAG, 'mini surface ready');
  }

  /** 迷你条播放/暂停（本机/投屏分派） */
  static togglePlay(): void {
    const cs = MiniHost.castSession;
    if (cs !== null) {
      cs.toggle().catch(() => {});
      return;
    }
    const p = MiniHost.player;
    if (p === null) {
      return;
    }
    if (p.state === 'playing') {
      p.pause().catch(() => {});
    } else if (p.state === 'paused' || p.state === 'prepared') {
      p.play().catch(() => {});
    }
  }

  /** 迷你条显示：是否在播 */
  static nowPlaying(): boolean {
    const cs = MiniHost.castSession;
    if (cs !== null) {
      return cs.isPlaying();
    }
    const p = MiniHost.player;
    return p !== null && p.state === 'playing';
  }

  /** 迷你条显示：当前进度（毫秒） */
  static positionMs(): number {
    const cs = MiniHost.castSession;
    if (cs !== null) {
      return cs.positionMs();
    }
    const p = MiniHost.player;
    if (p === null) {
      return MiniHost.data.curMs;
    }
    const ms = p.currentTime;
    return ms > 0 ? ms : MiniHost.data.curMs;
  }

  /** 迷你条显示：总时长（毫秒） */
  static durationMs(): number {
    const cs = MiniHost.castSession;
    if (cs !== null) {
      const d = cs.durationMs;
      return d > 0 ? d : MiniHost.data.durMs;
    }
    const p = MiniHost.player;
    if (p === null) {
      return MiniHost.data.durMs;
    }
    const ms = p.duration;
    return ms > 0 ? ms : MiniHost.data.durMs;
  }

  /** 点迷你条：恢复播放页（页面接管，播放不中断） */
  static restore(): void {
    if (!MiniHost.active || (MiniHost.player === null && MiniHost.castSession === null)) {
      return;
    }
    const p = new PlayerParams();
    p.fromMini = true;
    NavStack.push('Player', p);
  }

  /** 恢复完成：页面已接管（清宿主状态；不停 MediaSession、不释放播放器） */
  static clearAfterRestore(): void {
    MiniHost.active = false;
    MiniHost.player = null;
    MiniHost.castSession = null;
    MiniHost.pageRef = null;
    MiniHost.surfaceSink = () => {};
    AppStorage.setOrCreate('miniOn', false);
    Logger.info(TAG, 'restored to player page');
  }

  /** 关闭/挤占：保存进度、释放实例、清空状态（幂等） */
  static dispose(): void {
    const cs = MiniHost.castSession;
    const p = MiniHost.player;
    const d = MiniHost.data;
    if (cs !== null) {
      // 投屏悬浮关闭：停电视，取回最终位置写续播。
      // ★长时任务要等 stop 的 SOAP 返回后再释放，避免收尾请求在后台被挂起。
      const rk = d.resumeKey;
      cs.stop().then((finalMs: number) => {
        if (rk.length > 0 && finalMs >= 0) {
          const dur = cs.durationMs > 0 ? cs.durationMs : d.durMs;
          if (dur > 0) {
            AppState.setResume(rk, finalMs, dur);
          }
        }
      }).catch(() => {
      }).then(() => {
        CastKeepAlive.release();
      });
      cs.release();
    } else if (p !== null && d.resumeKey.length > 0) {
      const dur = p.duration > 0 ? p.duration : d.durMs;
      const ms = p.currentTime > 0 ? p.currentTime : d.curMs;
      if (dur > 0) {
        AppState.setResume(d.resumeKey, ms, dur);
      }
    }
    if (p !== null) {
      p.release().catch(() => {});
    }
    MiniHost.player = null;
    MiniHost.castSession = null;
    MiniHost.active = false;
    MiniHost.pageRef = null;
    MiniHost.surfaceSink = () => {};
    if (cs === null) {
      // 本机悬浮：没有网络收尾，直接释放
      CastKeepAlive.release();
    }
    AppStorage.setOrCreate('miniOn', false);
    MediaSession.stop(); // 悬浮会话结束（恢复场景走 clearAfterRestore，不经此处）
    Logger.info(TAG, 'disposed');
  }
}
