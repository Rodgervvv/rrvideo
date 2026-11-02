import { Movie } from '../model/Models';
import { Theme } from '../common/Theme';
import { PosterImage } from './PosterImage';

/**
 * 快捷预览条：横向展示前几个收藏/历史条目，点击直达详情。
 * 固定 4 个槽位（不足用空白占位）保证海报尺寸一致，不随条目数拉伸。
 */
@Component
export struct QuickStrip {
  // @Prop：父组件数据变化时（如清空/新增收藏后返回）驱动本组件重渲染
  @Prop items: Movie[] = [];
  @Prop progressPcts: number[] = []; // 与 items 对齐的观看进度（-1 不显示）
  onPick: (m: Movie) => void = () => {};

  @Builder
  Slot(idx: number) {
    if (idx < this.items.length) {
      Column() {
        Stack({ alignContent: Alignment.BottomEnd }) {
          PosterImage({
            url: this.items[idx].pic,
            radius: Theme.RADIUS_SM,
            fallbackSize: 24
          })
            .width('100%')
            .height(94)

          if (this.items[idx].remarks.trim().length > 0) {
            Text(this.items[idx].remarks.trim())
              .fontSize(9)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .padding({ left: 4, right: 4, top: 1, bottom: 1 })
              .backgroundColor(Theme.OVERLAY_DARK)
              .borderRadius(5)
              .margin(3)
          }
          if (this.progressPcts.length > idx && this.progressPcts[idx] >= 0) {
            // 观看进度条：贴海报底边
            Row() {
              Row()
                .width(`${this.progressPcts[idx]}%`)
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

        Text(this.items[idx].name)
          .fontSize(11)
          .fontColor($r('app.color.tv_text_sub'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 4 })
          .width('100%')
      }
      .layoutWeight(1)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_CARD })
      .onClick(() => {
        this.onPick(this.items[idx]);
      })
    } else {
      Column()
        .layoutWeight(1)
    }
  }

  build() {
    Row({ space: 8 }) {
      this.Slot(0)
      this.Slot(1)
      this.Slot(2)
      this.Slot(3)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}
