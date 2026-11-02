import { Theme } from './Theme';

/**
 * 全局动效统一入口（2026-10-18 视觉统一批次）。
 *
 * 设计原则：**五类动效、一套令牌**（令牌定义在 `Theme.DUR_* / EASE_* / STAGGER_*`）
 *   · 反馈 Feedback（100ms）：按压、开关、chip 选中 —— 只做 scale/颜色，不做位移
 *   · 切换 Switch（200ms）：区域内状态切换、面板开合 —— 位移 8vp + 淡入
 *   · 进入 Enter（320ms）：页面与区块入场 —— 上移 18vp + 淡入
 *   · 退出 Exit（180ms）：关闭、收起、遮罩消失 —— 反向
 *   · 强调 Emphasis（420ms）：刷新完成等 —— 轻微放大往返，**克制使用**
 *
 * 用法：给区块加 `.transition(EnterAnim.rise(EnterAnim.stagger(i)))`。
 *
 * ★transition 只在组件"进入渲染树"时播放：
 *   - 数据就绪后才整块挂载的区块天然满足（详情页内容区靠 loading 门控）；
 *   - 页面打开即常驻的容器需显式门控：`@State pageIn=false`，aboutToAppear 里
 *     `setTimeout(90ms)` 翻 true，内容包在 `if (this.pageIn)` 内。
 */
export class EnterAnim {
  /**
   * 区块入场错峰延迟：基线 50ms、步长 60ms、**最多 6 项**。
   * 封顶是硬性要求 —— 长列表逐项递增会产生长尾（最后一项等 1s+），必须截断。
   */
  static stagger(index: number): number {
    const last = Theme.STAGGER_MAX - 1;
    const i = index < 0 ? 0 : (index > last ? last : index);
    return Theme.STAGGER_BASE + i * Theme.STAGGER_STEP;
  }

  /** 进入：上移 18vp + 淡入（区块入场的最常用形态） */
  static rise(delayMs: number): TransitionEffect {
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 18 }))
      .animation({ duration: Theme.DUR_ENTER, delay: delayMs, curve: Theme.EASE_IN });
  }

  /** 进入：纯淡入（不该位移的区域，如整页背景、遮罩层） */
  static fade(delayMs: number = 0): TransitionEffect {
    return TransitionEffect.OPACITY
      .animation({ duration: Theme.DUR_ENTER, delay: delayMs, curve: Theme.EASE_IN });
  }

  /** 强调：轻微放大往返（下拉刷新完成、操作成功等，勿用于高频交互） */
  static pop(): TransitionEffect {
    return TransitionEffect.scale({ x: 1.02, y: 1.02 })
      .animation({ duration: Theme.DUR_EMPHASIS, curve: Theme.EASE_IN });
  }

  /** 进入：自右侧滑入（侧栏、抽屉面板） */
  static slideInFromRight(dist: number = 16): TransitionEffect {
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: dist }))
      .animation({ duration: Theme.DUR_ENTER, curve: Theme.EASE_IN });
  }

  /** 退出：淡出 + 下移 8vp（浮层关闭） */
  static fadeOut(dist: number = 8): TransitionEffect {
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: dist }))
      .animation({ duration: Theme.DUR_EXIT, curve: Theme.EASE_OUT });
  }

  /** 切换：淡入 + 上移 8vp（区域内状态替换，比 rise 轻） */
  static switchIn(delayMs: number = 0): TransitionEffect {
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 }))
      .animation({ duration: Theme.DUR_SWITCH, delay: delayMs, curve: Theme.EASE_IN });
  }
}
