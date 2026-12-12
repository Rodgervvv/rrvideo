import { MiniHost } from '../common/MiniPlayerHost';
import { Theme } from '../common/Theme';
import { PosterImage } from './PosterImage';

function fmtMini(ms: number): string {
  const s = Math.floor(ms / 1000);
  const sec = s % 60;
  const m = Math.floor(s / 60) % 60;
  const h = Math.floor(s / 3600);
  const mm = m < 10 ? `0${m}` : `${m}`;
  const ss = sec < 10 ? `0${sec}` : `${sec}`;
  return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
}

/**
 * 应用内悬浮迷你播放条（全局，挂 Index 顶层 Stack 底部）。
 *
 * 布局：左侧实时画面（本机，接管 AVPlayer surface）/ 海报（投屏），中间标题与进度，
 * 右侧播放/暂停与关闭。点击条身（画面+文字区）恢复播放页。
 * 数据：显示与否由 AppStorage['miniOn'] 控制；进度/状态每 1s 从 MiniHost 轮询。
 */
@Component
export struct MiniPlayer {
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State title: string = '';
  @State sub: string = '';
  @State curMs: number = 0;
  @State durMs: number = 0;
  @State playing: boolean = false;
  @State casting: boolean = false;
  private xc: XComponentController = new XComponentController();
  private tickTimer: number = -1;

  aboutToAppear(): void {
    this.tick();
    this.tickTimer = setInterval(() => {
      this.tick();
    }, 1000);
  }

  aboutToDisappear(): void {
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
  }

  private tick(): void {
    const d = MiniHost.data;
    this.title = d.title;
    this.casting = MiniHost.isCasting();
    this.curMs = MiniHost.positionMs();
    this.durMs = MiniHost.durationMs();
    this.playing = MiniHost.nowPlaying();
    this.sub = this.casting
      ? (d.castDeviceName.length > 0 ? `正在投屏 · ${d.castDeviceName}` : '正在投屏')
      : `${fmtMini(this.curMs)} / ${fmtMini(this.durMs)}`;
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        // 左区（画面 + 文字）：点击恢复播放页
        Row({ space: 10 }) {
          Stack() {
            if (this.casting) {
              // 投屏悬浮：本机无画面，显示海报
              PosterImage({ url: MiniHost.data.poster, radius: Theme.RADIUS_SM, fallbackSize: 18 })
                .width('100%')
                .height('100%')
            } else {
              // 本机悬浮：实时画面（AVPlayer surface 已切换到小窗）
              XComponent({ id: 'mini_surface', type: 'surface', controller: this.xc })
                .onLoad(() => {
                  MiniHost.onMiniSurfaceReady(this.xc.getXComponentSurfaceId());
                })
                .width('100%')
                .height('100%')
                .backgroundColor(Color.Black)
            }
          }
          .width(96)
          .height(54)
          .clip(true)
          .borderRadius(Theme.RADIUS_SM)
          .backgroundColor($r('app.color.tv_bg'))

          Column({ space: 3 }) {
            Text(this.title.length > 0 ? this.title : '正在播放')
              .fontSize(13)
              .fontColor($r('app.color.tv_text'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(this.sub)
              .fontSize(10)
              .fontColor($r('app.color.tv_text_faint'))
              .maxLines(1)
              .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .layoutWeight(1)
        .onClick(() => {
          MiniHost.restore();
        })
        .accessibilityText('恢复播放页')

        // 播放/暂停（本机/投屏分派）
        Button() {
          Image(this.playing ? $r('app.media.ic_pause') : $r('app.media.ic_play'))
            .width(18)
            .height(18)
            .fillColor($r('app.color.tv_text'))
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .width(36)
        .height(36)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
        .accessibilityText(this.playing ? '暂停' : '播放')
        .onClick(() => {
          MiniHost.togglePlay();
        })

        // 关闭悬浮（停止播放并移除）
        Text('✕')
          .fontSize(16)
          .fontColor($r('app.color.tv_text_sub'))
          .padding(6)
          .onClick(() => {
            MiniHost.dispose();
          })
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 6, bottom: 6 })

      // 底部细进度条（投屏时同样显示电视进度）——改用原生 Progress（线性）
      Progress({ value: this.curMs, total: this.durMs > 0 ? this.durMs : 1, type: ProgressType.Linear })
        .width('100%')
        .color($r('app.color.tv_primary'))
        .backgroundColor('#26FFFFFF')
        .style({ strokeWidth: 1.5 })
    }
    .width('100%')
    .margin({ left: 8, right: 8, bottom: this.safeBottom + 8 })
    .borderRadius(Theme.RADIUS)
    .backgroundColor($r('app.color.tv_bg_card'))
    .border({ width: 1, color: '#1AFFFFFF' })
    .clip(true)
    .shadow({ radius: 16, color: '#66000000', offsetY: -2 })
    .onClick(() => {
      // 空白区吞掉点击，避免穿透到下方页面（子区各自的点击不受影响）
    })
    // 空白遮罩层是纯装饰（吞点击用），不参与读屏，避免朗读噪音
    .accessibilityLevel("no")
    // 与播放页之间的连续感（用户 2026-10-15 要求）：
    //   进：自底部上移 + 淡入 + 微缩放，读作"画面收进了这条横条"
    //   出：反向收起（被新视频挤占或用户关闭时）
    // ★surface（小窗画面）随本组件一起做变换，是转场观感的一部分，不要改成纯 UI 动画。
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.translate({ y: 80 })
        .combine(TransitionEffect.scale({ x: 0.92, y: 0.92 }))
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: 300, curve: Curve.EaseOut }),
      TransitionEffect.translate({ y: 50 })
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: 200, curve: Curve.EaseIn })
    ))
  }
}
