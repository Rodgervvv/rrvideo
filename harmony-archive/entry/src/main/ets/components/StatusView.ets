import { Theme } from '../common/Theme';

@Component
export struct StatusView {
  icon: Resource = $r('app.media.ic_empty');
  title: string = '';
  detail: string = '';
  actionLabel: string = '';
  onAction: () => void = () => {};

  build() {
    Column({ space: 12 }) {
      Image(this.icon)
        .width(52)
        .height(52)
        .fillColor($r('app.color.tv_text_faint'))
      Text(this.title)
        .fontSize(16)
        .fontColor($r('app.color.tv_text'))
      if (this.detail.length > 0) {
        Text(this.detail)
          .fontSize(12)
          .fontColor($r('app.color.tv_text_sub'))
          .textAlign(TextAlign.Center)
          .padding({ left: 32, right: 32 })
      }
      if (this.actionLabel.length > 0) {
        Button(this.actionLabel)
          .backgroundColor($r('app.color.tv_primary'))
          .fontSize(14)
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .padding({ top: 80, bottom: 40 })
    .justifyContent(FlexAlign.Center)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.95, y: 0.95 }))
      .animation({ duration: 300, curve: Curve.Friction }))
  }
}
