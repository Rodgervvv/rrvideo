import { promptAction, UIContext } from '@kit.ArkUI';
import { Logger } from './Logger';

const TAG: string = 'Toast';

/** 提示分级：不同状态不同色调/符号/时长 */
export enum ToastLevel {
  INFO = 0,
  SUCCESS = 1,
  WARN = 2,
  ERROR = 3
}

/**
 * 应用级 Toast（分级提示，系统 Toast 实现）：
 * - 生命周期由系统框架托管：自动消失，绝无滞留/悬浮遮挡问题
 * - 样式完全用系统默认：日间白底深字 / 夜间黑底浅字，自动随外观切换
 *   （自定义 backgroundColor+backgroundBlurStyle 会互相混合、且不随主题，
 *    实测日间显示发灰并伴随闪黑动画——故一律不传颜色参数）
 * - 分级只体现在符号前缀与停留时长：
 *   INFO    原文          1.8s
 *   SUCCESS ✓ 原文        1.8s
 *   WARN    ！原文        2.6s
 *   ERROR   ✕ 原文        3.2s
 * 说明：此前用 openCustomDialog 自定义弹层，实测会被页面级对话框
 * （多仓选择/确认框等）干扰导致关闭调用失效、Toast 滞留悬浮——已弃用该方案。
 */
export class Toast {
  private static uiCtx: UIContext | null = null;

  // 保留挂载入口（兼容调用方）；系统 Toast 不依赖 UI 上下文，仅记录
  static attach(ctx: UIContext): void {
    Toast.uiCtx = ctx;
    Logger.info(TAG, 'ui context attached');
  }

  static info(message: string): void {
    Toast.show(message, ToastLevel.INFO);
  }

  static success(message: string): void {
    Toast.show(message, ToastLevel.SUCCESS);
  }

  static warn(message: string): void {
    Toast.show(message, ToastLevel.WARN);
  }

  static error(message: string): void {
    Toast.show(message, ToastLevel.ERROR);
  }

  static show(message: string, level: ToastLevel = ToastLevel.INFO): void {
    if (message.length === 0) {
      return;
    }
    let text = message;
    let duration = 1800;
    if (level === ToastLevel.SUCCESS) {
      text = `✓ ${message}`;
    } else if (level === ToastLevel.WARN) {
      text = `！${message}`;
      duration = 2600;
    } else if (level === ToastLevel.ERROR) {
      text = `✕ ${message}`;
      duration = 3200;
    }
    const options: promptAction.ShowToastOptions = {
      message: text,
      duration: duration
    };
    const ctx = Toast.uiCtx;
    try {
      if (ctx !== null) {
        ctx.getPromptAction().showToast(options);
      } else {
        promptAction.showToast(options);
      }
    } catch (e) {
      Logger.error(TAG, `showToast: ${(e as Error).message}`);
      try {
        promptAction.showToast(options);
      } catch (e2) {
        Logger.error(TAG, `fallback toast: ${(e2 as Error).message}`);
      }
    }
  }

  // 保留空实现（历史调用方兜底；系统 Toast 无需清理）
  static reap(): void {
  }
}
