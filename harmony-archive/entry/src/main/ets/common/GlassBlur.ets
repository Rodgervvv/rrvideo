/**
 * 页头「可变模糊 / 渐进模糊」（Progressive Blur）的参数中心。
 *
 * ★为什么要这么绕：鸿蒙 API 26 **没有**「半径随位置变化」的背板模糊
 *   （`backdropBlur` / `backgroundEffect` / `backgroundBlurStyle` / `uiEffect.Filter.blur`
 *   的半径都是单个标量；`mask` / `BlendMode.DST_IN` / `renderGroup` 只作用于组件自身像素，
 *   不会削减 backdropBlur 的输出 —— 本工程真机逐条验证过）。
 *
 * ★唯一能做「半径渐变」的 API 是 `linearGradientBlur`，它是**内容（前景）模糊**：
 *   模糊的是**该组件自己绘制出的像素**，不是它背后的画面。所以正确用法不是"给页头加一层空背板"，
 *   而是**把模糊对象换成页头背后的滚动内容本身** —— 滚动容器铺满且内容从 y=0 起滚，
 *   模糊带就固定在视口坐标，视觉上等价于 Apple 的 `variableBlur`（灰度蒙版当半径图）。
 *
 * ★★两个曾经踩过的坑：
 *   ① 加在**空的透明容器**上完全没反应（没有像素可模糊），不是"对容器无效"；
 *   ② `value` 单位是 **px 不是 vp**，旧代码传 26 实际只有 8.7vp，糊得几乎看不见。
 *
 * ★★★纵向三段式（2026-11-05 用户三次反馈后定稿）——**所有页面的 `bandH` 必须按这个口径给**：
 *
 *     0 ────────────── 元素底边 ── 玻璃底边 ── 模糊归零
 *     │  从顶端就开始衰减（无平台）   │  ~18vp  │  ~30vp  │
 *     │<──────── 连续渐变 ~173vp（分类页）──────────────>│
 *
 *   · **元素底边** = 顶栏 / 分类条 / 标题行这些"按钮类元素"的最低边；
 *   · **玻璃底边** = 元素底边 + `GLASS_TAIL_VP`(18vp)，底色渐变在这里归零，
 *     也就是"玻璃看起来有多高"—— 必须比元素多出一截，否则玻璃像贴着按钮切开的；
 *   · **模糊归零** = 元素底边 + `GLASS_FADE_EXTRA_VP`(48vp)，比玻璃底边再低 30vp，
 *     让最后一点模糊落在玻璃下方淡出，而不是在玻璃中间就变清。
 *
 *   调用方约定：`bandH = safeTop + 元素高度 + GLASS_TAIL_VP`（各页的 `bandH` / 占位高度 / 底色高度
 *   全部用同一个值）。本文件的 `glassBlurOptions(bandH, …)` 会据此反推元素底边。
 *
 *   ★★曲线**没有满半径平台**（2026-11-05 用户第五次反馈后定稿）：
 *     之前平台占到元素底边的 52%，那段在分类页是 0→195px 的恒定模糊，眼睛读到的就是
 *     "一块均匀的磨砂"，所以用户说"没有平滑渐变"。现在从 y=0 就开始按 smootherstep 衰减，
 *     整条曲线只有一个连续斜率、中段没有任何恒定块。
 *     代价是标题栏背后的模糊变弱（分类页标题中线约 14vp / 上限 20vp）——
 *     这是用户明确接受的取舍，❌ 不要再把平台加回来。
 *   `linearGradientBlur` 的 fractionStops 与 `linearGradient` 的 colors 一样，相邻 stop 之间
 *   只做**线性插值、不做缓动** —— 曲线里只要有斜率突变，那道接缝就会在真机上显形。
 *   也正因如此，fractionStops 的位置必须**严格递增**，不能出现重复位置（平台 stop 会被 SDK 钳掉）。
 */

/** 最大模糊半径（vp）。2026-11-05 用户要求「整体低一些」：26 → 20。 */
export const GLASS_RADIUS_VP: number = 20;

/** 玻璃底边比「最后一个头部元素」低多少（vp）。各页 bandH 的末尾都要加这一段。 */
export const GLASS_TAIL_VP: number = 18;

/** 模糊归零点比「元素底边」低多少（vp）：18 落在玻璃内、30 落在玻璃下方。 */
export const GLASS_FADE_EXTRA_VP: number = 48;

/**
 * 模糊强度沿高度的剩余量：`v(u) = 1 - smootherstep(u)`，u ∈ [0,1]。
 * u=0 → 1（满半径）、u=1 → 0；两端导数为 0，采样成折线后不会产生可见的斜率断点。
 */
export function glassBlurFade(u: number): number {
  const t: number = u < 0 ? 0 : (u > 1 ? 1 : u);
  return 1 - (6 * t * t * t * t * t - 15 * t * t * t * t + 10 * t * t * t);
}

/**
 * 生成 `linearGradientBlur` 的 options。
 * `FractionStop = [模糊程度 0~1, 位置 0~1]`，位置是相对**容器自身高度**。
 *
 * @param bandH      玻璃高度（vp，含状态栏）。按约定 = safeTop + 元素高度 + GLASS_TAIL_VP
 * @param containerH 滚动容器高度（vp），通常取 winHeight
 */
export function glassBlurOptions(bandH: number, containerH: number): LinearGradientBlurOptions {
  const h: number = containerH > 1 ? containerH : 800;
  const elemBottom: number = Math.max(1, bandH - GLASS_TAIL_VP);
  // 无平台：从 y=0 一路 smootherstep 到「元素底边 + 48vp」
  let endU: number = (elemBottom + GLASS_FADE_EXTRA_VP) / h;
  if (endU > 0.95) {
    endU = 0.95;
  }
  if (endU < 0.02) {
    endU = 0.02;
  }
  return {
    fractionStops: [
      [glassBlurFade(0), 0],
      [glassBlurFade(0.12), endU * 0.12],
      [glassBlurFade(0.30), endU * 0.30],
      [glassBlurFade(0.50), endU * 0.50],
      [glassBlurFade(0.70), endU * 0.70],
      [glassBlurFade(0.88), endU * 0.88],
      [0, endU]
    ],
    direction: GradientDirection.Bottom
  };
}
