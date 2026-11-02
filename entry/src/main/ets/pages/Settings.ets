import { promptAction } from '@kit.ArkUI';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { common } from '@kit.AbilityKit';
import { AppState, ConfigEntry } from '../model/AppState';
import { EmbyApi } from '../api/EmbyApi';
import { RepoEntry } from '../model/Models';
import { Theme } from '../common/Theme';
import { Logger } from '../common/Logger';
import { Toast } from '../common/Toast';
import { NavStack } from '../common/NavStack';
import { DialogCenter } from '../common/DialogCenter';
import { SettingNavRow, SettingSwitchRow, SettingActionRow } from '../components/SettingRows';
import { ProxyConf } from '../api/Http';

const TAG: string = 'Settings';

/**
 * 设置页（一级）结构 —— 2026-10-15 规范化改版：
 *
 *   内容源      配置源管理（卡片）
 *   播放与投屏  自动连播 / 自动续播 / 自动跳过广告 / 投屏兼容模式
 *   首页        聚合首页 / 聚合设置 ›（源范围 + 白名单，二级页）
 *   外观与显示  外观 ›（二级页选项列表）/ 简介与标题翻译
 *   记录与数据  观看历史 / 数据管理 ›（清空与重置，二级页）
 *   其他        诊断工具 ›（JS 引擎自检）/ 关于 RR影视 ›
 *
 * 交互规范（四种形态，统一实现在 components/SettingRows.ets，勿私自定义）：
 *   布尔 → 开关行；多项选择 → 入口行 › 二级页纵向选项列表（每项带说明文字）；
 *   进入二级页 → 入口行（带当前值）；执行动作 → 动作行。
 * 不常用的设置（源范围/数据管理/诊断）收进二级页，一级页只留高频项。
 */

// 内置仓选择对话框（多仓下钻复用）
@CustomDialog
struct RepoDialog {
  controller?: CustomDialogController;
  @Link repoList: RepoEntry[];
  onPick: (e: RepoEntry) => void = () => {};

  build() {
    Column({ space: 10 }) {
      Text('选择仓库')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
        .width('100%')
      Text('内置精选源（合并源 / R18），一键添加后自动启用')
        .fontSize(10)
        .fontColor($r('app.color.tv_text_faint'))
        .width('100%')

      List({ space: 4 }) {
        ForEach(this.repoList, (e: RepoEntry) => {
          ListItem() {
            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text(e.name)
                  .fontSize(14)
                  .fontColor($r('app.color.tv_text'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(e.url)
                  .fontSize(10)
                  .fontColor($r('app.color.tv_text_faint'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Image($r('app.media.ic_chevron_down'))
                .width(14)
                .height(14)
                .rotate({ angle: -90 })
                .fillColor($r('app.color.tv_text_faint'))
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .borderRadius(Theme.RADIUS_SM)
            .backgroundColor($r('app.color.tv_bg'))
            .accessibilityText('选择配置源')
            .onClick(() => {
              this.controller?.close();
              this.onPick(e);
            })
          }
        }, (e: RepoEntry) => e.url)
      }
      .constraintSize({ maxHeight: 400 })
      .scrollBar(BarState.Auto)
    }
    .padding(20)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }
}

// 添加/编辑配置源对话框
@CustomDialog
struct ConfigDialog {
  controller?: CustomDialogController;
  @Link entryName: string;
  @Link entryUrl: string;
  @Link editMode: boolean;
  onCancel: () => void = () => {};
  onConfirm: (name: string, url: string) => void = () => {};

  build() {
    Column({ space: 14 }) {
      Text(this.editMode ? '编辑配置源' : '添加配置源')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
        .width('100%')

      TextInput({ placeholder: '名称（选填，默认取域名）', text: this.entryName })
        .height(42)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .placeholderColor($r('app.color.tv_text_faint'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .onChange((v: string) => {
          this.entryName = v;
        })

      TextInput({ placeholder: '配置地址，如 https://xxx/config.json', text: this.entryUrl })
        .height(42)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .placeholderColor($r('app.color.tv_text_faint'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .onChange((v: string) => {
          this.entryUrl = v;
        })

      Text('支持 TVBox 标准 JSON 配置地址；内置源请通过「从内置源添加」选择')
        .fontSize(10)
        .fontColor($r('app.color.tv_text_faint'))
        .width('100%')

      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor($r('app.color.tv_text'))
          .backgroundColor($r('app.color.tv_bg'))
          .borderRadius(Theme.RADIUS_SM)
          .onClick(() => {
            this.controller?.close();
            this.onCancel();
          })
        Button('保存')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .backgroundColor($r('app.color.tv_primary'))
          .borderRadius(Theme.RADIUS_SM)
          .onClick(() => {
            if (this.entryUrl.trim().length === 0) {
              return;
            }
            this.onConfirm(this.entryName, this.entryUrl);
            this.controller?.close();
          })
      }
      .width('100%')
    }
    .padding(20)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }
}

/**
 * §3.2 全局网络代理：抓包（Charles/Fiddler）与内网调试场景。
 * 开关 + 主机/端口/认证；保存即生效（Http.setProxy），全部请求走该代理。
 * ★认证为可选项（SDK HttpProxy 原生支持 username/password，API 12+）。
 */
@CustomDialog
struct ProxyDialog {
  controller?: CustomDialogController;
  @Link proxyOn: boolean;
  @Link proxyHost: string;
  @Link proxyPort: string;
  @Link proxyUser: string;
  @Link proxyPass: string;
  onConfirm: (on: boolean, host: string, port: string, user: string, pass: string) => void = () => {};

  build() {
    Column({ space: 14 }) {
      Text('全局网络代理')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
        .width('100%')

      SettingSwitchRow({
        icon: $r('app.media.ic_settings'),
        title: '启用代理',
        sub: '开启后全部网络请求经代理发出',
        on: this.proxyOn,
        onToggle: (v: boolean) => {
          this.proxyOn = v;
        }
      })

      TextInput({ placeholder: '主机，如 192.168.1.10', text: this.proxyHost })
        .height(42)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .placeholderColor($r('app.color.tv_text_faint'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .onChange((v: string) => {
          this.proxyHost = v;
        })

      TextInput({ placeholder: '端口，如 8888', text: this.proxyPort })
        .height(42)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .placeholderColor($r('app.color.tv_text_faint'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .onChange((v: string) => {
          this.proxyPort = v;
        })

      TextInput({ placeholder: '认证用户名（选填）', text: this.proxyUser })
        .height(42)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .placeholderColor($r('app.color.tv_text_faint'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .onChange((v: string) => {
          this.proxyUser = v;
        })

      TextInput({ placeholder: '认证密码（选填）', text: this.proxyPass })
        .height(42)
        .fontSize(13)
        .fontColor($r('app.color.tv_text'))
        .placeholderColor($r('app.color.tv_text_faint'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .type(InputType.Password)
        .onChange((v: string) => {
          this.proxyPass = v;
        })

      Text('抓包/内网调试用；日常使用请保持关闭，否则断网时无法加载任何内容')
        .fontSize(10)
        .fontColor($r('app.color.tv_text_faint'))
        .width('100%')

      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor($r('app.color.tv_text'))
          .backgroundColor($r('app.color.tv_bg'))
          .borderRadius(Theme.RADIUS_SM)
          .onClick(() => {
            this.controller?.close();
          })
        Button('保存')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .backgroundColor($r('app.color.tv_primary'))
          .borderRadius(Theme.RADIUS_SM)
          .onClick(() => {
            const p = parseInt(this.proxyPort, 10);
            if (this.proxyOn && (this.proxyHost.trim().length === 0 || isNaN(p) || p <= 0 || p > 65535)) {
              return; // 开启但信息不完整：不保存不关闭
            }
            this.onConfirm(this.proxyOn, this.proxyHost, this.proxyPort, this.proxyUser, this.proxyPass);
            this.controller?.close();
          })
      }
      .width('100%')
    }
    .padding(20)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }
}

/**
 * 添加/修改 Emby 媒体服务器。
 * 分项输入（协议 / 地址 / 端口 / 路径）→ 拼成服务器根地址；保存前登录校验一次。
 * 高级项里可手填「设备 ID」：服务器按设备授权（超限会 403 device limit exceeded）时，
 * 用它复用一台已注册的设备；留空则按「服务器+账号」自动派生（稳定，重装不占新名额）。
 */
@CustomDialog
struct EmbyDialog {
  controller?: CustomDialogController;
  @Link editMode: boolean;
  @Link srvName: string;
  @Link https: boolean;
  @Link host: string;
  @Link port: string;
  @Link path: string;
  @Link account: string;
  @Link pass: string;
  @Link devId: string;
  @Link advOpen: boolean;
  /** 连接中：禁用两个按钮，防重复提交，也防请求途中被关掉 */
  @Link connecting: boolean;
  /** 连接失败原因（弹窗内就地红字展示；空串表示无错误） */
  @Link errMsg: string;
  onCancel: () => void = () => {};
  /** 返回空串 = 连接并保存成功；非空 = 失败原因（弹窗保持打开，输入内容原样保留） */
  onConfirm: () => Promise<string> = (): Promise<string> => Promise.resolve('');

  @Builder
  FieldLabel(t: string) {
    Text(t)
      .fontSize(11)
      .fontColor($r('app.color.tv_text_faint'))
      .width('100%')
  }

  /**
   * 连接并保存：先做本地必填校验，再请求服务器登录。
   * ★只有连接成功才关闭弹窗；失败时把原因写进 errMsg 就地展示，
   *   输入框内容（@Link 回父级）一律保留，用户可直接改完重试。
   */
  private async doConfirm(): Promise<void> {
    if (this.connecting) {
      return;
    }
    if (this.host.trim().length === 0) {
      this.errMsg = '请填写服务器地址';
      return;
    }
    if (this.account.trim().length === 0) {
      this.errMsg = '请填写用户名';
      return;
    }
    this.errMsg = '';
    this.connecting = true;
    try {
      const err = await this.onConfirm();
      if (err.length === 0) {
        this.controller?.close();
      } else {
        this.errMsg = err;
      }
    } catch (e) {
      // 兜底：任何未预期异常都不许静默吞掉——弹窗留在原地并给出原因
      const msg = (e as Error).message;
      Logger.error(TAG, `emby confirm: ${msg}`);
      this.errMsg = `连接失败：${msg}`;
    } finally {
      this.connecting = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Text(this.editMode ? '修改 Emby 服务器' : '添加 Emby 服务器')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
        .width('100%')

      Scroll() {
        Column({ space: 10 }) {
          this.FieldLabel('名称')
          TextInput({ placeholder: '选填，默认用服务器名', text: this.srvName })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.tv_text'))
            .placeholderColor($r('app.color.tv_text_faint'))
            .backgroundColor($r('app.color.tv_bg'))
            .borderRadius(Theme.RADIUS_SM)
            .onChange((v: string) => {
              this.srvName = v;
            })

          Row({ space: 10 }) {
            Column({ space: 6 }) {
              this.FieldLabel('协议')
              Row({ space: 6 }) {
                Text('HTTPS')
                  .fontSize(13)
                  .fontColor($r('app.color.tv_text'))
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.https })
                  .selectedColor($r('app.color.tv_primary'))
                  .onChange((on: boolean) => {
                    this.https = on;
                    if (on && this.port === '80') {
                      this.port = '443';
                    } else if (!on && this.port === '443') {
                      this.port = '80';
                    }
                  })
              }
              .width('100%')
              .height(40)
              .padding({ left: 10, right: 8 })
              .backgroundColor($r('app.color.tv_bg'))
              .borderRadius(Theme.RADIUS_SM)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Column({ space: 6 }) {
              this.FieldLabel('端口号')
              TextInput({ placeholder: '443', text: this.port })
                .type(InputType.Number)
                .height(40)
                .fontSize(13)
                .fontColor($r('app.color.tv_text'))
                .placeholderColor($r('app.color.tv_text_faint'))
                .backgroundColor($r('app.color.tv_bg'))
                .borderRadius(Theme.RADIUS_SM)
                .onChange((v: string) => {
                  this.port = v;
                })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)

          this.FieldLabel('服务器地址')
          TextInput({ placeholder: '如 test.28.al（不含协议与端口）', text: this.host })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.tv_text'))
            .placeholderColor($r('app.color.tv_text_faint'))
            .backgroundColor($r('app.color.tv_bg'))
            .borderRadius(Theme.RADIUS_SM)
            .onChange((v: string) => {
              this.host = v;
            })

          this.FieldLabel('路径')
          TextInput({ placeholder: '选填（反向代理时用，如 /emby）', text: this.path })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.tv_text'))
            .placeholderColor($r('app.color.tv_text_faint'))
            .backgroundColor($r('app.color.tv_bg'))
            .borderRadius(Theme.RADIUS_SM)
            .onChange((v: string) => {
              this.path = v;
            })

          this.FieldLabel('用户名')
          TextInput({ placeholder: 'Emby 账号', text: this.account })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.tv_text'))
            .placeholderColor($r('app.color.tv_text_faint'))
            .backgroundColor($r('app.color.tv_bg'))
            .borderRadius(Theme.RADIUS_SM)
            .onChange((v: string) => {
              this.account = v;
            })

          this.FieldLabel('密码')
          TextInput({ placeholder: 'Emby 密码', text: this.pass })
            .type(InputType.Password)
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.tv_text'))
            .placeholderColor($r('app.color.tv_text_faint'))
            .backgroundColor($r('app.color.tv_bg'))
            .borderRadius(Theme.RADIUS_SM)
            .onChange((v: string) => {
              this.pass = v;
            })

          // 高级：设备 ID（服务器按设备授权时才有必要动）
          Row({ space: 6 }) {
            Text('高级 · 设备 ID')
              .fontSize(11)
              .fontColor($r('app.color.tv_text_faint'))
            Image($r('app.media.ic_chevron_down'))
              .width(10)
              .height(10)
              .fillColor($r('app.color.tv_text_faint'))
              .rotate({ angle: this.advOpen ? 180 : 0 })
            Blank()
          }
          .width('100%')
          .onClick(() => {
            this.advOpen = !this.advOpen;
          })

          if (this.advOpen) {
            TextInput({ placeholder: '留空 = 自动派生（推荐）', text: this.devId })
              .height(40)
              .fontSize(13)
              .fontColor($r('app.color.tv_text'))
              .placeholderColor($r('app.color.tv_text_faint'))
              .backgroundColor($r('app.color.tv_bg'))
              .borderRadius(Theme.RADIUS_SM)
              .onChange((v: string) => {
                this.devId = v;
              })
            Text('服务器按设备数授权。提示「设备数量已达上限」时，在服务器后台删除不用的设备，或在此填入一台已注册设备的 ID。')
              .fontSize(10)
              .fontColor($r('app.color.tv_text_faint'))
              .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .constraintSize({ maxHeight: 380 })
      .scrollBar(BarState.Off)
      .align(Alignment.Top)

      // 底部一行状态位：连接中 → 进度；失败 → 原因（红字）；否则 → 常规说明
      if (this.connecting) {
        Text('正在连接服务器，请稍候…')
          .fontSize(10)
          .fontColor($r('app.color.tv_text_sub'))
          .width('100%')
      } else if (this.errMsg.length > 0) {
        Text(this.errMsg)
          .fontSize(10)
          .fontColor($r('app.color.tv_red'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      } else {
        Text('保存时登录校验一次；浏览走本地缓存，播放为原文件直连（不占用服务器转码）')
          .fontSize(10)
          .fontColor($r('app.color.tv_text_faint'))
          .width('100%')
      }

      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor($r('app.color.tv_text'))
          .backgroundColor($r('app.color.tv_bg'))
          .borderRadius(Theme.RADIUS_SM)
          .enabled(!this.connecting)
          .onClick(() => {
            this.controller?.close();
            this.onCancel();
          })
        Button(this.connecting ? '连接中…' : (this.editMode ? '保存' : '连接并保存'))
          .layoutWeight(1)
          .height(40)
          .fontSize(14)
          .fontColor('#FFFFFF')
          .backgroundColor(this.connecting ? $r('app.color.tv_text_faint') : $r('app.color.tv_primary'))
          .borderRadius(Theme.RADIUS_SM)
          .enabled(!this.connecting)
          .onClick(() => {
            this.doConfirm();
          })
      }
      .width('100%')
    }
    .padding(20)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }
}

/**
 * 「添加源」选择面板：按类型分组（网络配置源 / 媒体服务器），
 * 每项 = 图标 + 标题 + 一行说明（替代原先的纯文字 ActionMenu）。
 */
@CustomDialog
struct AddSourceDialog {
  controller?: CustomDialogController;
  /** 'custom' | 'builtin' | 'scan' | 'emby' */
  onPick: (kind: string) => void = () => {};

  @Builder
  GroupTitle(t: string) {
    Text(t)
      .fontSize(11)
      .fontColor($r('app.color.tv_text_faint'))
      .width('100%')
      .margin({ top: 4 })
  }

  @Builder
  Item(icon: Resource, title: string, desc: string, kind: string) {
    Row({ space: 12 }) {
      Stack() {
        Image(icon)
          .width(20)
          .height(20)
          .fillColor($r('app.color.tv_primary'))
      }
      .width(38)
      .height(38)
      .backgroundColor('#1FFF6A00')
      .borderRadius(10)

      Column({ space: 3 }) {
        Text(title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.tv_text'))
        Text(desc)
          .fontSize(11)
          .fontColor($r('app.color.tv_text_faint'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .backgroundColor($r('app.color.tv_bg'))
    .borderRadius(Theme.RADIUS_SM)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
    .onClick(() => {
      this.controller?.close();
      this.onPick(kind);
    })
  }

  build() {
    Column({ space: 10 }) {
      Text('添加源')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.tv_text'))
        .width('100%')

      this.GroupTitle('网络配置源')
      this.Item($r('app.media.ic_edit'), '自定义添加', '填入 TVBox 标准 JSON 配置地址', 'custom')
      this.Item($r('app.media.ic_movie'), '从内置源选择', '精选源开箱即用，可多仓切换', 'builtin')
      this.Item($r('app.media.ic_scan'), '扫码添加', '扫描二维码导入配置', 'scan')

      this.GroupTitle('媒体服务器')
      this.Item($r('app.media.ic_server'), 'Emby 服务器', '登录你自己的 Emby，原文件直连播放', 'emby')

      Button('取消')
        .width('100%')
        .height(40)
        .fontSize(14)
        .fontColor($r('app.color.tv_text'))
        .backgroundColor($r('app.color.tv_bg'))
        .borderRadius(Theme.RADIUS_SM)
        .margin({ top: 4 })
        .onClick(() => {
          this.controller?.close();
        })
    }
    .padding(20)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }
}

@Component
export struct Settings {
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;
  @State pageIn: boolean = false; // 页面入场动效门控（aboutToAppear 后翻 true）
  @State configList: ConfigEntry[] = [];
  @State activeId: string = '';
  @State activatingId: string = '';
  @State dlgName: string = '';
  @State dlgUrl: string = '';
  @State dlgEditId: string = '';
  @State dlgEditMode: boolean = false;
  // Emby 添加/编辑对话框（分项：协议/地址/端口/路径 + 高级设备 ID）
  @State embyEditId: string = '';
  @State embyEditMode: boolean = false;
  @State embyName: string = '';
  @State embyHttps: boolean = true;
  @State embyHostOnly: string = '';
  @State embyPort: string = '443';
  @State embyPath: string = '';
  @State embyAccount: string = '';
  @State embyPass: string = '';
  @State embyDevId: string = '';
  @State embyAdvOpen: boolean = false;
  @State embyConnecting: boolean = false;  // 连接中（弹窗按钮态）
  @State embyErr: string = '';             // 连接失败原因（弹窗内展示）
  @State appearance: string = 'system';
  @State builtinRepo: RepoEntry[] = [];
  @State repoPickList: RepoEntry[] = [];
  @State autoNext: boolean = false;      // 自动连播
  @State autoSrc: boolean = true;        // 播放失败自动换源（§2.1）
  @State proxyOn: boolean = false;       // 全局代理（§3.2）
  @State proxyHost: string = '';
  @State proxyPort: string = '';
  @State proxyUser: string = '';
  @State proxyPass: string = '';
  @State autoResumeOn: boolean = true;   // 自动续播
  @State castCompatOn: boolean = false;  // 投屏兼容模式
  @State introTranslateOn: boolean = true; // 简介机翻兜底
  @State historyOn: boolean = true;       // 观看历史开关
  @State aggHomeOn: boolean = true;       // 新版聚合首页开关
  @State aggSeasonOn: boolean = true;     // 多季聚合开关（同剧多季合并为一张卡）
  @State aggScope: string = 'active';     // 聚合源范围（入口行右侧当前值）
  @State adSkipOn: boolean = true;        // 自动跳过广告开关
  repoDialogController: CustomDialogController = new CustomDialogController({
    builder: RepoDialog({
      repoList: $repoPickList,
      onPick: (e: RepoEntry) => {
        this.pickRepo(e);
      }
    }),
    autoCancel: true,
    customStyle: true,
    alignment: DialogAlignment.Center
  });
  embyDialogController: CustomDialogController = new CustomDialogController({
    builder: EmbyDialog({
      editMode: $embyEditMode,
      srvName: $embyName,
      https: $embyHttps,
      host: $embyHostOnly,
      port: $embyPort,
      path: $embyPath,
      account: $embyAccount,
      pass: $embyPass,
      devId: $embyDevId,
      advOpen: $embyAdvOpen,
      connecting: $embyConnecting,
      errMsg: $embyErr,
      onConfirm: (): Promise<string> => this.saveEmby()
    }),
    // 表单弹窗不响应点击遮罩关闭：避免误触把已填内容整片清掉（退出请走「取消」）
    autoCancel: false,
    customStyle: true,
    alignment: DialogAlignment.Center
  });
  addSourceDialogController: CustomDialogController = new CustomDialogController({
    builder: AddSourceDialog({
      onPick: (kind: string) => {
        this.onAddPicked(kind);
      }
    }),
    autoCancel: true,
    customStyle: true,
    alignment: DialogAlignment.Center
  });
  proxyDialogController: CustomDialogController = new CustomDialogController({
    builder: ProxyDialog({
      proxyOn: $proxyOn,
      proxyHost: $proxyHost,
      proxyPort: $proxyPort,
      proxyUser: $proxyUser,
      proxyPass: $proxyPass,
      onConfirm: (on: boolean, host: string, port: string, user: string, pass: string) => {
        this.saveProxy(on, host, port, user, pass);
      }
    }),
    autoCancel: false, // 表单弹窗不响应遮罩关闭（与 Config/Emby 弹窗同一约定）
    customStyle: true,
    alignment: DialogAlignment.Center
  });
  dialogController: CustomDialogController = new CustomDialogController({
    builder: ConfigDialog({
      entryName: $dlgName,
      entryUrl: $dlgUrl,
      editMode: $dlgEditMode,
      onConfirm: (name: string, url: string) => {
        this.saveEntry(name, url);
      }
    }),
    autoCancel: true,
    customStyle: true,
    alignment: DialogAlignment.Center
  });

  aboutToAppear(): void {
    // 页面入场动效（2026-10-18 视觉统一）：opacity 0 / 下移 16vp 挂载 → animateTo 归位（只播一次）
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN }, () => {
        this.pageIn = true;
      });
    }, 60);
  }

  // 由 NavDestination.onShown 调用（二级页返回时也会触发 → 当前值随二级页改动即时刷新）
  private onEnter(): void {
    this.refreshList();
    this.appearance = AppState.appearance;
    this.autoNext = AppState.autoPlayNext();
    this.autoSrc = AppState.playAutoSource();
    const p = AppState.netProxy();
    if (p !== null) {
      this.proxyOn = p.on;
      this.proxyHost = p.host;
      this.proxyPort = p.port > 0 ? `${p.port}` : '';
      this.proxyUser = p.user;
      this.proxyPass = p.pass;
    }
    this.autoResumeOn = AppState.autoResume();
    this.castCompatOn = AppState.castCompat();
    this.introTranslateOn = AppState.introTranslate();
    this.historyOn = AppState.historyEnabled();
    this.adSkipOn = AppState.adSkip();
    this.aggHomeOn = AppState.aggHomeEnabled();
    this.aggSeasonOn = AppState.aggSeason();
    this.aggScope = AppState.aggregateScope();
    if (this.builtinRepo.length === 0) {
      AppState.getBuiltinRepo().then((list: RepoEntry[]) => {
        this.builtinRepo = list;
      }).catch((e: Error) => {
        Logger.error(TAG, `builtin repo: ${e.message}`);
      });
    }
  }

  refreshList(): void {
    this.configList = AppState.getConfigList();
    this.activeId = AppState.getActiveConfigId();
  }

  /** §3.2 保存代理：AppState.setNetProxy 内部会调 Http.setProxy，立即生效 */
  private saveProxy(on: boolean, host: string, port: string, user: string, pass: string): void {
    const conf = new ProxyConf();
    conf.on = on;
    conf.host = host.trim();
    conf.port = parseInt(port, 10) || 0;
    conf.user = user.trim();
    conf.pass = pass;
    this.proxyOn = conf.on;
    this.proxyHost = conf.host;
    this.proxyPort = port;
    this.proxyUser = conf.user;
    this.proxyPass = pass;
    AppState.setNetProxy(conf);
    Toast.success(conf.on ? '代理已开启' : '代理已关闭');
  }

  private proxyLabel(): string {
    if (!this.proxyOn || this.proxyHost.length === 0) {
      return '关闭（抓包/内网调试用）';
    }
    return `${this.proxyHost}:${this.proxyPort}`;
  }

  // 点击"添加"：打开分类选择面板（网络配置源 / 媒体服务器）
  showAddOptions(): void {
    this.addSourceDialogController.open();
  }

  /** 分类面板的选择回调 */
  onAddPicked(kind: string): void {
    if (kind === 'custom') {
      this.openAddDialog();
    } else if (kind === 'builtin') {
      this.openBuiltinRepo();
    } else if (kind === 'scan') {
      this.scanAdd();
    } else if (kind === 'emby') {
      this.openEmbyDialog(null);
    }
  }

  // 从内置源选择（多仓列表弹层复用）
  openBuiltinRepo(): void {
    if (this.builtinRepo.length === 0) {
      Toast.warn('内置源列表尚未加载完成，请稍后再试');
      return;
    }
    this.repoPickList = this.builtinRepo;
    this.repoDialogController.open();
  }

  openAddDialog(): void {
    this.dlgEditMode = false;
    this.dlgEditId = '';
    this.dlgName = '';
    this.dlgUrl = '';
    this.dialogController.open();
  }

  openEditDialog(e: ConfigEntry): void {
    // Emby 条目走自己的分项表单（协议/端口/路径/设备 ID），不能套用 TVBox 配置地址对话框
    if (e.kind === 'emby') {
      this.openEmbyDialog(e);
      return;
    }
    this.dlgEditMode = true;
    this.dlgEditId = e.id;
    this.dlgName = e.name;
    this.dlgUrl = e.url;
    this.dialogController.open();
  }

  // 扫码添加配置源：扫到 URL 后走与手动添加一致的流程
  async scanAdd(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.Context;
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.ALL],
        enableAlbum: true
      };
      const result = await scanBarcode.startScanForResult(ctx, options);
      const url = result.originalValue !== undefined ? result.originalValue.trim() : '';
      if (url.length === 0) {
        Toast.warn('未识别到内容');
        return;
      }
      const e = AppState.addConfigEntry(url, '');
      this.refreshList();
      Toast.success(`已添加：${e.name}`);
      await this.activate(e.id);
    } catch (err) {
      Toast.error(`扫码未完成：${(err as Error).message}`);
    }
  }

  /** 打开 Emby 对话框：e = null 表示新增，否则编辑既有条目（分项回显） */
  openEmbyDialog(e: ConfigEntry | null): void {
    this.embyEditId = e === null ? '' : e.id;
    this.embyEditMode = e !== null;
    this.embyErr = '';
    this.embyConnecting = false;
    if (e === null) {
      this.embyName = '';
      this.embyHttps = true;
      this.embyHostOnly = '';
      this.embyPort = '443';
      this.embyPath = '';
      this.embyAccount = '';
      this.embyPass = '';
      this.embyDevId = '';
      this.embyAdvOpen = false;
    } else {
      const host = e.host.length > 0 ? e.host : e.url;
      const parts: string[] = EmbyApi.splitHost(host);
      this.embyName = e.name;
      this.embyHttps = parts[0] === 'https';
      this.embyHostOnly = parts[1];
      this.embyPort = parts[2];
      this.embyPath = parts[3];
      this.embyAccount = e.account;
      this.embyPass = e.pass;
      this.embyDevId = e.deviceId;
      this.embyAdvOpen = e.deviceId.length > 0;
    }
    this.embyDialogController.open();
  }

  /**
   * Emby 新增/保存：先登录校验（唯一一次请求账号的动作），通过后才落库。
   * ★返回值约定：空串 = 成功（调用方据此关闭弹窗）；非空 = 失败原因，
   *   调用方把弹窗留在原地显示该原因，输入内容不动，用户可改完重试。
   * 校验失败不入库，并如实显示服务器返回的原因（例如设备数上限），不再一律说成"密码错误"。
   */
  async saveEmby(): Promise<string> {
    const host = EmbyApi.buildHost(this.embyHttps, this.embyHostOnly, this.embyPort, this.embyPath);
    if (host.length === 0) {
      return '请填写服务器地址';
    }
    const account = this.embyAccount.trim();
    const devId = this.embyDevId.trim();
    const r = await EmbyApi.login(host, account, this.embyPass, AppState.embyDeviceId(host, account, devId));
    if (!r.ok) {
      return `连接失败：${r.error}`;
    }
    const label = this.embyName.trim().length > 0
      ? this.embyName.trim()
      : (r.serverName.length > 0 ? `${r.serverName}（Emby）` : `Emby · ${r.userName}`);
    const editing: boolean = this.embyEditId.length > 0;
    let entryId: string;
    if (editing) {
      entryId = this.embyEditId;
      AppState.updateEmbyEntry(entryId, host, account, this.embyPass, r.userId, r.token, devId,
        this.embyName.trim(), label, this.embyHttps ? 'https' : 'http', this.embyPort, this.embyPath);
      Toast.success('已保存修改');
    } else {
      const e = AppState.addEmbyEntry(host, account, this.embyPass, r.userId, r.token, r.serverName,
        label, devId, this.embyHttps ? 'https' : 'http', this.embyPort, this.embyPath);
      entryId = e.id;
      Toast.success(`已添加：${e.name}${r.version.length > 0 ? ` · ${r.version}` : ''}`);
    }
    this.refreshList();
    // 登录已通过，弹窗可以关了；加载源较慢，放到后台继续（进度看列表/Toast）
    this.activate(entryId).catch((e: Error): void => {
      Logger.error(TAG, `emby activate: ${e.message}`);
    });
    return '';
  }

  async saveEntry(name: string, url: string): Promise<void> {    if (url.trim().length === 0) {
      return;
    }
    let entryId: string;
    const wasEdit: boolean = this.dlgEditId.length > 0;
    if (wasEdit) {
      entryId = this.dlgEditId;
      AppState.updateConfigEntry(entryId, url, name);
      Toast.success('已保存修改');
    } else {
      const e = AppState.addConfigEntry(url, name);
      entryId = e.id;
    }
    this.refreshList();
    // 新增源自动激活；编辑正在使用的源则重新加载
    if (!wasEdit || entryId === this.activeId) {
      await this.activate(entryId);
    }
  }

  async activate(id: string): Promise<void> {
    if (this.activatingId.length > 0) {
      return;
    }
    this.activatingId = id;
    Toast.info('正在加载配置源...');
    try {
      await AppState.activateConfig(id);
      // 多仓结构：引导用户选择其中一个子仓
      if (AppState.pendingRepos.length > 0) {
        this.repoPickList = AppState.pendingRepos;
        AppState.clearPendingRepos();
        this.refreshList();
        this.activatingId = '';
        this.repoDialogController.open();
        return;
      }
      const n = AppState.sites.length;
      Toast.success(n > 0 ? `已启用，加载到 ${n} 个采集源` : '已启用');
    } catch (e) {
      Toast.error(`加载失败：${(e as Error).message}`);
    } finally {
      this.activatingId = '';
      this.refreshList();
    }
  }

  async pickRepo(e: RepoEntry): Promise<void> {
    const entry = AppState.addConfigEntry(e.url, e.name);
    this.refreshList();
    await this.activate(entry.id);
  }

  /** 外观当前值文案（外观入口行右侧；选项与切换逻辑在二级页 SettingsAppearance） */
  appearanceLabel(): string {
    if (this.appearance === 'light') {
      return '日间';
    }
    if (this.appearance === 'dark') {
      return '夜间';
    }
    return '跟随系统';
  }

  confirmDelete(e: ConfigEntry): void {
    // 统一走 DialogCenter（全 App 弹窗唯一入口）
    DialogCenter.confirm('删除配置源',
      `确定删除「${e.name}」吗？${e.id === this.activeId ? '\n\n该源正在使用中，删除后需要重新添加。' : ''}`,
      (): void => {
        AppState.removeConfigEntry(e.id);
        this.refreshList();
        Toast.info(e.id === this.activeId ? '已删除当前使用的配置源' : '已删除');
      }, '删除');
  }

  /** 聚合源范围的当前值文案（入口行右侧） */
  scopeLabel(): string {
    if (this.aggScope === 'all') {
      return '全部源';
    }
    if (this.aggScope === 'whitelist') {
      return '手动白名单';
    }
    return '仅未置底';
  }

  /** 卡片内标准分隔线：左缩进 46，与行标题文字对齐 */
  @Builder
  RowDivider() {
    Divider()
      .color($r('app.color.tv_divider'))
      .margin({ left: 46 })
  }

  @Builder
  ConfigListCard() {
    Column({ space: 12 }) {
      Row() {
        Text('配置源')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.tv_text'))
        Blank()
        Button() {
          Row({ space: 4 }) {
            Image($r('app.media.ic_add'))
              .width(14)
              .height(14)
              .fillColor('#FFFFFF')
            Text('添加').fontSize(12).fontColor('#FFFFFF')
          }
        }
        .height(30)
        .backgroundColor($r('app.color.tv_primary'))
        .borderRadius(15)
        .padding({ left: 12, right: 12 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_BTN })
        .onClick(() => {
          this.showAddOptions();
        })
      }
      .width('100%')

      if (this.configList.length === 0) {
        Column({ space: 8 }) {
          Image($r('app.media.ic_add'))
            .width(26)
            .height(26)
            .fillColor($r('app.color.tv_text_faint'))
          Text('还没有配置源')
            .fontSize(13)
            .fontColor($r('app.color.tv_text_sub'))
          Text('点击右上角「添加」，从内置源选择或填入配置地址')
            .fontSize(11)
            .fontColor($r('app.color.tv_text_faint'))
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding({ top: 22, bottom: 22 })
        .border({ width: 1, color: $r('app.color.tv_divider'), radius: Theme.RADIUS_SM })
      } else {
        Column({ space: 8 }) {
          ForEach(this.configList, (e: ConfigEntry) => {
            Row({ space: 10 }) {
              Column({ space: 3 }) {
                Row({ space: 6 }) {
                  Text(e.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(e.id === this.activeId ? $r('app.color.tv_primary') : $r('app.color.tv_text'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: 170 })
                  if (e.id === this.activeId) {
                    Row({ space: 3 }) {
                      Image($r('app.media.ic_check'))
                        .width(10)
                        .height(10)
                        .fillColor($r('app.color.tv_primary'))
                      Text('使用中')
                        .fontSize(9)
                        .fontColor($r('app.color.tv_primary'))
                    }
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .backgroundColor('#26FF6A00')
                    .borderRadius(8)
                  }
                }
                .alignItems(VerticalAlign.Center)

                Text(e.url)
                  .fontSize(10)
                  .fontColor($r('app.color.tv_text_faint'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              if (this.activatingId === e.id) {
                LoadingProgress().width(18).height(18).color($r('app.color.tv_primary'))
              } else {
                Button() {
                  Image($r('app.media.ic_edit'))
                    .width(16)
                    .height(16)
                    .fillColor($r('app.color.tv_text_sub'))
                }
                .type(ButtonType.Circle)
                .backgroundColor(Color.Transparent)
                .width(32)
                .height(32)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
                .accessibilityText('编辑')
                .onClick(() => {
                  this.openEditDialog(e);
                })

                Button() {
                  Image($r('app.media.ic_delete'))
                    .width(16)
                    .height(16)
                    .fillColor($r('app.color.tv_text_sub'))
                }
                .type(ButtonType.Circle)
                .backgroundColor(Color.Transparent)
                .width(32)
                .height(32)
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ICON })
                .accessibilityText('删除')
                .onClick(() => {
                  this.confirmDelete(e);
                })
              }
            }
            .width('100%')
            .padding(10)
            .borderRadius(Theme.RADIUS_SM)
            .backgroundColor(e.id === this.activeId ? $r('app.color.tv_bg_card_hover') : $r('app.color.tv_bg'))
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
            .animation({ duration: 180, curve: Curve.EaseInOut })
            .onClick(() => {
              if (e.id !== this.activeId) {
                this.activate(e.id);
              }
            })
          }, (e: ConfigEntry) => e.id)
        }
        .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }

  // 播放与投屏：4 个布尔项合并一张卡（同一种交互形态）
  @Builder
  PlayCard() {
    Column() {
      SettingSwitchRow({
        icon: $r('app.media.ic_next'),
        title: '自动连播',
        sub: '播放结束后自动播下一集（本机与投屏均生效）',
        on: this.autoNext,
        onToggle: (v: boolean) => {
          this.autoNext = v;
          AppState.setAutoPlayNext(v);
        }
      })
      this.RowDivider()
      SettingSwitchRow({
        icon: $r('app.media.ic_play'),
        title: '自动续播',
        sub: '从上次观看进度继续播放',
        on: this.autoResumeOn,
        onToggle: (v: boolean) => {
          this.autoResumeOn = v;
          AppState.setAutoResume(v);
        }
      })
      this.RowDivider()
      SettingSwitchRow({
        icon: $r('app.media.ic_filter'),
        title: '自动跳过广告',
        sub: '自动识别并跳过片源插播的广告（本机与投屏均生效）',
        on: this.adSkipOn,
        onToggle: (v: boolean) => {
          this.adSkipOn = v;
          AppState.setAdSkip(v);
        }
      })
      this.RowDivider()
      SettingSwitchRow({
        icon: $r('app.media.ic_switch_source'),
        title: '播放失败自动换源',
        sub: '本源播放失败或起播 8 秒无画面时，自动搜索备用源并保持集数与进度续播（每次播放最多尝试 3 个源）',
        on: this.autoSrc,
        onToggle: (v: boolean) => {
          this.autoSrc = v;
          AppState.setPlayAutoSource(v);
        }
      })
      this.RowDivider()
      SettingSwitchRow({
        icon: $r('app.media.ic_cast'),
        title: '投屏兼容模式',
        sub: '防盗链源投屏失败时开启（经本机代理转发）',
        on: this.castCompatOn,
        onToggle: (v: boolean) => {
          this.castCompatOn = v;
          AppState.setCastCompat(v);
        }
      })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }

  // 网络与调试：全局代理（§3.2 抓包/内网调试场景）
  @Builder
  NetCard() {
    Column() {
      SettingActionRow({
        icon: $r('app.media.ic_settings'),
        title: '全局网络代理',
        sub: this.proxyLabel(),
        onTap: () => {
          this.proxyDialogController.open();
        }
      })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }

  // 首页：聚合总开关 + 高级设置入口（二级页）
  @Builder
  HomeCard() {
    Column() {
      SettingSwitchRow({
        icon: $r('app.media.ic_movie'),
        title: '聚合首页',
        sub: '跨源聚合浏览，打开即显示类型筛选与跨源节目列表；关闭回到按片源浏览的旧首页',
        on: this.aggHomeOn,
        onToggle: (v: boolean) => {
          this.aggHomeOn = v;
          AppState.setAggHomeEnabled(v);
        }
      })
      this.RowDivider()
      SettingSwitchRow({
        icon: $r('app.media.ic_expand'),
        title: '多季聚合',
        sub: '同一部剧的多季合并为一张卡（关闭则按季分开显示）',
        on: this.aggSeasonOn,
        onToggle: (v: boolean) => {
          this.aggSeasonOn = v;
          AppState.setAggSeason(v);
        }
      })
      this.RowDivider()
      SettingNavRow({
        icon: $r('app.media.ic_filter'),
        title: '聚合设置',
        sub: '参与聚合的源范围与白名单',
        value: this.scopeLabel(),
        onTap: () => {
          NavStack.pushPage('SettingsAgg');
        }
      })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }

  // 外观与显示：外观改为入口行（选项列表在二级页，每项可带说明）+ 开关
  @Builder
  DisplayCard() {
    Column() {
      SettingNavRow({
        icon: $r('app.media.ic_tv'),
        title: '外观',
        sub: '深浅色模式',
        value: this.appearanceLabel(),
        onTap: () => {
          NavStack.pushPage('SettingsAppearance');
        }
      })
      this.RowDivider()
      SettingSwitchRow({
        icon: $r('app.media.ic_edit'),
        title: '简介与标题翻译',
        sub: '外文简介/标题自动显示中文（豆瓣优先，AI 兜底）',
        on: this.introTranslateOn,
        onToggle: (v: boolean) => {
          this.introTranslateOn = v;
          AppState.setIntroTranslate(v);
        }
      })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }

  // 记录与数据：观看历史开关 + 数据管理入口（二级页）
  @Builder
  DataCard() {
    Column() {
      SettingSwitchRow({
        icon: $r('app.media.ic_refresh'),
        title: '观看历史',
        sub: '关闭后不再记录观看历史（续播不受影响）',
        on: this.historyOn,
        onToggle: (v: boolean) => {
          this.historyOn = v;
          AppState.setHistoryEnabled(v);
        }
      })
      this.RowDivider()
      SettingNavRow({
        icon: $r('app.media.ic_delete'),
        title: '数据管理',
        sub: '清空收藏 / 观看记录，恢复默认设置',
        value: '',
        onTap: () => {
          NavStack.pushPage('SettingsData');
        }
      })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
  }

  // 其他：诊断工具 + 关于
  @Builder
  OtherCard() {
    Column() {
      SettingNavRow({
        icon: $r('app.media.ic_settings'),
        title: '诊断工具',
        sub: 'JS 类源运行环境自检与排查',
        value: '',
        onTap: () => {
          NavStack.pushPage('SettingsDiag');
        }
      })
      this.RowDivider()
      SettingNavRow({
        icon: $r('app.media.ic_info'),
        title: '关于 RR影视',
        sub: '版本信息与免责声明',
        value: '',
        onTap: () => {
          NavStack.pushPage('About');
        }
      })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .backgroundColor($r('app.color.tv_bg_card'))
    .borderRadius(Theme.RADIUS)
    .margin({ bottom: 12 + this.safeBottom })
  }

  build() {
    NavDestination() {
      Column() {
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

          Text('设置')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.tv_text'))
            .layoutWeight(1)
        }
        .width('100%')
        .height(50)
        .padding({ left: 8, right: 8 })

        Scroll() {
          Column({ space: 10 }) {
            this.SectionLabel('内容源')
            this.ConfigListCard()

            this.SectionLabel('播放与投屏')
            this.PlayCard()

            this.SectionLabel('网络')
            this.NetCard()

            this.SectionLabel('首页')
            this.HomeCard()

            this.SectionLabel('外观与显示')
            this.DisplayCard()

            this.SectionLabel('记录与数据')
            this.DataCard()

            this.SectionLabel('其他')
            this.OtherCard()
          }
          .padding({ left: 14, right: 14, top: 2, bottom: 10 })
          .constraintSize({ minHeight: '100%' }) // 内容不足一屏时也占满，避免 Scroll 垂直居中
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.tv_bg'))
      .padding({ top: this.safeTop })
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

  // 分组标题：设置页 2 级层级的视觉锚点
  @Builder
  SectionLabel(text: string) {
    Text(text)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.tv_text_faint'))
      .letterSpacing(1)
      .width('100%')
      .padding({ left: 4, top: 8 })
  }
}
