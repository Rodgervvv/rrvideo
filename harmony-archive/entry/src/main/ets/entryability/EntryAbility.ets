import { AbilityConstant, UIAbility, Want, ConfigurationConstant, Configuration, errorManager } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { AppState, ExitRecord } from '../model/AppState';
import { WindowBar } from '../common/WindowBar';
import { SafeArea } from '../common/SafeArea';
import { Toast } from '../common/Toast';
import { JsBridge } from '../spider/JsBridge';
import { PosterCache } from '../common/PosterCache';

/** 全局异常观察者 id（onCreate 注册，onDestroy 注销；异常时只落一条诊断，不吞异常） */
let errorObserverId: number = -1;
let rejectionObserver: ((reason: Error | Object, promise: Promise<Object>) => void) | null = null;

const TAG: string = 'EntryAbility';
const DOMAIN: number = 0x5456; // hilog 用户域上限 0xFFFF，超出会被静默丢弃

export default class EntryAbility extends UIAbility {
  private mainWin: window.Window | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onCreate');
    // 上次退出诊断（不需要 root）：原因/子原因/RSS/PSS/时间戳 → prefs，供 SettingsDiag 展示。
    // 注意：lastExitDetailInfo 仅 API 18+ 有；老版本读不到时落默认值，不抛错。
    EntryAbility.recordLastExit(launchParam);
    // 全局未捕获异常/未处理 Promise：只落诊断，不做任何“吞异常/重启”处置（避免掩盖问题）
    EntryAbility.registerErrorObservers();
    // 海报磁盘缓存目录（容量上限 60MB，超限按最后访问时间自动淘汰）
    PosterCache.init(this.context);
    // 启动即应用外观偏好（跟随系统/日间/夜间）
    try {
      const prefOpts: preferences.Options = { name: 'tvbox_prefs' };
      const prefs = preferences.getPreferencesSync(this.context, prefOpts);
      const mode = prefs.getSync('appearance', 'system') as string;
      const cm = mode === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
        : mode === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      this.context.getApplicationContext().setColorMode(cm);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'colorMode setup failed: %{public}s', (e as Error).message);
    }
    AppState.init(this.context).catch((e: Error) => {
      hilog.error(DOMAIN, TAG, 'init failed: %{public}s', e.message);
    });
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    // 窗口尚未就绪时直接跳过：启动早期的 getLastWindow 必然失败，
    // loadContent 回调里会统一应用系统栏配色；此处只处理窗口已存在的场景。
    if (this.mainWin === null) {
      return;
    }
    // 系统深浅色切换时同步系统栏（COLOR_MODE_DARK = 0）
    WindowBar.applyTo(this.mainWin, newConfig.colorMode === 0);
    // 旋转/折叠屏展开等会改变系统栏高度：重新测量安全区，否则页面避让尺寸停留在旧值
    SafeArea.refresh(this.mainWin);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onDestroy');
    EntryAbility.unregisterErrorObservers();
    AppState.flushNow();
  }

  /** 把 launchParam 的上次退出信息落库（最近 3 条；只记非正常退出） */
  private static recordLastExit(p: AbilityConstant.LaunchParam): void {
    try {
      // 只记录“非正常退出”：UPGRADE（安装/升级）与 NORMAL 不写，避免诊断页长期显示无意义记录。
      const r = p.lastExitReason;
      if (r === AbilityConstant.LastExitReason.NORMAL || r === AbilityConstant.LastExitReason.UPGRADE) {
        return;
      }
      const d = p.lastExitDetailInfo;
      const rec = new ExitRecord();
      rec.reason = p.lastExitReason;
      rec.message = p.lastExitMessage !== undefined && p.lastExitMessage !== null ? p.lastExitMessage : '';
      rec.subReason = d !== undefined && d !== null ? d.exitSubReason : -1;
      rec.rss = d !== undefined && d !== null ? d.rss : 0;
      rec.pss = d !== undefined && d !== null ? d.pss : 0;
      rec.at = d !== undefined && d !== null && d.timestamp > 0 ? d.timestamp : Date.now();
      AppState.recordExit(rec);
      hilog.warn(DOMAIN, TAG, 'lastExit reason=%{public}d msg=%{public}s sub=%{public}d rss=%{public}d pss=%{public}d',
        rec.reason, rec.message, rec.subReason, rec.rss, rec.pss);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'recordLastExit failed: %{public}s', (e as Error).message);
    }
  }

  private static registerErrorObservers(): void {
    if (errorObserverId >= 0) {
      return;
    }
    try {
      errorObserverId = errorManager.on('error', {
        onUnhandledException(errMsg: string): void {
          hilog.error(DOMAIN, TAG, 'unhandledException: %{public}s', errMsg);
          AppState.recordError(`unhandledException: ${errMsg}`);
        }
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'error observer failed: %{public}s', (e as Error).message);
    }
    try {
      rejectionObserver = (reason: Error | Object, _promise: Promise<Object>): void => {
        const msg = reason instanceof Error ? `${reason.name}: ${reason.message}` : JSON.stringify(reason);
        hilog.error(DOMAIN, TAG, 'unhandledRejection: %{public}s', msg);
        AppState.recordError(`unhandledRejection: ${msg}`);
      };
      errorManager.on('unhandledRejection', rejectionObserver);
    } catch (e) {
      rejectionObserver = null;
      hilog.error(DOMAIN, TAG, 'rejection observer failed: %{public}s', (e as Error).message);
    }
  }

  private static unregisterErrorObservers(): void {
    if (errorObserverId >= 0) {
      try {
        errorManager.off('error', errorObserverId).catch(() => {
        });
      } catch (e) {
      }
      errorObserverId = -1;
    }
    if (rejectionObserver !== null) {
      try {
        errorManager.off('unhandledRejection', rejectionObserver);
      } catch (e) {
      }
      rejectionObserver = null;
    }
  }

  // 初始窗口尺寸写入 AppStorage（宽→网格列数响应式断点；高→首页首屏 Banner 高度首帧估算）
  private static publishWindowSize(win: window.Window): void {
    try {
      const rect = win.getWindowProperties().windowRect;
      AppStorage.setOrCreate('winWidth', rect.width / WindowBar.density());
      AppStorage.setOrCreate('winHeight', rect.height / WindowBar.density());
      hilog.info(DOMAIN, TAG, 'publishWindowSize: %{public}sx%{public}s px, winH=%{public}s vp',
        `${rect.width}`, `${rect.height}`, `${rect.height / WindowBar.density()}`);
    } catch (e) {
      // 忽略：页面侧有默认值兜底
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageCreate');
    // 全局沉浸：窗口铺满全屏，状态栏/导航条不再占用布局空间，各页面按 SafeArea 自行避让
    try {
      const win = windowStage.getMainWindowSync();
      this.mainWin = win;
      SafeArea.setup(win);
      EntryAbility.publishWindowSize(win);
      // 2in1 拖拽缩放 / 分屏等只改窗口尺寸、不触发 Configuration 变化的场景也要重算
      win.on('windowSizeChange', (size: window.Size) => {
        if (this.mainWin !== null) {
          SafeArea.refresh(this.mainWin);
        }
        // 尺寸写入 AppStorage：宽→网格列数（响应式断点），高→首屏 Banner 高度估算
        AppStorage.setOrCreate('winWidth', size.width / WindowBar.density());
        AppStorage.setOrCreate('winHeight', size.height / WindowBar.density());
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'safeArea setup failed: %{public}s', (e as Error).message);
    }
    // 先进开屏页（首帧与系统启动窗同底色同图标，衔接无跳变），再过渡到主页
    windowStage.loadContent('pages/Splash', async (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      // 系统栏与导航条融入应用底色（随外观模式变化）
      // 用主窗口直接应用：冷启动时 getLastWindow 会因顶层窗口未创建而失败
      if (this.mainWin !== null) {
        WindowBar.applyTo(this.mainWin, WindowBar.isDarkConfig(this.context));
        // ★窗口尺寸已稳定（全屏布局生效），再发布一次：
        //   onWindowStageCreate 里那次读取可能早于全屏布局生效（windowRect 尚未更新），
        //   而之后不一定再有 windowSizeChange → 首屏高度估算会一直用偏小的旧值。
        EntryAbility.publishWindowSize(this.mainWin);
      } else {
        await WindowBar.apply(this.context, WindowBar.isDarkConfig(this.context));
      }
      // 全局 Toast 挂载 UI 上下文（必须在 loadContent 之后：此前窗口无 Uicontent）
      try {
        Toast.attach(windowStage.getMainWindowSync().getUIContext());
      } catch (e) {
        hilog.error(DOMAIN, TAG, 'toast attach failed: %{public}s', (e as Error).message);
      }
      // JS 蜘蛛引擎：内置库落到沙箱 + 启动原生 VM（约 1.2MB 写入，延后到界面起来再做）
      setTimeout(() => {
        try {
          JsBridge.init(this.context);
        } catch (e) {
          hilog.error(DOMAIN, TAG, 'js engine init failed: %{public}s', (e as Error).message);
        }
      }, 120);
      hilog.info(DOMAIN, TAG, '%{public}s', 'loadContent ok');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onForeground');    // 播放页处于沉浸全屏时：回前台重申隐藏（系统可能在恢复过程中把条重新显示出来，
    // 而 onShown 在前后台切换时不会触发，没人会再把它隐藏回去）。
    // 否则：兜底恢复系统条——播放页异常退出（崩溃/强杀/系统手势）可能遗留隐藏状态，
    // 会让首页/设置页没有状态栏与导航条。
    if (this.mainWin !== null) {
      if (AppState.playerImmersive) {
        this.mainWin.setWindowSystemBarEnable([]).catch(() => {
        });
      } else {
        this.mainWin.setWindowSystemBarEnable(['status', 'navigation']).catch(() => {
        });
        // 同步重算避让高度：显隐系统条不改变窗口尺寸，windowSizeChange 不会触发，
        // 不重算的话 safeTop 会停留在全屏时的 0（返回详情页标题栏与状态栏重合）
        const mw = this.mainWin;
        SafeArea.refresh(mw);
        EntryAbility.publishWindowSize(mw); // 顺带把窗口尺寸刷新（首页首屏高度估算依赖它）
        setTimeout(() => {
          SafeArea.refresh(mw);
          EntryAbility.publishWindowSize(mw);
        }, 160);
      }
    }
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onBackground');
    // 落盘合并缓冲：切后台必须把待写数据刷下去（否则最多丢 1 秒内的续播/收藏变更）
    AppState.flushNow();
  }
}
