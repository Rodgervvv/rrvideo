import { router } from '@kit.ArkUI';
import { bundleManager } from '@kit.AbilityKit';
import { AppState } from '../model/AppState';

const HOLD_MS: number = 1800;    // 开屏兜底停留（数据迟迟未就绪时）
const EARLY_EXIT_MS: number = 1200; // 配置就绪最早离场时刻（入场动效落定后）
const FADE_MS: number = 320;  // 整页淡出时长，与跳转延时保持一致

/**
 * 开屏页：首帧与系统启动窗完全一致（同底色 + 同图形标居中），
 * 衔接无跳变，再依次展开品牌动效，结束后淡出进入主页。
 */
@Entry
@Component
struct Splash {
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State logoUp: boolean = false;   // logo 上浮 + 光晕显现
  @State titleIn: boolean = false;  // 品牌字渐显
  @State footIn: boolean = false;   // 底部加载指示渐显
  @State leaving: boolean = false;  // 整页淡出
  @State dotTick: number = 0;       // 加载点波动相位
  @State version: string = '';
  private timeouts: number[] = [];
  private pollTimer: number = -1;
  private startAt: number = Date.now();
  private dotTimer: number = -1;

  aboutToAppear(): void {
    // 异步取版本号（2026-10-18 冷启动优化）：原先 getBundleInfoForSelfSync 是首帧前的一次同步 IPC，
    // 现在先渲染空版本号，取到后 @State 再刷新；取不到就保持空串，不影响开屏。
    bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
      .then((info: bundleManager.BundleInfo) => {
        this.version = info.versionName;
      })
      .catch(() => {
      });
    // 首帧与系统启动窗同构（大图标居中），随即"落地"：3.0→1.0 缩放 + 光晕浮现，
    // 把启动窗→页面的尺寸跳变变成连贯镜头。首帧只静止一拍（40ms）。
    this.timeouts.push(setTimeout(() => {
      this.logoUp = true;
    }, 40));
    this.timeouts.push(setTimeout(() => {
      this.titleIn = true;
    }, 380));
    this.timeouts.push(setTimeout(() => {
      this.footIn = true;
    }, 580));
    this.dotTimer = setInterval(() => {
      this.dotTick++;
    }, 130);
    this.timeouts.push(setTimeout(() => this.leave(), HOLD_MS));
    // 数据就绪提前离场：配置加载完成（首页自会展示骨架）即衔接；
    // 最迟 HOLD_MS 兜底离场。leave 幂等，与固定离场路径互不冲突
    this.pollTimer = setInterval(() => {
      if (Date.now() - this.startAt >= EARLY_EXIT_MS && AppState.sites.length > 0) {
        clearInterval(this.pollTimer);
        this.pollTimer = -1;
        this.leave();
      }
    }, 100);
  }

  aboutToDisappear(): void {
    this.timeouts.forEach((t: number) => clearTimeout(t));
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.dotTimer !== -1) {
      clearInterval(this.dotTimer);
    }
  }

  private leave(): void {
    if (this.leaving) {
      return;
    }
    this.leaving = true;
    setTimeout(() => {
      router.replaceUrl({ url: 'pages/Index' });
    }, FADE_MS);
  }

  private dotWave(idx: number): number {
    const angle: number = (this.dotTick % 12) / 12 * 2 * Math.PI - idx * 2 * Math.PI / 3;
    return 0.5 + 0.5 * Math.sin(angle);
  }

  // 底部三点加载指示：橙色圆点按 120° 相位波动
  @Builder
  Dot(idx: number) {
    Circle()
      .width(7)
      .height(7)
      .fill($r('app.color.tv_primary'))
      .opacity(0.3 + 0.7 * this.dotWave(idx))
      .scale({ x: 0.85 + 0.35 * this.dotWave(idx), y: 0.85 + 0.35 * this.dotWave(idx) })
      .animation({ duration: 130, curve: Curve.Linear })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 中央品牌层：双层同心圆光晕 + 主图形标（整体上浮）
      Stack({ alignContent: Alignment.Center }) {
        // 外圈光晕：径向渐变（模糊贴图会硬裁切出方形接缝，阴影会被渲染成矩形底板，均不可用）
        Stack()
          .width(240)
          .height(240)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 120,
            colors: [['#4DFF8A3C', 0], ['#00FF8A3C', 1]]
          })
          .opacity(this.logoUp ? 1 : 0)
          .scale({ x: this.logoUp ? 1.0 : 0.7, y: this.logoUp ? 1.0 : 0.7 })
          .animation({ duration: 750, curve: Curve.EaseOut })
        // 内圈暖核：紧贴图形标的亮晕，与外圈构成同心圆
        Stack()
          .width(150)
          .height(150)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 75,
            colors: [['#80FF8A3C', 0], ['#00FF8A3C', 1]]
          })
          .opacity(this.logoUp ? 1 : 0)
          .scale({ x: this.logoUp ? 1.0 : 0.7, y: this.logoUp ? 1.0 : 0.7 })
          .animation({ duration: 750, curve: Curve.EaseOut })
        Image($r('app.media.startIcon'))
          .width(96)
          .height(96)
          .syncLoad(true)
      }
      .translate({ y: this.logoUp ? -46 : 0 })
      .scale({ x: this.logoUp ? 1.0 : 3.0, y: this.logoUp ? 1.0 : 3.0 })
      .animation({ duration: 560, curve: Curve.Friction })
      .width('100%')
      .height('100%')

      // 品牌字层（独立于上浮的 logo，offset 以屏幕中心为基准）
      Stack({ alignContent: Alignment.Center }) {
        Column() {
          Text('RR影视')
            .fontSize(40)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.tv_text'))
            .letterSpacing(2)
          Text('影音聚合')
            .fontSize(14)
            .fontColor($r('app.color.tv_text_sub'))
            .letterSpacing(5)
            .margin({ top: 14 })
        }
        .alignItems(HorizontalAlign.Center)
        .opacity(this.titleIn ? 1 : 0)
        .translate({ y: this.titleIn ? 0 : 18 })
        .offset({ y: 86 })
        .animation({ duration: 560, curve: Curve.Friction })
      }
      .width('100%')
      .height('100%')

      // 底部：加载点 + 版本号
      Column() {
        Row({ space: 9 }) {
          this.Dot(0)
          this.Dot(1)
          this.Dot(2)
        }
        .alignItems(VerticalAlign.Center)
        .justifyContent(FlexAlign.Center)

        Text(this.version !== '' ? `V${this.version}` : '')
          .fontSize(12)
          .fontColor($r('app.color.tv_text_faint'))
          .letterSpacing(1)
          .margin({ top: 18 })
      }
      .alignItems(HorizontalAlign.Center)
      .justifyContent(FlexAlign.Center)
      .opacity(this.footIn ? 1 : 0)
      .animation({ duration: 500, curve: Curve.EaseOut })
      .margin({ bottom: this.safeBottom / 2 + 44 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.tv_bg'))
    .opacity(this.leaving ? 0 : 1)
    .scale({ x: this.leaving ? 0.98 : 1.0, y: this.leaving ? 0.98 : 1.0 })
    .animation({ duration: FADE_MS, curve: Curve.EaseIn })
  }
}
