import { bundleManager } from '@kit.AbilityKit';
import { Theme } from '../common/Theme';
import { NavStack } from '../common/NavStack';
import { DialogCenter } from '../common/DialogCenter';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';

// 关于页：应用身份、项目说明与免责声明（自设置页/我的页 footer 收拢）
@Component
export struct About {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winHeight') winHeight: number = 720;
  @State pageIn: boolean = false; // 入场动效门控
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State version: string = '';

  aboutToAppear(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.version = info.versionName;
    } catch (e) {
    }
    // 入场动效（2026-10-18）：只对这一次状态翻转做动画
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN }, () => {
        this.pageIn = true;
      });
    }, 60);
  }

  @Builder
  InfoCard(title: string, body: string) {
    Column({ space: 8 }) {
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
      Text(body)
        .fontSize(12)
        .fontColor($r('app.color.tv_text_sub'))
        .lineHeight(20)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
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

      Text('关于')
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
        Column({ space: 12 }) {
          // 页头占位（随滚动滚走 → 内容可穿到毛玻璃下面）
          Blank().height(this.safeTop + 50 + GLASS_TAIL_VP)
          // 品牌块
          Column({ space: 10 }) {
            Image($r('app.media.startIcon'))
              .width(72)
              .height(72)
            Text('RR影视')
              .fontSize(24)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.tv_text'))
              .letterSpacing(1)
            Text(this.version !== '' ? `V${this.version}` : '')
              .fontSize(12)
              .fontColor($r('app.color.tv_text_faint'))
              .letterSpacing(2)
          }
          .width('100%')
          .padding({ top: 28, bottom: 24 })

          this.InfoCard('项目说明',
            '基于 scovis/TVBox 配置仓构建的 HarmonyOS 客户端。支持 TVBox 标准 JSON 配置与 JS 类（type3）蜘蛛源，内置 QuickJS 运行时，提供点播、聚合搜索与投屏能力。')

          this.InfoCard('免责声明',
            '本项目不存储任何流媒体内容，所有内容均来自互联网公开接口，仅供学习与技术研究，请勿用于商业用途。使用过程中请遵守当地法律法规。')
        }
        .padding({ left: 14, right: 14, bottom: 16 + this.safeBottom })
        .constraintSize({ minHeight: '100%' }) // 内容不足一屏时也占满，避免 Scroll 垂直居中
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
    // 入场动效（2026-10-18）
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
  }
}
