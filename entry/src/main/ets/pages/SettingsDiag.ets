import { Theme } from '../common/Theme';
import { NavStack } from '../common/NavStack';
import { GlassHeader } from '../components/GlassHeader';
import { glassBlurOptions, GLASS_RADIUS_VP, GLASS_TAIL_VP } from '../common/GlassBlur';
import { JsSpider } from '../spider/JsSpider';
import { DialogCenter } from '../common/DialogCenter';
import { AppState, ErrorRecord, ExitRecord } from '../model/AppState';
import { Toast } from '../common/Toast';
import pasteboard from '@ohos.pasteboard';

/**
 * 诊断工具（二级页，自 Settings → 其他 → 诊断工具 进入）
 * 目前提供 JS 引擎自检；后续新增诊断项也放这里，一级页保持干净。
 */
@Component
export struct SettingsDiag {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('winHeight') winHeight: number = 720;
  @State pageIn: boolean = false; // 入场动效门控
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State jsChecking: boolean = false;
  @State jsCheckLines: string[] = [];
  @State exitRecords: ExitRecord[] = [];
  @State errorRecords: ErrorRecord[] = [];

  /** JS 引擎自检：逐项验证原生 VM / HTTP 桥 / 内置库，结果直接列在卡片里 */
  async runJsSelfCheck(): Promise<void> {
    if (this.jsChecking) {
      return;
    }
    this.jsChecking = true;
    this.jsCheckLines = ['… 检测中（首次会写入内置库，稍等几秒）'];
    try {
      this.jsCheckLines = await JsSpider.selfTest();
    } catch (e) {
      this.jsCheckLines = [`✕ 自检异常：${(e as Error).message}`];
    } finally {
      this.jsChecking = false;
    }
  }

  /** 退出原因 → 中文标签（与 AbilityConstant.LastExitReason 对齐） */
  private reasonLabel(reason: number): string {
    switch (reason) {
      case 2: return '正常退出 / 被用户清理';
      case 3: return 'C++ 崩溃（CPP_CRASH）';
      case 4: return 'JS 异常（JS_ERROR）';
      case 5: return '应用卡死（APP_FREEZE）';
      case 6: return '性能管控（PERFORMANCE_CONTROL）';
      case 7: return '内存管控（RESOURCE_CONTROL）';
      case 8: return '升级退出（UPGRADE）';
      case 9: return '用户主动退出（USER_REQUEST）';
      case 10: return '信号终止（SIGNAL）';
      default: return '未知 / 无记录';
    }
  }

  private fmtTime(at: number): string {
    if (at <= 0) {
      return '--';
    }
    const d = new Date(at);
    const p = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
  }

  private loadDiagnostics(): void {
    this.exitRecords = AppState.readExitLog();
    this.errorRecords = AppState.readErrorLog();
  }

  private copyDiagnostics(): void {
    let text = 'RR影视 诊断信息\n';
    if (this.exitRecords.length > 0) {
      const r = this.exitRecords[0];
      text += `上次退出：${this.reasonLabel(r.reason)}（${r.reason}）\n`;
      text += `时间：${this.fmtTime(r.at)}\n`;
      text += `消息：${r.message.length > 0 ? r.message : '--'}\n`;
      if (r.rss > 0 || r.pss > 0) {
        text += `内存：RSS ${r.rss}KB / PSS ${r.pss}KB\n`;
      }
    } else {
      text += '上次退出：无记录\n';
    }
    if (this.errorRecords.length > 0) {
      text += `最近异常（${this.errorRecords.length} 条）：\n`;
      for (let i = 0; i < this.errorRecords.length && i < 5; i++) {
        text += `- ${this.fmtTime(this.errorRecords[i].at)} ${this.errorRecords[i].message}\n`;
      }
    }
    // 复用系统剪贴板：与 Player「复制链接」同一套能力，不引入新依赖
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        Toast.success('诊断信息已复制');
      }).catch((e: Error) => {
        Toast.error(`复制失败：${e.message}`);
      });
    } catch (e) {
      Toast.error(`复制失败：${(e as Error).message}`);
    }
  }

  aboutToAppear(): void {
    // 页面入场动效（2026-10-18 视觉统一）：opacity 0 / 下移 16vp 挂载 → animateTo 归位（只播一次）
    this.loadDiagnostics();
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

      Text('诊断')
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
            Column({ space: 10 }) {
              Text('上次退出 / 最近异常')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.tv_text'))
              if (this.exitRecords.length > 0) {
                Text(`上次退出：${this.reasonLabel(this.exitRecords[0].reason)}`)
                  .fontSize(13)
                  .fontColor($r('app.color.tv_text'))
                  .width('100%')
                Text(`时间：${this.fmtTime(this.exitRecords[0].at)}  原因码：${this.exitRecords[0].reason}`)
                  .fontSize(11)
                  .fontColor($r('app.color.tv_text_faint'))
                  .width('100%')
                if (this.exitRecords[0].message.length > 0) {
                  Text(`消息：${this.exitRecords[0].message}`)
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_faint'))
                    .width('100%')
                    .maxLines(3)
                }
                if (this.exitRecords[0].rss > 0 || this.exitRecords[0].pss > 0) {
                  Text(`内存：RSS ${this.exitRecords[0].rss}KB / PSS ${this.exitRecords[0].pss}KB`)
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_faint'))
                    .width('100%')
                }
              } else {
                Text('暂无退出记录（正常退出不会产生异常记录）。')
                  .fontSize(11)
                  .fontColor($r('app.color.tv_text_faint'))
                  .width('100%')
              }
              Text(this.errorRecords.length > 0
                ? `最近未捕获异常：${this.errorRecords.length} 条`
                : '最近未捕获异常：无')
                .fontSize(11)
                .fontColor($r('app.color.tv_text_faint'))
                .width('100%')
              if (this.errorRecords.length > 0) {
                ForEach(this.errorRecords.slice(0, 3), (r: ErrorRecord) => {
                  Text(`${this.fmtTime(r.at)}  ${r.message}`)
                    .fontSize(11)
                    .fontColor($r('app.color.tv_text_faint'))
                    .width('100%')
                    .maxLines(2)
                }, (r: ErrorRecord, idx: number) => `${idx}_${r.at}`)
              }
              Row({ space: 8 }) {
                Button('复制诊断信息')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(13)
                  .fontColor($r('app.color.tv_text'))
                  .backgroundColor($r('app.color.tv_bg'))
                  .borderRadius(Theme.RADIUS_SM)
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
                  .onClick(() => {
                    this.copyDiagnostics();
                  })
                Button('清空记录')
                  .height(38)
                  .fontSize(13)
                  .fontColor($r('app.color.tv_text_faint'))
                  .backgroundColor($r('app.color.tv_bg'))
                  .borderRadius(Theme.RADIUS_SM)
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
                  .onClick(() => {
                    AppState.clearDiagnostics();
                    this.loadDiagnostics();
                    Toast.info('诊断记录已清空');
                  })
              }
              .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(14)
            .backgroundColor($r('app.color.tv_bg_card'))
            .borderRadius(Theme.RADIUS)

            Column({ space: 10 }) {
              Text('JS 引擎')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.tv_text'))
              Text('用于运行 JS 类（type3）配置源：内置 QuickJS 运行时，可离线解析远程 JS 源。')
                .fontSize(11)
                .fontColor($r('app.color.tv_text_faint'))
                .width('100%')
              Button(this.jsChecking ? '检测中…' : '运行自检')
                .width('100%')
                .height(38)
                .fontSize(13)
                .fontColor($r('app.color.tv_text'))
                .backgroundColor($r('app.color.tv_bg'))
                .borderRadius(Theme.RADIUS_SM)
                .enabled(!this.jsChecking)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
                .onClick(() => {
                  this.runJsSelfCheck();
                })
              ForEach(this.jsCheckLines, (line: string) => {
                Text(line)
                  .fontSize(11)
                  .fontColor(line.startsWith('✓') ? $r('app.color.tv_text') : $r('app.color.tv_red'))
                  .width('100%')
              }, (line: string, idx: number) => `${idx}_${line}`)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(14)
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
  }
}
