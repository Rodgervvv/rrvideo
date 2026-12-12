import { common, Want, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { AppState } from '../model/AppState';
import { Logger } from './Logger';
import { Toast } from './Toast';

const TAG: string = 'CastKeepAlive';

/**
 * 投屏长时任务单例（2026-10-18）。
 *
 * 为什么做成单例：
 *   投屏会话会在 Player 页面 ↔ MiniHost 悬浮条之间移交，如果长时任务跟着“页面”走，
 *   就会出现“悬浮后任务被释放、投屏仍在跑”的缺口，或者两边各申请一份导致重复通知。
 *   长时任务本质是应用级的，统一由本类申请/释放即可：
 *     - Player.startKeepAlive() / MiniHost.dispose() 都调 acquire()/release()；
 *     - handoff（悬浮）不 release，任务自然延续；
 *     - 恢复（adoptMiniSession）再 acquire() 是幂等的，不会二次申请。
 *
 * 状态机：
 *   - active 只在 startBackgroundRunning 成功后置 true；
 *   - pending 防止并发重复申请；
 *   - gen 代次号让“stop 之后才返回的旧申请”作废并自行释放；
 *   - cancel 是真正取消（复位 active + 提示）；suspend 只是挂起（记录，回前台自动激活）。
 */
export class CastKeepAlive {
  private static active: boolean = false;
  private static pending: boolean = false;
  private static gen: number = 0;
  private static cancelCb: ((info: backgroundTaskManager.ContinuousTaskCancelInfo) => void) | null = null;
  private static suspendCb: ((info: backgroundTaskManager.ContinuousTaskSuspendInfo) => void) | null = null;

  static isActive(): boolean {
    return CastKeepAlive.active;
  }

  /** 申请（幂等）。投屏开始时调用；悬浮/恢复重复调用无副作用。 */
  static acquire(): void {
    if (CastKeepAlive.active || CastKeepAlive.pending) {
      return;
    }
    const ctx = AppState.context;
    if (ctx === null) {
      Logger.error(TAG, 'acquire: context not ready');
      return;
    }
    CastKeepAlive.pending = true;
    const gen = ++CastKeepAlive.gen;
    try {
      const w: Want = { bundleName: 'com.rodger.rrvideo', abilityName: 'EntryAbility' };
      const info: wantAgent.WantAgentInfo = {
        wants: [w],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      wantAgent.getWantAgent(info).then((agent: Object) => {
        backgroundTaskManager.startBackgroundRunning(ctx as common.UIAbilityContext,
          backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent)
          .then(() => {
            if (gen !== CastKeepAlive.gen) {
              // 申请期间已 release：这条任务没人要，立即释放（若已有新任务则不抢）
              Logger.info(TAG, 'stale acquire success -> release');
              CastKeepAlive.releaseStale();
              return;
            }
            CastKeepAlive.pending = false;
            CastKeepAlive.active = true;
            CastKeepAlive.bindEvents();
            Logger.info(TAG, 'started');
          })
          .catch((e: Error) => {
            if (gen !== CastKeepAlive.gen) {
              return;
            }
            CastKeepAlive.pending = false;
            CastKeepAlive.active = false;
            Logger.error(TAG, `start failed: ${e.message}`);
          });
      }).catch((e: Error) => {
        if (gen !== CastKeepAlive.gen) {
          return;
        }
        CastKeepAlive.pending = false;
        Logger.error(TAG, `wantAgent failed: ${e.message}`);
      });
    } catch (e) {
      CastKeepAlive.pending = false;
      Logger.error(TAG, `setup failed: ${(e as Error).message}`);
    }
  }

  /** 释放（幂等）。退出投屏/悬浮会话结束时调用。 */
  static release(): void {
    CastKeepAlive.gen++;
    CastKeepAlive.pending = false;
    if (!CastKeepAlive.active) {
      CastKeepAlive.unbindEvents();
      return;
    }
    CastKeepAlive.active = false;
    CastKeepAlive.unbindEvents();
    const ctx = AppState.context;
    if (ctx === null) {
      return;
    }
    try {
      backgroundTaskManager.stopBackgroundRunning(ctx).catch(() => {
      });
      Logger.info(TAG, 'released');
    } catch (e) {
      Logger.error(TAG, `release failed: ${(e as Error).message}`);
    }
  }

  /** 旧申请成功但已作废：只有当前没有 active/pending 时才真正释放，避免误杀新任务。 */
  private static releaseStale(): void {
    if (CastKeepAlive.active || CastKeepAlive.pending) {
      Logger.info(TAG, 'stale task left to current owner');
      return;
    }
    const ctx = AppState.context;
    if (ctx === null) {
      return;
    }
    try {
      backgroundTaskManager.stopBackgroundRunning(ctx).catch(() => {
      });
    } catch (e) {
      Logger.error(TAG, `releaseStale failed: ${(e as Error).message}`);
    }
  }

  private static bindEvents(): void {
    if (CastKeepAlive.cancelCb === null) {
      CastKeepAlive.cancelCb = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        CastKeepAlive.active = false;
        CastKeepAlive.pending = false;
        Logger.error(TAG, `cancelled: id=${info.id} reason=${info.reason}`);
        Toast.warn('后台保活已被系统停止');
        CastKeepAlive.unbindEvents();
      };
      try {
        backgroundTaskManager.on('continuousTaskCancel', CastKeepAlive.cancelCb);
      } catch (e) {
        Logger.error(TAG, `bind cancel failed: ${(e as Error).message}`);
        CastKeepAlive.cancelCb = null;
      }
    }
    if (CastKeepAlive.suspendCb === null) {
      CastKeepAlive.suspendCb = (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
        Logger.info(TAG, `suspended: reason=${info.suspendReason} state=${info.suspendState}`);
      };
      try {
        backgroundTaskManager.on('continuousTaskSuspend', CastKeepAlive.suspendCb);
      } catch (e) {
        Logger.error(TAG, `bind suspend failed: ${(e as Error).message}`);
        CastKeepAlive.suspendCb = null;
      }
    }
  }

  private static unbindEvents(): void {
    if (CastKeepAlive.cancelCb !== null) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', CastKeepAlive.cancelCb);
      } catch (e) {
      }
      CastKeepAlive.cancelCb = null;
    }
    if (CastKeepAlive.suspendCb !== null) {
      try {
        backgroundTaskManager.off('continuousTaskSuspend', CastKeepAlive.suspendCb);
      } catch (e) {
      }
      CastKeepAlive.suspendCb = null;
    }
  }
}
