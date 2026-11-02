import { Movie } from '../model/Models';
import { Theme } from '../common/Theme';
import { Logger } from '../common/Logger';
import { PosterImage } from './PosterImage';
import { KeyCode } from '@kit.InputKit';

// @Reusable：列表/网格滚动时复用组件实例与渲染节点（配合 LazyForEach 使用收益最大）
@Reusable
@Component
export struct MovieCard {
  // @Prop：复用组件时框架会用新数据刷新该成员（普通成员变量在复用时不会自动更新）
  @Prop movie: Movie = new Movie();
  @Prop appearDelay: number = -1; // 入场交错延迟（ms）；<0 表示无入场动画
  @Prop progressPct: number = -1; // 观看进度（0-100）；<0 表示不显示进度条
  @State focused: boolean = false; // TV/遥控器焦点态
  onSelect: (m: Movie) => void = () => {};

  /** 探针辅助：只保留海报地址尾部，便于在日志里比对"是不是同一张图" */
  private picTail(u: string): string {
    return u.length > 24 ? u.substring(u.length - 24) : u;
  }

  aboutToReuse(params: Record<string, Object>): void {
    // 兜底：显式回填复用参数，避免沿用上一项的残留（含点击回调闭包）
    const m = params['movie'];
    if (m !== undefined) {
      // ★探针（2026-10-17 **修正判读逻辑** —— 旧注释的结论是错的，勿照旧注释删代码）：
      //   日志形如 `reuse: 左 -> 右`，左 = 复用发生前本组件持有的 @Prop，右 = 框架传入的新数据。
      //   · 左右**相同** → 框架已把 @Prop 更新成新数据，下面这句回填是**无副作用的空操作**（无害）；
      //   · 左右**不同** → 框架在 aboutToReuse 之后才更新 @Prop，下面这句是**必要**的提前写入。
      //   ⇒ **两种时序下都不该删掉这句兜底。**
      //     旧注释把"相同"读成"回填把新数据覆盖回旧数据 → 卡片停在上一节目"，属非逻辑推论：
      //     params 携带的始终是**新**数据，不存在"回填成旧内容"的路径。
      //   ★真正要盯的是"名称与海报**自相矛盾**"（如名字相同但海报不同）——那才是数据侧问题，
      //     应查 LazyForEach/数据源同步点，而不是本回调。
      const cur = this.movie;
      const nx = m as Movie;
      Logger.info('MovieCard',
        `reuse: ${cur.name}|${this.picTail(cur.pic)} -> ${nx.name}|${this.picTail(nx.pic)}`);
      this.movie = nx;
    }
    const cb = params['onSelect'];
    if (cb !== undefined) {
      this.onSelect = cb as (m: Movie) => void;
    }
    this.focused = false;
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.BottomEnd }) {
        PosterImage({
          url: this.movie.pic,
          radius: Theme.RADIUS,
          fallbackSize: 40
        })
          .width('100%')
          .height(158)

        if (this.movie.remarks.trim().length > 0) {
          Text(this.movie.remarks.trim())
            .fontSize(10)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor('#CC000000')
            .borderRadius(6)
            .margin(4)
        }
        if (this.progressPct >= 0) {
          // 观看进度条：贴海报底边（收藏/历史列表用）
          Row() {
            Row()
              .width(`${this.progressPct}%`)
              .height('100%')
              .backgroundColor($r('app.color.tv_primary'))
          }
          .width('100%')
          .height(3)
          .borderRadius(1.5)
          .backgroundColor('#80000000')
          .clip(true)
        }
      }
      .width('100%')

      Text(this.movie.name)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })
        .height(36)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_CARD })
    .transition(this.appearDelay >= 0
      ? TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 16 }))
        .animation({ duration: 300, curve: Curve.Friction, delay: this.appearDelay })
      : TransitionEffect.IDENTITY)
    // TV/遥控器焦点链：可聚焦 + 焦点视觉（常驻 2px 描边、聚焦变主色，不引起布局跳动）+ 确认键激活
    .focusable(true)
    .onFocus(() => {
      this.focused = true;
    })
    .onBlur(() => {
      this.focused = false;
    })
    .border({ width: 2, color: this.focused ? $r('app.color.tv_primary') : Color.Transparent, radius: Theme.RADIUS })
    .scale({ x: this.focused ? 1.05 : 1, y: this.focused ? 1.05 : 1 })
    .animation({ duration: 150, curve: Curve.Friction })
    .onKeyEvent((e: KeyEvent) => {
      if (e.type === KeyType.Down
        && (e.keyCode === KeyCode.KEYCODE_ENTER
          || e.keyCode === KeyCode.KEYCODE_DPAD_CENTER
          || e.keyCode === KeyCode.KEYCODE_NUMPAD_ENTER)) {
        this.onSelect(this.movie);
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.onSelect(this.movie);
    })
    // 无障碍：读屏朗读片名 + 备注（收藏/历史卡还可带进度）
    .accessibilityText(this.movie.remarks.length > 0
      ? `${this.movie.name}，${this.movie.remarks}`
      : this.movie.name)
  }
}
