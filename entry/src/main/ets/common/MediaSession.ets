import { avSession as AVSessionManager } from '@kit.AVSessionKit';
import { common } from '@kit.AbilityKit';
import { Logger } from './Logger';

const TAG: string = 'MediaSession';

/**
 * 系统播控（媒体控制中心 / 锁屏媒体卡）接入封装。
 *
 * 职责：把"当前播放/投屏"的标题、海报、时长、进度与播放状态同步给系统；
 * 把系统侧的播放/暂停/切集/拖进度回调转发给接入方（Player 页面）。
 * 全链路容错：任何一步失败只记录日志，绝不影响播放本身。
 *
 * 边界（用户定稿 2026-10-15）：**只做前台播控显示与遥控，不做后台播放**——
 * App 切后台仍按既有逻辑暂停；本封装不申请长时任务、不改变暂停行为。
 */
export class MediaSession {
  private static session: AVSessionManager.AVSession | null = null;

  // 系统控制回调（由 Player 页面注入；停止时重置为空操作）
  static onPlay: () => void = () => {};
  static onPause: () => void = () => {};
  static onStop: () => void = () => {};
  static onSeek: (ms: number) => void = () => {};
  static onNext: () => void = () => {};
  static onPrev: () => void = () => {};

  /** 进入播放页调用（幂等：已创建则复用）。失败静默，不影响播放。 */
  static start(ctx: common.UIAbilityContext): void {
    if (MediaSession.session !== null) {
      return;
    }
    AVSessionManager.createAVSession(ctx, 'tvbox_player', 'video').then((s: AVSessionManager.AVSession) => {
      MediaSession.session = s;
      s.on('play', () => {
        MediaSession.onPlay();
      });
      s.on('pause', () => {
        MediaSession.onPause();
      });
      s.on('stop', () => {
        MediaSession.onStop();
      });
      s.on('seek', (time: number) => {
        MediaSession.onSeek(time);
      });
      s.on('playNext', () => {
        MediaSession.onNext();
      });
      s.on('playPrevious', () => {
        MediaSession.onPrev();
      });
      return s.activate();
    }).then(() => {
      Logger.info(TAG, 'session activated');
    }).catch((e: Error) => {
      Logger.error(TAG, `start: ${e.message}`);
      MediaSession.session = null;
    });
  }

  /** 同步元数据（标题/海报/总时长）；起播、切集、换源时调用（重复调用无害） */
  static setMeta(title: string, poster: string, durationMs: number, assetId: string): void {
    const s = MediaSession.session;
    if (s === null) {
      return;
    }
    const meta: AVSessionManager.AVMetadata = {
      assetId: assetId.length > 0 ? assetId : 'tvbox',
      title: title.length > 0 ? title : 'RR影视',
      artist: 'RR影视'
    };
    if (poster.length > 0) {
      meta.mediaImage = poster; // 支持网络 URl 字符串或 PixelMap
    }
    if (durationMs > 0) {
      meta.duration = durationMs; // 系统按"时长+进度"自动计算播控条位置
    }
    s.setAVMetadata(meta).catch((e: Error) => {
      Logger.error(TAG, `setMeta: ${e.message}`);
    });
  }

  /** 同步播放状态与进度；系统按 updateTime 自动插值推进，无需高频调用 */
  static setState(playing: boolean, positionMs: number, durationMs: number, speed: number = 1): void {
    const s = MediaSession.session;
    if (s === null) {
      return;
    }
    const st: AVSessionManager.AVPlaybackState = {
      state: playing
        ? AVSessionManager.PlaybackState.PLAYBACK_STATE_PLAY
        : AVSessionManager.PlaybackState.PLAYBACK_STATE_PAUSE,
      speed: speed > 0 ? speed : 1,
      position: {
        elapsedTime: Math.max(0, Math.round(positionMs)),
        updateTime: Date.now()
      }
    };
    if (durationMs > 0) {
      st.duration = durationMs;
    }
    s.setAVPlaybackState(st).catch((e: Error) => {
      Logger.error(TAG, `setState: ${e.message}`);
    });
  }

  /** 退出播放页调用：注销回调并销毁会话（幂等） */
  static stop(): void {
    MediaSession.onPlay = () => {};
    MediaSession.onPause = () => {};
    MediaSession.onStop = () => {};
    MediaSession.onSeek = () => {};
    MediaSession.onNext = () => {};
    MediaSession.onPrev = () => {};
    const s = MediaSession.session;
    MediaSession.session = null;
    if (s === null) {
      return;
    }
    s.deactivate().then(() => {
      return s.destroy();
    }).then(() => {
      Logger.info(TAG, 'session stopped');
    }).catch((e: Error) => {
      Logger.error(TAG, `stop: ${e.message}`);
    });
  }

  /** 会话是否已激活（接入方推送前判断，避免无谓调用） */
  static isOn(): boolean {
    return MediaSession.session !== null;
  }
}
