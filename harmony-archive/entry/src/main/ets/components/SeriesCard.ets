import { SeriesItem } from '../model/Models';
import { AggEngine } from '../common/AggEngine';
import { PosterImage } from './PosterImage';
import { Theme } from '../common/Theme';
import { KeyCode } from '@kit.InputKit';

/**
 * 系列卡：一张卡 = 一部剧（可能含多季）。
 *
 * 与 MovieCard 的区别：
 *   - 数据源是 SeriesItem（跨源聚合结果），不是单个 Movie
 *   - 左上角「共N季」（多季时）、右上角「N个源」（多源时）
 *   - 名称下方优先显示豆瓣评分，否则显示「源名 集数」摘要
 */
@Component
export struct SeriesCard {
  @Prop item: SeriesItem = new SeriesItem();
  @State focused: boolean = false; // TV/遥控器焦点态
  onSelect: (it: SeriesItem) => void = () => {
  };

  build() {
    Column() {
      // 角标层：用 Column + Row 的布局属性定位，不用 .align()
      //（.align() 是"元素自身内容的对齐"，不是"元素在 Stack 中的定位"——
      //  用它定位会让所有角标都落到 Stack 的 alignContent 上互相覆盖）
      Stack() {
        PosterImage({
          url: this.item.pic,
          radius: Theme.RADIUS,
          fallbackSize: 30,
          alts: this.altPics()
        })
          .width('100%')
          .height('100%')

        Column() {
          // 顶部一行：左「共N季」/ 右「N个源」
          Row() {
            if (this.item.seasons.length > 1) {
              Text(`共${this.item.seasons.length}季`)
                .fontSize(9)
                .fontColor('#FFFFFF')
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                .backgroundColor('#CC2F6BFF')
                .borderRadius(5)
            }
            Blank()
            if (this.item.sourceCount > 1) {
              Text(`${this.item.sourceCount}个源`)
                .fontSize(9)
                .fontColor('#FFFFFF')
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                .backgroundColor('#CCFF6A00')
                .borderRadius(5)
            }
          }
          .width('100%')

          Blank()

          // 底部一行：右「备注」
          Row() {
            Blank()
            if (this.item.remarks.length > 0) {
              Text(this.item.remarks)
                .fontSize(10)
                .fontColor('#FFFFFF')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                .backgroundColor('#CC000000')
                .borderRadius(5)
                .constraintSize({ maxWidth: '80%' })
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .padding(4)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .aspectRatio(0.72)

      Text(this.item.name)
        .fontSize(12)
        .fontColor($r('app.color.tv_text'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 6 })

      // 副标题**统一只放豆瓣评分**，不再显示各源名称。
      // 原因：源名依赖"备注里能否解析出集数"，导致同一区域有的卡有内容、有的没有，视觉很乱；
      // 源的数量已由右上角「N个源」角标表达，不必重复。
      // 无评分时用空格占位，保证所有卡片高度一致。
      Text(this.item.rating > 0 ? `豆瓣 ${this.item.rating.toFixed(1)}` : ' ')
        .fontSize(10)
        .fontColor($r('app.color.tv_primary'))
        .maxLines(1)
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_CARD })
    // TV/遥控器焦点链：可聚焦 + 焦点视觉（常驻 2px 描边、聚焦变主色）+ 确认键激活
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
        this.onSelect(this.item);
        return true;
      }
      return false;
    })
    .onClick(() => {
      this.onSelect(this.item);
    })
    // 无障碍：读屏朗读片名 + 季数 + 评分
    .accessibilityText(`${this.item.name}${this.item.seasons.length > 1 ? `，共${this.item.seasons.length}季` : ''}${this.item.rating > 0 ? `，豆瓣${this.item.rating.toFixed(1)}` : ''}`)
  }

  /**
   * 备选海报：同一部剧在其它源的海报地址。
   * 某个源的图床不可达时（实测有图床会「连接被重置」），换另一个源的图，避免整张卡空着。
   */
  altPics(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.item.seasons.length && out.length < 3; i++) {
      const se = this.item.seasons[i];
      for (let j = 0; j < se.movies.length && out.length < 3; j++) {
        const p = se.movies[j].pic;
        if (p.length > 0 && p !== this.item.pic && out.indexOf(p) < 0) {
          out.push(p);
        }
      }
    }
    return out;
  }
}
