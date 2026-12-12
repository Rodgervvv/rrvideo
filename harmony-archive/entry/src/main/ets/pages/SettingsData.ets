import { AppState } from '../model/AppState';
import { Theme } from '../common/Theme';
import { Toast } from '../common/Toast';
import { NavStack } from '../common/NavStack';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';
import { PosterCache } from '../common/PosterCache';
import { AggCache } from '../common/AggCache';
import { SearchCache } from '../common/SearchCache';
import { SettingActionRow } from '../components/SettingRows';
import { DialogCenter } from '../common/DialogCenter';

/**
 * 数据管理（二级页，自 Settings → 记录与数据 → 数据管理 进入）
 * 清空/重置类低频危险操作统一收拢在此，避免误触。
 */
@Component
export struct SettingsData {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winHeight') winHeight: number = 720;
  @State pageIn: boolean = false; // 入场动效门控
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State cacheSize: string = ''; // 海报缓存大小文本（进入页面 / 清空后刷新）

  /**
   * 刷新缓存大小显示。★2026-11-06 分池：低清（网格）与高清（首屏大图）分开记账，
   * 两池预算不同（40MB / 80MB），合在一起显示会让用户以为「怎么这么大」。
   */
  private refreshCacheSize(): void {
    const u = PosterCache.usedBreakdown();
    const low = SettingsData.fmtBytes(u.low);
    const high = SettingsData.fmtBytes(u.high);
    if (low.length === 0 && high.length === 0) {
      this.cacheSize = '暂无缓存';
      return;
    }
    this.cacheSize = `低清 ${low.length > 0 ? low : '0 B'} / 高清 ${high.length > 0 ? high : '0 B'}`;
  }

  private static fmtBytes(n: number): string {
    if (n <= 0) {
      return '';
    }
    if (n >= 1048576) {
      return `${(n / 1048576).toFixed(1)} MB`;
    }
    if (n >= 1024) {
      return `${Math.round(n / 1024)} KB`;
    }
    return `${n} B`;
  }

  // 危险确认弹窗（本页共用）——统一走 DialogCenter（全 App 弹窗唯一入口）
  confirmClear(title: string, message: string, onOk: () => void): void {
    DialogCenter.confirm(title, message, onOk);
  }

  aboutToAppear(): void {
    // 页面入场动效（2026-10-18 视觉统一）：opacity 0 / 下移 16vp 挂载 → animateTo 归位（只播一次）
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN }, () => {
        this.pageIn = true;
      });
    }, 60);
  }

  // 顶栏：由 GlassHeader 承载（毛玻璃，内容从下面滚过）
  @Builder
  TitleBar() {
    Row({ space: 6 }) {
      Button() {
        Image($r('app.media.ic_back'))
          .width(20)
          .height(20)
          .fillColor($r('app.color.tv_text'))
      }
      .type(ButtonType.Circle)
      .backgroundColor(Color.Transparent)
      .width(38)
      .height(38)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
      .accessibilityText('返回')
      .onClick(() => {
        NavStack.pop();
      })

      Text('记录与数据')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
        .layoutWeight(1)
    }
    .width('100%')
    .height(50)
    .padding({ left: 8, right: 8 })
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        Scroll() {
          Column({ space: 10 }) {
            // 页头占位（随滚动滚走 → 内容可穿到毛玻璃下面）
            Blank().height(this.safeTop + 50 + GLASS_TAIL_VP)
            Column() {
              SettingActionRow({
                icon: $r('app.media.ic_star'),
                title: '清空收藏',
                sub: '删除当前配置源的全部收藏',
                danger: false,
                onTap: () => {
                  this.confirmClear('清空收藏', '确定清空当前配置源的全部收藏吗？', (): void => {
                    AppState.clearFavorites();
                    Toast.success('收藏已清空');
                  });
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              SettingActionRow({
                icon: $r('app.media.ic_refresh'),
                title: '清空观看记录与续播',
                sub: '删除当前配置源的观看记录及全部续播进度',
                danger: false,
                onTap: () => {
                  this.confirmClear('清空观看记录', '确定清空当前配置源的观看记录及全部续播进度吗？', (): void => {
                    AppState.clearHistory();
                    AppState.clearResume();
                    Toast.success('观看记录已清空');
                  });
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              // 清空缓存（2026-11-13 扩展）：海报图片磁盘缓存 + 全部数据缓存
              // （豆瓣/评分/百科/翻译/Emby/封面/CMS/图片尺寸/TVmaze 否定 + 源健康状态）
              // 删后浏览时自动重新请求/下载，无数据风险；用户数据（收藏/历史/续播/设置）不受影响
              SettingActionRow({
                icon: $r('app.media.ic_delete'),
                title: '清空缓存',
                sub: this.cacheSize.length > 0 ? this.cacheSize : '海报图片 + 豆瓣/评分/百科等数据缓存',
                danger: false,
                onTap: () => {
                  this.confirmClear('清空缓存',
                    '将删除海报图片缓存，以及豆瓣、评分、百科、翻译等全部数据缓存（浏览时会自动重新请求）。确定继续吗？',
                    (): void => {
                      PosterCache.clear();
                      const n = AppState.clearDataCaches();
                      AggCache.clear();
                      SearchCache.clear();
                      this.refreshCacheSize();
                      Toast.success(`缓存已清空（含 ${n} 条数据缓存）`);
                    });
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              SettingActionRow({
                icon: $r('app.media.ic_restore'),
                title: '恢复默认设置',
                sub: '清空全部数据并重置应用',
                danger: true,
                onTap: () => {
                  this.confirmClear('恢复默认设置', '将清空全部配置源、收藏、观看记录、续播与外观设置。确定继续吗？', (): void => {
                    AppState.resetAll();
                    PosterCache.clear(); // prefs 之外的两池图片文件一并清掉（2026-11-13）
                    AggCache.clear();
                    SearchCache.clear();
                    this.refreshCacheSize();
                    Toast.success('已恢复默认设置，重新添加配置源即可使用');
                  });
                }
              })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
            .backgroundColor($r('app.color.tv_bg_card'))
            .borderRadius(Theme.RADIUS)

            Text('以上操作不可撤销，请谨慎操作')
              .fontSize(11)
              .fontColor($r('app.color.tv_text_faint'))
              .width('100%')
              .padding({ left: 4 })
          }
          .padding({ left: 14, right: 14, top: 2, bottom: 10 })
          .constraintSize({ minHeight: '100%' })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        // ★页头变半径模糊：模糊对象是滚动内容自己，渐变锚定视口
        .linearGradientBlur(
          vp2px(GLASS_RADIUS_VP),
          glassBlurOptions(this.safeTop + 50 + GLASS_TAIL_VP, this.winHeight)
        )

        GlassHeader({ bandH: 50 + GLASS_TAIL_VP }) {
          this.TitleBar()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.tv_bg'))
      // 入场动效（2026-10-18）：配合 aboutToAppear 的 animateTo，只播一次
      .opacity(this.pageIn ? 1 : 0)
      .translate({ y: this.pageIn ? 0 : 16 })
    }
    .hideTitleBar(true)
    // 全局对话框打开时，返回键只关对话框（宿主挂在 Index 顶层，收不到 NavDestination 返回事件）
    .onBackPressed(() => {
      if (DialogCenter.isOpen()) {
        DialogCenter.close();
        return true;
      }
      return false;
    })
    .onShown(() => {
      this.refreshCacheSize(); // 每次显示刷新（首次进入 / 从其它页返回）
    })
  }
}
