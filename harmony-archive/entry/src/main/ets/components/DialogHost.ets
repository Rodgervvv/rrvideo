import { DialogAction, DialogCenter, DialogRequest } from '../common/DialogCenter';
import { Theme } from '../common/Theme';
import { Haptic } from '../common/Haptic';

/**
 * 全局对话框宿主（挂在 Index 顶层 Stack，位于 Navigation 之上）。
 *
 * 作用：把"需要用户决策"的弹窗统一成**屏幕居中卡片**，覆盖所有页面
 *      （播放页竖屏/横屏全屏、详情页、设置页、搜索页…），保证：
 *   - 横竖屏一致：居中布局不随方向变化，不需要两套尺寸；
 *   - 键盘弹起安全：卡片最大高度受限 + 可滚动，键盘不会把它顶出屏幕；
 *   - 不会误触下层：遮罩拦截一切触摸/手势（播放器单击显隐、横滑快进不会穿透）；
 *   - 退出即销毁：跟随 Index 生命周期，页面返回不会带走弹窗。
 *
 * 样式规范（与设置页行组件同源）：
 *   卡片圆角 16 / 底 tv_bg_card / 标题 17 粗 / 正文 13 弱色 /
 *   选项行高 ≥56 且带说明文字 / 主色 #FF6A00 / 危险色 #E5484D
 */
@Component
export struct DialogHost {
  @StorageLink('dlgOn') dlgOn: boolean = false;
  @StorageLink('dlgReq') dlgReq: DialogRequest = new DialogRequest();

  // 是否需要纵向选项列表（任一动作带说明文字时）
  private isList(): boolean {
    const acts = this.dlgReq.actions;
    for (let i = 0; i < acts.length; i++) {
      if (acts[i].desc.length > 0) {
        return true;
      }
    }
    return false;
  }

  private run(idx: number): void {
    const a = this.dlgReq.actions[idx];
    Haptic.light();
    DialogCenter.close();
    // 关闭动画走完再执行动作（点击后卡片先收，避免"点了没反应"的错觉）
    setTimeout(() => {
      a.onTap();
    }, 60);
  }

  private dismiss(): void {
    if (!this.dlgReq.dismissOnBlank) {
      return;
    }
    DialogCenter.close();
  }

  @Builder
  ActionRows() {
    Column({ space: 8 }) {
      ForEach(this.dlgReq.actions, (a: DialogAction, idx: number) => {
        Row({ space: 12 }) {
          Column({ space: 3 }) {
            Text((a as DialogAction).label)
              .fontSize(15)
              .fontColor((a as DialogAction).danger ? '#E5484D'
                : ((a as DialogAction).primary ? '#FF6A00' : $r('app.color.tv_text')))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if ((a as DialogAction).desc.length > 0) {
              Text((a as DialogAction).desc)
                .fontSize(11)
                .fontColor($r('app.color.tv_text_faint'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          if ((a as DialogAction).primary) {
            Text('推荐')
              .fontSize(10)
              .fontColor('#FF6A00')
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor('#1AFF6A00')
              .borderRadius(8)
          }
        }
        .width('100%')
        .constraintSize({ minHeight: 56 })
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        .borderRadius(Theme.RADIUS)
        .backgroundColor($r('app.color.tv_bg'))
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
        .onClick(() => {
          this.run(idx);
        })
      }, (a: DialogAction, idx: number) => `${idx}_${(a as DialogAction).label}`)
    }
    .width('100%')
  }

  /**
   * 实心按钮的文字色：**一律白色**。
   * ★坑：确定按钮同时是 primary（实心）与 danger（危险色），
   *   若文字色先判 danger 就会取到红色，与红色底同色 → 文字完全看不见（真机 2026-10-15 实测）。
   *   文字色只按"是否实心"判定，危险与否只影响底色。
   */
  private filledTextColor(): string {
    return '#FFFFFF';
  }

  @Builder
  ActionButtons() {
    Row({ space: 10 }) {
      ForEach(this.dlgReq.actions, (a: DialogAction, idx: number) => {
        Text((a as DialogAction).label)
          .fontSize(15)
          .fontColor((a as DialogAction).primary ? this.filledTextColor() : $r('app.color.tv_text_sub'))
          .textAlign(TextAlign.Center)
          .layoutWeight(1)
          .constraintSize({ minHeight: 44 })
          .padding({ left: 16, right: 16, top: 11, bottom: 11 })
          .borderRadius(Theme.RADIUS)
          .backgroundColor((a as DialogAction).primary
            ? ((a as DialogAction).danger ? '#E5484D' : '#FF6A00')
            : $r('app.color.tv_bg'))
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
          .onClick(() => {
            this.run(idx);
          })
      }, (a: DialogAction, idx: number) => `${idx}_${(a as DialogAction).label}`)
    }
    .width('100%')
  }

  build() {
    if (this.dlgOn) {
      Stack() {
        // 遮罩：拦截全部下层点击与手势（播放器手势不会穿透）
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(Theme.OVERLAY_DARK)
          .onClick(() => {
            this.dismiss();
          })

        // 居中卡片
        // ★宽度必须**显式**给出（百分比），不能只靠 constraintSize(maxWidth)：
        //   卡片是 Stack 的子节点，若自身宽度靠内容撑开，内层选项行的 width('100%')
        //   就会把百分比解析到 Stack 上（拿到全屏宽），这些行因变成"绝对尺寸"
        //   而不参与卡片高度计算 —— 表现为卡片背景/圆角只盖住标题+消息，
        //   选项行溢出到卡片外（真机 2026-10-15 实测）。
        Column({ space: 14 }) {
          if (this.dlgReq.title.length > 0) {
            Text(this.dlgReq.title)
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.tv_text'))
              .textAlign(TextAlign.Center)
              .width('100%')
          }
          if (this.dlgReq.message.length > 0) {
            Text(this.dlgReq.message)
              .fontSize(13)
              .fontColor($r('app.color.tv_text_sub'))
              .textAlign(TextAlign.Center)
              .lineHeight(19)
              .width('100%')
          }

          if (this.isList()) {
            this.ActionRows()
          } else {
            this.ActionButtons()
          }
        }
        .width('86%')
        .constraintSize({ maxWidth: this.dlgReq.maxWidth })
        .padding({ left: 18, right: 18, top: 20, bottom: 18 })
        .borderRadius(16)
        .backgroundColor($r('app.color.tv_bg_card'))
        .border({ width: 1, color: '#14FFFFFF' })
        .shadow({ radius: 32, color: '#80000000', offsetY: 8 })
        .transition(TransitionEffect.asymmetric(
          // 进：从 0.9 缩放 + 淡入（居中卡片，避免底部弹层那种"从下方升起"的割裂感）
          TransitionEffect.scale({ x: 0.9, y: 0.9 })
            .combine(TransitionEffect.OPACITY)
            .animation({ duration: 220, curve: Curve.EaseOut }),
          // 出：快速淡出
          TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseIn })
        ))
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Center)
    }
  }
}

export { DialogCenter };
