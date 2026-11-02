import { window, display } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { Logger } from './Logger';

const TAG: string = 'WindowBar';

// 系统栏/导航条与外观模式联动：底色透明（内容沉浸延伸到栏下），仅文字颜色随深浅
export class WindowBar {
  /**
   * 直接对指定窗口应用系统栏配色。
   * 冷启动阶段 window.getLastWindow() 会因"顶层窗口尚未创建"而失败，
   * 因此 EntryAbility 应优先用 windowStage.getMainWindowSync() 拿到窗口后调用本方法。
   */
  static applyTo(win: window.Window, isDark: boolean): void {
    try {
      const bg = isDark ? '#000000' : '#F6F6FA';
      const fg = isDark ? '#EDEDF2' : '#1B1B22';
      win.setBackgroundColor(bg);
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: fg,
        navigationBarColor: '#00000000',
        navigationBarContentColor: fg
      });
    } catch (e) {
      Logger.error(TAG, `applyTo: ${(e as Error).message}`);
    }
  }

  /** 按上下文取当前窗口再应用（配置变化等已有窗口的场景） */
  static async apply(ctx: common.UIAbilityContext, isDark: boolean): Promise<void> {
    try {
      const win = await window.getLastWindow(ctx);
      WindowBar.applyTo(win, isDark);
    } catch (e) {
      Logger.error(TAG, `apply: ${(e as Error).message}`);
    }
  }

  // 从 Context 当前配置推断深浅
  static isDarkConfig(ctx: common.UIAbilityContext): boolean {
    try {
      return ctx.config.colorMode === 0; // ConfigurationConstant.ColorMode.COLOR_MODE_DARK
    } catch (e) {
      return false;
    }
  }

  // px → vp 换算系数
  static density(): number {
    try {
      const d = display.getDefaultDisplaySync();
      return d.densityPixels > 0 ? d.densityPixels : 1;
    } catch (e) {
      return 1;
    }
  }
}
