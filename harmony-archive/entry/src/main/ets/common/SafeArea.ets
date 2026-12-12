import { window, display } from '@kit.ArkUI';
import { Logger } from './Logger';

const TAG: string = 'SafeArea';

/**
 * 全局沉浸布局的安全区尺寸（vp）。
 * EntryAbility 启动时对主窗口执行 setWindowLayoutFullScreen(true)——状态栏/导航条
 * 对所有页面都不再占用布局空间（内容可画到导航条下方），由各页面用本尺寸自行避让：
 * 页头 padding-top = safeTop，滚动内容 padding-bottom = 基础值 + safeBottom。
 *
 * 响应式：测量结果同时写入 AppStorage（键 safeTop / safeBottom），页面用
 * @StorageProp 订阅——旋转、折叠屏展开、2in1 窗口缩放后重新测量即可自动重排，
 * 避免停留在启动时的值导致内容被系统栏压住。
 */
export class SafeArea {
  static top: number = 0;
  static bottom: number = 0;

  static setup(win: window.Window): void {
    try {
      win.setWindowLayoutFullScreen(true);
    } catch (e) {
      Logger.error(TAG, `layoutFullScreen: ${(e as Error).message}`);
    }
    SafeArea.refresh(win);
  }

  /** 重新测量并写入 AppStorage。配置变化（旋转/折叠/深浅）与窗口尺寸变化时需再次调用。 */
  static refresh(win: window.Window): void {
    try {
      const d = display.getDefaultDisplaySync();
      const density = d.densityPixels > 0 ? d.densityPixels : 1;
      const sys = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const top = sys.topRect.height / density;
      const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const bottom = nav.bottomRect.height / density;
      // 仅在数值真正变化时写入，避免窗口拖动缩放期间高频触发全页面重排
      if (Math.abs(top - SafeArea.top) > 0.5) {
        SafeArea.top = top;
        AppStorage.setOrCreate('safeTop', top);
      }
      if (Math.abs(bottom - SafeArea.bottom) > 0.5) {
        SafeArea.bottom = bottom;
        AppStorage.setOrCreate('safeBottom', bottom);
      }
      Logger.info(TAG, `safe area: top=${SafeArea.top} bottom=${SafeArea.bottom}`);
    } catch (e) {
      Logger.error(TAG, `avoidArea: ${(e as Error).message}`);
    }
  }
}
