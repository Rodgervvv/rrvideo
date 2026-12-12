/**
 * 页头玻璃（全站统一，2026-11-05 定稿）。
 *
 * ★这里**不再有任何模糊**：页头的「变半径模糊」由**页面自己的滚动容器**承担
 *   （在 Grid / Scroll 上加 `.linearGradientBlur(vp2px(GLASS_RADIUS_VP), glassBlurOptions(bandH, winHeight))`）。
 *   原因：鸿蒙 API 26 没有「半径随位置变化」的背板模糊，`backdropBlur` 是均匀的、只能靠
 *   叠层近似（会分层）；而 `linearGradientBlur` 是**内容模糊**，作用在真正绘制像素的滚动节点上
 *   就是真·半径渐变。详见 `common/GlassBlur.ets` 顶部注释。
 *
 * 本组件只负责两件事：
 *   ① 底色：顶部 `tv_head_glass` → 页头底边渐透为 0（与滚动内容侧的模糊同步归零）
 *   ② 承载标题栏内容
 *
 * ★用法（页面侧）：
 *   Stack({ alignContent: Alignment.Top }) {
 *     <可滚动内容，从 y=0 开始，首个元素放占位：Blank().height(safeTop + bandH)>
 *     GlassHeader({ bandH: 50 }) { this.TitleBar() }
 *   }
 *   —— 标题栏必须从流内挪出来、内容从它下面滚过，玻璃才有东西可透。
 */
@Component
export struct GlassHeader {
  @StorageProp('safeTop') safeTop: number = 0;
  /** 标题栏自身高度（不含状态栏避让） */
  @Prop bandH: number = 50;
  @BuilderParam content: () => void;

  private totalH(): number {
    return this.safeTop + this.bandH;
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // ① 底色：顶部 `tv_head_glass` → 页头底边渐透为 0
      //   ★只留两个 stop（单条线性渐变）。以前在 0.45 处还有一个同色 stop，前 45% 完全平坦、
      //     到 0.45 才突然开始下降 —— `linearGradient` 相邻 stop 只做线性插值，那道斜率断点
      //     与模糊曲线（同样在 45% 由"恒定"切"下降"）重合，真机上看成一条横穿标题栏的硬线。
      //     现在整条曲线只有一个恒定斜率，没有任何内部折角。
      Column()
        .width('100%')
        .height(this.totalH())
        .linearGradient({
          angle: 180, // 180 = 自上而下（stop0 在顶部）
          colors: [
            [$r('app.color.tv_head_glass'), 0.0],
            [$r('app.color.tv_bg_alpha0'), 1.0]
          ]
        })
        .hitTestBehavior(HitTestMode.None)

      // ② 标题栏内容
      Column() {
        this.content()
      }
      .width('100%')
      .height(this.totalH())
      .padding({ top: this.safeTop })
    }
    .width('100%')
    .height(this.totalH())
  }
}
