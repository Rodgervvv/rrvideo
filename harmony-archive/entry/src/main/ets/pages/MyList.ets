import { AppState, HistoryItem } from '../model/AppState';
import { DetailParams, Movie, MyListParams, ResumeSpot } from '../model/Models';
import { ArrayDataSource } from '../common/ArrayDataSource';
import { MovieCard } from '../components/MovieCard';
import { Haptic } from '../common/Haptic';
import { Theme } from '../common/Theme';
import { Toast } from '../common/Toast';
import { Safe } from '../common/Safe';
import { NavStack } from '../common/NavStack';
import { DialogCenter } from '../common/DialogCenter';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';

// 收藏 / 观看历史 列表页：分段切换 + 网格 + 清空
@Component
export struct MyList {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;
  @StorageProp('winWidth') winWidth: number = 360;
  @StorageProp('winHeight') winHeight: number = 720;
  @State mode: string = 'history';
  @State pageIn: boolean = false; // 页面入场动效门控（aboutToAppear 后翻 true）
  @State items: HistoryItem[] = [];
  private ds: ArrayDataSource<HistoryItem> = new ArrayDataSource<HistoryItem>(); // LazyForEach 数据源

  aboutToAppear(): void {
    // 页面入场动效（2026-10-18 视觉统一）：先以 opacity 0 / 下移 16vp 挂载，
    // 再用 animateTo **只对这一次状态翻转**做动画（不污染后续列表增删的过渡）。
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN }, () => {
        this.pageIn = true;
      });
    }, 60);
  }

  // 由 NavDestination.onReady 调用：接住上一个页面传入的参数
  private applyParams(p: MyListParams | undefined): void {
    if (p !== undefined && p !== null) {
      const m = Safe.str(p.mode);
      if (m === 'fav' || m === 'history') {
        this.mode = m;
      }
    }
    if (this.mode === 'history' && !AppState.historyEnabled()) {
      this.mode = 'fav'; // 历史已关闭：防御性回退到收藏
    }
  }

  // 由 NavDestination.onShown 调用：首次进入与从详情页返回（收藏可能已变更）都在这里加载
  private onEnter(): void {
    this.reload();
  }

  // 响应式列数：随窗口宽度（vp）自适应
  private gridColumnCount(): number {
    const w = this.winWidth;
    if (w >= 1000) {
      return 6;
    }
    if (w >= 720) {
      return 4;
    }
    return 3;
  }

  private gridColumns(): string {
    const w = this.winWidth;
    if (w >= 1000) {
      return '1fr 1fr 1fr 1fr 1fr 1fr';
    }
    if (w >= 720) {
      return '1fr 1fr 1fr 1fr';
    }
    return '1fr 1fr 1fr';
  }

  reload(): void {
    const list = this.mode === 'fav' ? AppState.getFavorites() : AppState.getHistory();
    this.items = list;
    this.ds.replaceAll(list);
  }

  // 长按删除单条（收藏/历史通用，确认后执行）
  // 走统一对话框中心（全 App 弹窗唯一入口，见 common/DialogCenter.ets）
  private confirmRemove(it: HistoryItem): void {
    const isFav = this.mode === 'fav';
    DialogCenter.confirm('删除条目',
      `将删除「${it.movie.name}」的${isFav ? '收藏' : '观看记录'}？`,
      (): void => {
        Haptic.medium();
        if (isFav) {
          AppState.removeFavoriteItem(it.movie.siteKey, it.movie.vodId);
        } else {
          AppState.removeHistoryItem(it.movie.siteKey, it.movie.vodId);
        }
        this.reload();
        Toast.success('已删除');
      }, '删除');
  }

  // —— 播放进度标注：取该影片最近一次续播记录（跨集），算百分比与集数 ——
  private spotOf(it: HistoryItem): ResumeSpot | null {
    return AppState.getLatestResume(it.movie.siteKey, it.movie.vodId);
  }

  private pctOf(it: HistoryItem): number {
    const s = this.spotOf(it);
    if (s === null || s.durationMs <= 0 || s.positionMs <= 0) {
      return -1;
    }
    return Math.max(1, Math.min(99, Math.round(s.positionMs / s.durationMs * 100)));
  }


  title(): string {
    return this.mode === 'fav' ? '我的收藏' : '观看历史';
  }

  clearCurrent(): void {
    DialogCenter.confirm(this.mode === 'fav' ? '清空收藏' : '清空观看历史',
      `确定清空当前配置源的${this.mode === 'fav' ? '收藏内容' : '观看记录'}吗？`,
      (): void => {
        if (this.mode === 'fav') {
          AppState.clearFavorites();
        } else {
          AppState.clearHistory();
        }
        this.reload();
      }, '清空');
  }

  openMovie(m: Movie): void {
    const p = new DetailParams();
    p.siteKey = m.siteKey;
    p.vodId = m.vodId;
    p.movie = m;
    NavStack.push('Detail', p);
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

        Text(this.title())
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.tv_text'))

        if (this.items.length > 0) {
          Text(this.mode === 'fav' ? `${this.items.length} 部` : `${this.items.length} 条`)
            .fontSize(12)
            .fontColor($r('app.color.tv_text_faint'))
        }

        Blank()

        if (this.items.length > 0) {
          Button() {
            Image($r('app.media.ic_delete'))
              .width(18)
              .height(18)
              .fillColor($r('app.color.tv_text_sub'))
          }
          .type(ButtonType.Circle)
          .backgroundColor(Color.Transparent)
          .width(38)
          .height(38)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
          .onClick(() => {
            this.clearCurrent();
          })
        }
      }
      .width('100%')
      .height(46)
      .padding({ left: 10, right: 12 })
  }

  build() {
    NavDestination() {
    Stack({ alignContent: Alignment.Top }) {

      if (this.items.length === 0) {
        Column({ space: 12 }) {
          Image($r('app.media.ic_empty'))
            .width(44)
            .height(44)
            .fillColor($r('app.color.tv_text_faint'))
          Text(this.mode === 'fav' ? '还没有收藏内容' : '还没有观看记录')
            .fontSize(14)
            .fontColor($r('app.color.tv_text_sub'))
          Text(this.mode === 'fav' ? '在影片详情页点击星标即可收藏' : '播放过的影片会出现在这里')
            .fontSize(12)
            .fontColor($r('app.color.tv_text_faint'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: this.safeTop + 46 + GLASS_TAIL_VP, bottom: 80 })
      } else {
        Grid() {
          // 页头占位（随滚动滚走 → 卡片可穿到毛玻璃下面）
          GridItem() {
            Row().width('100%').height(this.safeTop + 46 + GLASS_TAIL_VP - 12)
          }
          .columnStart(0)
          .columnEnd(this.gridColumnCount() - 1)

          LazyForEach(this.ds, (it: HistoryItem, idx: number) => {
            GridItem() {
              Column({ space: 4 }) {
                MovieCard({
                  movie: it.movie,
                  appearDelay: Math.min(idx, 12) * 30,
                  progressPct: this.pctOf(it),
                  onSelect: (mv: Movie) => {
                    this.openMovie(mv);
                  }
                })

                if (this.mode === 'fav' && it.rating > 0) {
                  Text(`豆瓣 ${it.rating.toFixed(1)}`)
                    .fontSize(10)
                    .fontColor($r('app.color.tv_primary'))
                }
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
            }
          }, (it: HistoryItem) => `${it.movie.siteKey}_${it.movie.vodId}_${it.time}`)
        }
        .columnsTemplate(this.gridColumns())
        .columnsGap(10)
        .rowsGap(12)
        .cachedCount(8)
        .padding({ left: 14, right: 14, bottom: 12 + this.safeBottom })
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        // ★页头变半径模糊（本页页头高 46，不是 50）
        .linearGradientBlur(
          vp2px(GLASS_RADIUS_VP),
          glassBlurOptions(this.safeTop + 46 + GLASS_TAIL_VP, this.winHeight)
        )
      }

      GlassHeader({ bandH: 46 + GLASS_TAIL_VP }) {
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
    .onReady((ctx: NavDestinationContext) => {
      this.applyParams(ctx.pathInfo.param as MyListParams);
    })
    .onShown(() => {
      this.onEnter();
    })
  }
}
