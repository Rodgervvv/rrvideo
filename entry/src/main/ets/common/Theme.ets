export class Theme {
  // 尺寸常量（颜色走 app.color 资源，自动适配日间/夜间模式）
  static readonly RADIUS: number = 12;
  static readonly RADIUS_SM: number = 8;
  static readonly PAD: number = 16;

  // 覆盖层半透明色（日/夜通用）
  static readonly OVERLAY_DARK: string = '#CC000000';
  static readonly OVERLAY_SCRIM: string = '#66000000';
  static readonly TRACK_UNPLAYED: string = '#55FFFFFF';
  static readonly ICON_DISABLED: string = '#55FFFFFF';
  static readonly PLAYER_ERR_BG: string = '#E6000000';
  static readonly BADGE_ACTIVE_BG: string = '#26FF6A00';
  static readonly WHITE: string = '#FFFFFF';

  /**
   * 顶部悬浮按钮的"毛玻璃"（首页/详情/聚合页统一）：底色与前景色都走**主题资源**
   * （`app.color.tv_glass_bg` / `tv_glass_txt`，浅色模式=白玻璃+深字、深色模式=深玻璃+白字，
   * 满足"适应日夜间模式改变亮度"）。本类只放**模糊半径缩放**：
   * ★定版历程（2026-10-16 用户两轮实测）：
   *   v1 底色 50% 黑 + 材质满强度 → 太糊太不透，"跟纯色按钮几乎一样"；
   *   v2 底色约 25% 黑 + 材质模糊半径 scale 0.45 → **用户定版（当前）**；
   *   v3 曾试 backdropBlur（只模糊背景、不带材质色）→ 用户实测"这版不行"，已回退到 v2。
   */
  static readonly GLASS_BLUR_SCALE: number = 0.45;

  // 按压反馈缩放令牌：统一全 App 按钮/卡片/图标的按压缩放档位
  static readonly SCALE_ROW: number = 0.98;   // 列表行/大卡片
  static readonly SCALE_CARD: number = 0.94;  // 海报卡/中卡片
  static readonly SCALE_BTN: number = 0.92;   // 文字按钮/胶囊
  static readonly SCALE_ICON: number = 0.88;  // 小图标钮

  // ===== 动效令牌（2026-10-18 视觉统一批次新增；只新增、不改既有值）=====
  // 五类动效：反馈 / 切换 / 进入 / 退出 / 强调 —— 见 EnterAnim 的注释说明
  static readonly DUR_FEEDBACK: number = 100;  // 按压、开关、chip 选中
  static readonly DUR_SWITCH: number = 200;    // 区域内状态切换、面板开合
  static readonly DUR_ENTER: number = 320;     // 页面/区块入场
  static readonly DUR_EXIT: number = 180;      // 关闭、收起、遮罩消失
  static readonly DUR_EMPHASIS: number = 420;  // 强调（刷新完成等，克制使用）

  /** 进入类动效统一曲线；退出类用 EASE_OUT 更"收得住" */
  static readonly EASE_IN: Curve = Curve.Friction;
  static readonly EASE_OUT: Curve = Curve.EaseOut;

  /** 区块入场错峰：基线 50ms、步长 60ms、最多 6 项（长列表必须封顶，否则长尾卡顿） */
  static readonly STAGGER_BASE: number = 50;
  static readonly STAGGER_STEP: number = 60;
  static readonly STAGGER_MAX: number = 6;

  // ===== 字号阶梯（收敛现有的 9~64 共 14 种取值；新代码一律走这里）=====
  static readonly FS_BADGE: number = 10;     // 角标、极小标注
  static readonly FS_CAPTION: number = 11;   // 次级说明
  static readonly FS_LABEL: number = 12;     // 标签、副文本
  static readonly FS_BODY: number = 13.5;    // 正文（播放器已统一到 13.5，作为全局基准）
  static readonly FS_SUBTITLE: number = 15;  // 小标题
  static readonly FS_TITLE: number = 17;     // 页面标题
  static readonly FS_HEADLINE: number = 22;  // 大标题
  static readonly FS_CLOCK: number = 64;     // 锁屏时钟

  // ===== 间距阶梯 =====
  static readonly SP_4: number = 4;
  static readonly SP_8: number = 8;
  static readonly SP_12: number = 12;
  static readonly SP_16: number = 16;
  static readonly SP_24: number = 24;

  // ===== 圆角阶梯（RADIUS=12 / RADIUS_SM=8 为既有值，保持不动）=====
  static readonly RADIUS_XS: number = 4;   // 角标、极小控件
  static readonly RADIUS_MD: number = 16;  // 面板、弹层
}
