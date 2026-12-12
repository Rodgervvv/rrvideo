import { HomeView } from './HomeView';
import { NewHomeView } from './NewHomeView';
import { Mine } from './Mine';
import { SearchPage } from './Search';
import { Settings } from './Settings';
import { SettingsAgg } from './SettingsAgg';
import { SettingsAppearance } from './SettingsAppearance';
import { SettingsData } from './SettingsData';
import { SettingsDiag } from './SettingsDiag';
import { About } from './About';
import { Detail } from './Detail';
import { Player } from './Player';
import { MyList } from './MyList';
import { NavStack } from '../common/NavStack';
import { AppState } from '../model/AppState';
import { MiniPlayer } from '../components/MiniPlayer';
import { DialogHost } from '../components/DialogHost';

// 主容器：鸿蒙原生 Navigation 路由宿主（替代已废弃的 @ohos.router）。
// 首页作为根内容常驻，其余页面以 NavDestination 形式推入同一个 NavPathStack。
@Entry
@Component
struct Index {
  @State tick: number = 0;
  /**
   * 首页形态：true=新版聚合首页；false=旧版（设置页可切换，默认开）。
   *
   * ★用 @StorageProp 订阅而不是 @State + onPageShow：
   * onPageShow 是 @Entry 页的生命周期，**同页内 NavDestination 弹栈返回时不会触发**，
   * 导致设置页关掉开关后返回首页仍是聚合首页。改成 AppStorage 后一改即时切换。
   */
  @StorageProp('aggHomeOn') aggHomeOn: boolean = true;
  /** 迷你悬浮条是否显示（MiniHost 移交/恢复时写 AppStorage） */
  @StorageProp('miniOn') miniOn: boolean = false;
  /**
   * 配置代次：设置页切换/删除配置源后 `AppState.setConfig` 会写此值。
   * ★NavDestination 弹栈返回时 onPageShow 不触发，靠订阅此值通知首页重载
   * （此前只靠 onPageShow，导致"切源后返回首页不刷新"）。
   */
  @StorageProp('configEpoch') @Watch('onConfigEpoch') configEpoch: number = 0;
  private stack: NavPathStack = NavStack.init();

  aboutToAppear(): void {
    // 用持久化值初始化全局开关（AppStorage 首次可能还没有这个 key）
    AppStorage.setOrCreate('aggHomeOn', AppState.aggHomeEnabled());
    AppStorage.setOrCreate('configEpoch', AppState.version);
  }

  onConfigEpoch(): void {
    // 配置源已切换 → 通知首页重查配置（等价于 onPageShow 的 tick++）
    this.tick++;
  }

  onPageShow(): void {
    // 从设置/我的等页面返回：通知首页重查配置
    this.tick++;
  }

  // 路由表：name 由 NavStack.push 传入
  @Builder
  pageMap(name: string) {
    if (name === 'Detail') {
      Detail()
    } else if (name === 'Player') {
      Player()
    } else if (name === 'Search') {
      SearchPage()
    } else if (name === 'Settings') {
      Settings()
    } else if (name === 'SettingsAgg') {
      SettingsAgg()
    } else if (name === 'SettingsAppearance') {
      SettingsAppearance()
    } else if (name === 'SettingsData') {
      SettingsData()
    } else if (name === 'SettingsDiag') {
      SettingsDiag()
    } else if (name === 'Mine') {
      Mine()
    } else if (name === 'MyList') {
      MyList()
    } else if (name === 'About') {
      About()
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Navigation(this.stack) {
        Column() {
          if (this.aggHomeOn) {
            NewHomeView({ tick: this.tick })
          } else {
            HomeView({ tick: this.tick })
          }
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
      .hideTitleBar(true)
      .mode(NavigationMode.Stack)
      .navDestination(this.pageMap)

      // 全局对话框宿主（居中卡片，覆盖所有页面；须在迷你条之上）
      DialogHost()

      // 迷你悬浮播放条（全局顶层：跨页面悬浮，播放页已退出时显示）
      if (this.miniOn) {
        MiniPlayer()
      }
    }
    .width('100%')
    .height('100%')
  }
}
