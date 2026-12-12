import { Haptic } from '../common/Haptic';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { AppState } from '../model/AppState';
import { Theme } from '../common/Theme';
import { WindowBar } from '../common/WindowBar';
import { NavStack } from '../common/NavStack';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';
import { SettingRadioRow } from '../components/SettingRows';
import { DialogCenter } from '../common/DialogCenter';

/**
 * 外观（二级页，自 Settings → 外观与显示 → 外观 进入）
 * 多选项以纵向列表呈现：每项一行说明文字，选中项标题高亮 + 右侧勾。
 * 选择后立即生效（全局深浅色 + 系统栏同步）。
 */
@Component
export struct SettingsAppearance {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winHeight') winHeight: number = 720;
  @State pageIn: boolean = false; // 入场动效门控
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State appearance: string = 'system';

  // NavDestination.onShown：进入/返回均刷新，保证与存储一致
  private onEnter(): void {
    this.appearance = AppState.appearance;
  }

  private pick(mode: string): void {
    if (this.appearance === mode) {
      return;
    }
    Haptic.light();
    this.appearance = mode;
    AppState.setAppearance(mode);
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const cm = mode === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
      : mode === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    ctx.getApplicationContext().setColorMode(cm);
    // 立即刷新系统栏底色
    const isDark: boolean = mode === 'dark'
      || (mode !== 'light' && WindowBar.isDarkConfig(ctx));
    WindowBar.apply(ctx, isDark);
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

      Text('外观与显示')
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
              SettingRadioRow({
                title: '跟随系统',
                desc: '与系统的深浅色设置保持一致',
                checked: this.appearance === 'system',
                onTap: () => {
                  this.pick('system');
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              SettingRadioRow({
                title: '日间',
                desc: '始终使用浅色外观',
                checked: this.appearance === 'light',
                onTap: () => {
                  this.pick('light');
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              SettingRadioRow({
                title: '夜间',
                desc: '始终使用深色外观',
                checked: this.appearance === 'dark',
                onTap: () => {
                  this.pick('dark');
                }
              })
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
            .backgroundColor($r('app.color.tv_bg_card'))
            .borderRadius(Theme.RADIUS)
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
      this.onEnter();
    })
  }
}
