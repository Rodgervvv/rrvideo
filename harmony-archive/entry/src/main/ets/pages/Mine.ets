import { AppState, HistoryItem } from '../model/AppState';
import { DetailParams, Movie, MyListParams } from '../model/Models';
import { QuickStrip } from '../components/QuickStrip';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';
import { Theme } from '../common/Theme';
import { Toast } from '../common/Toast';
import { NavStack } from '../common/NavStack';
import { DialogCenter } from '../common/DialogCenter';

@Component
export struct Mine {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winHeight') winHeight: number = 720;
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State favCount: number = 0;
  @State pageIn: boolean = false; // 页面入场动效门控（aboutToAppear 后翻 true）
  @State historyCount: number = 0;
  @State favPreview: Movie[] = [];
  @State histPreview: Movie[] = [];
  @State favPcts: number[] = [];
  @State histPcts: number[] = [];
  @State histOn: boolean = true; // 观看历史开关（设置中可关，关闭后隐藏历史卡片）

  aboutToAppear(): void {
    // 页面入场动效（2026-10-18 视觉统一）：opacity 0 / 下移 16vp 挂载 → animateTo 归位（只播一次）
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN }, () => {
        this.pageIn = true;
      });
    }, 60);
  }

  // 由 NavDestination.onShown 调用：首次进入与从详情页返回（收藏可能已变更）都刷新计数与预览
  private onEnter(): void {
    this.histOn = AppState.historyEnabled();
    this.refreshCounts();
  }

  refreshCounts(): void {
    const favs = AppState.getFavorites();
    const hists = AppState.getHistory();
    this.favCount = favs.length;
    this.historyCount = hists.length;
    this.favPreview = Mine.topMovies(favs);
    this.histPreview = Mine.topMovies(hists);
    this.favPcts = Mine.topPcts(favs);
    this.histPcts = Mine.topPcts(hists);
  }

  private static topMovies(list: HistoryItem[]): Movie[] {
    const out: Movie[] = [];
    for (let i = 0; i < list.length && i < 4; i++) {
      out.push(list[i].movie);
    }
    return out;
  }

  // 预览条海报的观看进度（与 topMovies 对齐；无续播记录为 -1）
  private static topPcts(list: HistoryItem[]): number[] {
    const out: number[] = [];
    for (let i = 0; i < list.length && i < 4; i++) {
      const s = AppState.getLatestResume(list[i].movie.siteKey, list[i].movie.vodId);
      if (s !== null && s.durationMs > 0 && s.positionMs > 0) {
        out.push(Math.max(1, Math.min(99, Math.round(s.positionMs / s.durationMs * 100))));
      } else {
        out.push(-1);
      }
    }
    return out;
  }

  openMovie(m: Movie): void {
    const p = new DetailParams();
    p.siteKey = m.siteKey;
    p.vodId = m.vodId;
    p.movie = m;
    NavStack.push('Detail', p);
  }

  openList(mode: string): void {
    const p = new MyListParams();
    p.mode = mode;
    NavStack.push('MyList', p);
  }

  // 功能入口行（图标 + 标题 + 可选右侧说明 + 箭头）
  @Builder
  Row0(icon: Resource, title: string, value: string, onTap: () => void) {
    Row({ space: 12 }) {
      Image(icon)
        .width(20)
        .height(20)
        .fillColor($r('app.color.tv_primary'))
      Text(title)
        .fontSize(15)
        .fontColor($r('app.color.tv_text'))
        .layoutWeight(1)
      if (value.length > 0) {
        Text(value)
          .fontSize(12)
          .fontColor($r('app.color.tv_text_faint'))
      }
      Image($r('app.media.ic_chevron_down'))
        .width(14)
        .height(14)
        .rotate({ angle: -90 })
        .fillColor($r('app.color.tv_text_faint'))
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 15, bottom: 15 })
    .borderRadius(Theme.RADIUS)
    .backgroundColor($r('app.color.tv_bg_card'))
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
    .onClick(() => {
      onTap();
    })
  }

  // 收藏/历史卡片：标题行 + 前几个内容预览（可直达详情）
  // 注意：状态（计数/预览）必须在 Builder 内部直接读取 this.xxx——
  // 把状态变量按值传入 struct 内 @Builder 会导致参数在创建闭包外求值、永不刷新
  @Builder
  PreviewCard(icon: Resource, title: string, listMode: string) {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Image(icon)
          .width(20)
          .height(20)
          .fillColor($r('app.color.tv_primary'))
        Text(title)
          .fontSize(15)
          .fontColor($r('app.color.tv_text'))
          .layoutWeight(1)
        Text(listMode === 'fav' ? `${this.favCount} 部` : `${this.historyCount} 条`)
          .fontSize(12)
          .fontColor($r('app.color.tv_text_faint'))
        Image($r('app.media.ic_chevron_down'))
          .width(14)
          .height(14)
          .rotate({ angle: -90 })
          .fillColor($r('app.color.tv_text_faint'))
      }
      .width('100%')
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
      .onClick(() => {
        this.openList(listMode);
      })

      if ((listMode === 'fav' ? this.favPreview : this.histPreview).length > 0) {
        QuickStrip({
          items: listMode === 'fav' ? this.favPreview : this.histPreview,
          progressPcts: listMode === 'fav' ? this.favPcts : this.histPcts,
          onPick: (m: Movie) => {
            this.openMovie(m);
          }
        })
      }
    }
    .width('100%')
    .padding(14)
    .borderRadius(Theme.RADIUS)
    .backgroundColor($r('app.color.tv_bg_card'))
  }

  // 顶栏（返回 + 标题）：由 GlassHeader 承载，浮在内容之上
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

      Text('我的')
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
        // 内容从 y=0 起滚：首个 Blank 让出页头高度（随滚动滚走 → 内容可穿到毛玻璃下面）
        Scroll() {
          Column({ space: 12 }) {
            Blank().height(this.safeTop + 50 + GLASS_TAIL_VP)
            Column({ space: 12 }) {
          this.PreviewCard($r('app.media.ic_star_filled'), '我的收藏', 'fav')

          if (this.histOn) {
            this.PreviewCard($r('app.media.ic_refresh'), '观看历史', 'history')
          }
        }
        .width('100%')
        .padding({ left: 12, right: 12 })

        // 功能入口（关于已收拢至 设置 → 其他；危险操作在 设置 → 数据管理）
        Column({ space: 8 }) {
          this.Row0($r('app.media.ic_settings'), '设置', '', () => {
            NavStack.pushPage('Settings');
          })
        }
        .width('100%')
        .padding({ left: 12, right: 12 })

        Blank()

        Text('RR影视 · 仅供学习研究')
          .fontSize(10)
          .fontColor($r('app.color.tv_text_faint'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ bottom: 16 + this.safeBottom })
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' }) // 内容不足一屏时也占满，避免 Scroll 垂直居中把标题顶下去
      .alignItems(HorizontalAlign.Start)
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
