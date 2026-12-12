import { AppState } from '../model/AppState';
import { Site } from '../model/Models';
import { Theme } from '../common/Theme';
import { NavStack } from '../common/NavStack';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';
import { SettingRadioRow } from '../components/SettingRows';
import { DialogCenter } from '../common/DialogCenter';

/**
 * 聚合设置（二级页，自 Settings → 首页 → 聚合设置 进入）
 * 源范围 = 纵向选项列表（每项带说明 + 选中勾），白名单选项在选中后于下方展开勾选清单。
 * 规范同 components/SettingRows.ets：多选项一律列表化，不做横向胶囊。
 */
@Component
export struct SettingsAgg {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winHeight') winHeight: number = 720;
  @State pageIn: boolean = false; // 入场动效门控
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State aggScope: string = 'active';
  @State aggWhitelist: string[] = [];

  // NavDestination.onShown：进入/返回本页都会触发，保证与一级页数据一致
  private onEnter(): void {
    this.aggScope = AppState.aggregateScope();
    this.aggWhitelist = AppState.aggregateWhitelist();
  }

  private setScope(mode: string): void {
    if (this.aggScope === mode) {
      return;
    }
    this.aggScope = mode;
    AppState.setAggregateScope(mode);
  }

  /** 可参与聚合的源（本端跑不了的 csp_* 源不列出） */
  sourceOptions(): Site[] {
    const out: Site[] = [];
    const all = AppState.sites;
    for (let i = 0; i < all.length; i++) {
      if (all[i].runnable) {
        out.push(all[i]);
      }
    }
    return out;
  }

  toggleWhitelist(key: string, on: boolean): void {
    const list: string[] = [];
    for (let i = 0; i < this.aggWhitelist.length; i++) {
      if (this.aggWhitelist[i] !== key) {
        list.push(this.aggWhitelist[i]);
      }
    }
    if (on) {
      list.push(key);
    }
    this.aggWhitelist = list;
    AppState.setAggregateWhitelist(list);
  }

  aboutToAppear(): void {
    // 页面入场动效（2026-10-18 视觉统一）：opacity 0 / 下移 16vp 挂载 → animateTo 归位（只播一次）
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN }, () => {
        this.pageIn = true;
      });
    }, 60);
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

      Text('聚合设置')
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
        Scroll() {
          Column({ space: 10 }) {
            // 页头占位（随滚动滚走 → 内容可穿到毛玻璃下面）
            Blank().height(this.safeTop + 50 + GLASS_TAIL_VP)
            Column() {
              SettingRadioRow({
                title: '全部源',
                desc: '全部可用源参与聚合，结果最全、首屏最慢',
                checked: this.aggScope === 'all',
                onTap: () => {
                  this.setScope('all');
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              SettingRadioRow({
                title: '仅未置底',
                desc: '排除探测失败被置底的源（推荐）',
                checked: this.aggScope === 'active',
                onTap: () => {
                  this.setScope('active');
                }
              })
              Divider()
                .color($r('app.color.tv_divider'))
                .margin({ left: 46 })
              SettingRadioRow({
                title: '手动白名单',
                desc: '仅勾选的源参与聚合',
                checked: this.aggScope === 'whitelist',
                onTap: () => {
                  this.setScope('whitelist');
                }
              })

              if (this.aggScope === 'whitelist') {
                Divider()
                  .color($r('app.color.tv_divider'))
                  .margin({ left: 46 })

                Column({ space: 2 }) {
                  Text('勾选参与聚合的源')
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_faint'))
                    .width('100%')
                    .padding({ top: 2, bottom: 2 })

                  if (this.aggWhitelist.length === 0) {
                    Text('未选择任何源：将自动按「仅未置底」聚合，不会出现空首页')
                      .fontSize(11)
                      .fontColor($r('app.color.tv_text_faint'))
                      .width('100%')
                      .padding({ top: 4, bottom: 4 })
                  }
                  Scroll() {
                    Column({ space: 2 }) {
                      ForEach(this.sourceOptions(), (s: Site) => {
                        Row({ space: 10 }) {
                          Text(s.name)
                            .fontSize(13)
                            .fontColor($r('app.color.tv_text'))
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .layoutWeight(1)
                          Toggle({ type: ToggleType.Checkbox, isOn: this.aggWhitelist.indexOf(s.key) >= 0 })
                            .selectedColor($r('app.color.tv_primary'))
                            .onChange((on: boolean) => {
                              this.toggleWhitelist(s.key, on);
                            })
                        }
                        .width('100%')
                        .padding({ top: 4, bottom: 4 })
                      }, (s: Site) => s.key)
                    }
                    .width('100%')
                  }
                  .constraintSize({ maxHeight: 240 })
                  .scrollBar(BarState.Off)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
                .padding({ left: 14, right: 14, top: 8, bottom: 12 })
              }
            }
            .width('100%')
            .padding({ top: 6, bottom: 6 })
            .backgroundColor($r('app.color.tv_bg_card'))
            .borderRadius(Theme.RADIUS)
          }
          .padding({ left: 14, right: 14, top: 2, bottom: 10 })
          .constraintSize({ minHeight: '100%' })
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
