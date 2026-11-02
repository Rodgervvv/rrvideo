import { Logger } from './Logger';

const TAG: string = 'DlgCenter';

/**
 * ============================================================================
 * 应用级对话框中心（全局唯一入口）—— 2026-10-15
 * ============================================================================
 *
 * 【为什么要有】此前全 App 的"弹窗类提示"有 5 套并行实现，彼此不统一：
 *   ① 系统 Toast（Toast.ets，瞬时轻提示）
 *   ② 系统 AlertDialog（MyList / Settings / SettingsData 的确认框）
 *   ③ @CustomDialog（Settings 的仓库选择、配置源编辑）
 *   ④ 原生 bindSheet（Detail 的换源面板）
 *   ⑤ 自绘底部弹层（Player 的投屏/选集/换线路/返回选择，NewHomeView 的筛选）
 * 结果：样式/按钮顺序/关闭行为不一致，且**底部弹层在播放器竖屏场景观感割裂**
 *      （从屏幕下方升起，用户反馈"与播放行为不连贯"）。
 *
 * 【统一后的规则】
 *   瞬时轻提示   → Toast.ets（系统 Toast，不自绘）
 *   需要用户决策 → DialogCenter.choice()（**屏幕居中**，本模块）
 *   仅需知会     → DialogCenter.alert()
 *   破坏性确认   → DialogCenter.confirm()（危险色按钮）
 *   长表单/多字段 → 仍用 @CustomDialog（Settings 配置源编辑等，本模块不覆盖）
 *   播放中面板   → 仍用播放器内自绘面板（横屏半屏选集等，属播放器专属交互）
 *
 * 【为什么统一为"全局宿主 + 居中卡片"】
 *   1. 居中：横屏/竖屏/竖屏全屏都成立，不需要两套布局（底部弹层在横屏尤其别扭）。
 *   2. 全局宿主：对话框盖在 Index 顶层，任何页面（含播放页）都能弹；页面销毁/返回
 *      不会把弹窗带走，也不会出现"弹窗滞留"（此前自绘 Toast 滞留的历史坑）。
 *   3. 遮罩拦截：宿主遮罩声明 hitTestBehavior=Default，吞掉下层点击/手势，
 *      避免误触到播放器的单击显隐、横滑快进等手势。
 *   4. 输入法：居中卡片 + 最大高度约束，键盘弹起时卡片随键盘上移不被遮挡；
 *      输入框类内容建议后续迁到表单弹窗（@CustomDialog）。
 *
 * 【调用约定】
 *   DialogCenter.choice({...});   // 2~3 选 1，用户必选其一（或点遮罩取消）
 *   DialogCenter.confirm(...)    // 确定/取消
 *   DialogCenter.alert(...)      // 知道了
 *   DialogCenter.close()         // 外部主动关闭（如页面 onBackPressed）
 *   DialogCenter.isOpen()        // 页面返回键优先级判断用
 */

/** 对话框动作按钮 */
export class DialogAction {
  label: string = '';
  /** 副标题（说明该选项的后果，如"停止播放并返回"） */
  desc: string = '';
  /** 主色强调（推荐项） */
  primary: boolean = false;
  /** 危险色（删除/清空等破坏性操作） */
  danger: boolean = false;
  onTap: () => void = () => {};

  constructor(label: string, desc: string, primary: boolean, danger: boolean, onTap: () => void) {
    this.label = label;
    this.desc = desc;
    this.primary = primary;
    this.danger = danger;
    this.onTap = onTap;
  }
}

/** 对话框请求（一次弹窗的完整描述） */
export class DialogRequest {
  /** 序号：保证同内容重复弹出时也能触发 @StorageLink 刷新 */
  seq: number = 0;
  title: string = '';
  message: string = '';
  /** 标题上方图标；空串表示不显示 */
  icon: string = '';
  actions: DialogAction[] = [];
  /** 点遮罩是否关闭（choice 类建议 true，即"取消"） */
  dismissOnBlank: boolean = true;
  /** 卡片最大宽度（居中卡片不宜过宽） */
  maxWidth: number = 340;
}

export class DialogCenter {
  private static seq: number = 0;

  /** 弹一个自定义请求 */
  static show(req: DialogRequest): void {
    try {
      DialogCenter.seq++;
      req.seq = DialogCenter.seq;
      AppStorage.setOrCreate<DialogRequest>('dlgReq', req);
      AppStorage.setOrCreate<boolean>('dlgOn', true);
      Logger.info(TAG, `show: ${req.title}`);
    } catch (e) {
      Logger.error(TAG, `show failed: ${(e as Error).message}`);
    }
  }

  /** 二选一（也可三选一）：用户必须在选项中挑一个，或点遮罩取消 */
  static choice(title: string, message: string, actions: DialogAction[], dismissOnBlank: boolean = true): void {
    const r = new DialogRequest();
    r.title = title;
    r.message = message;
    r.actions = actions;
    r.dismissOnBlank = dismissOnBlank;
    DialogCenter.show(r);
  }

  /** 破坏性确认：确定按钮为危险色 */
  static confirm(title: string, message: string, onOk: () => void,
    okLabel: string = '确定', cancelLabel: string = '取消'): void {
    const r = new DialogRequest();
    r.title = title;
    r.message = message;
    r.dismissOnBlank = true;
    const cancel = new DialogAction(cancelLabel, '', false, false, (): void => {
      DialogCenter.close();
    });
    const ok = new DialogAction(okLabel, '', true, true, (): void => {
      DialogCenter.close();
      onOk();
    });
    r.actions = [cancel, ok];
    DialogCenter.show(r);
  }

  /** 仅告知（单按钮"知道了"） */
  static alert(title: string, message: string, okLabel: string = '知道了'): void {
    const r = new DialogRequest();
    r.title = title;
    r.message = message;
    r.dismissOnBlank = true;
    const ok = new DialogAction(okLabel, '', true, false, (): void => {
      DialogCenter.close();
    });
    r.actions = [ok];
    DialogCenter.show(r);
  }

  /** 关闭当前对话框 */
  static close(): void {
    AppStorage.setOrCreate<boolean>('dlgOn', false);
  }

  /** 当前是否有对话框（页面返回键需优先关闭它） */
  static isOpen(): boolean {
    return AppStorage.get<boolean>('dlgOn') === true;
  }
}
