// 海报图组件：加载完成渐显 + 微光扫过占位 + 失败降级图标（全 App 图片位统一）。
// 性能要点：
//  1) @Reusable——列表滚动时复用组件实例与底层渲染节点，避免反复创建销毁；
//  2) 扫光用 translate（合成器属性，不触发布局）且延迟 400ms 启动——缓存图秒加载时根本不起动画；
//  3) 呼吸动画仅在"扫光进行中"开启（iterations:-1），加载完成/失败即收敛为单次，绝不留常驻动画；
//  4) 失败后停掉一切动画只留静态灰块。
//
// 可靠性（实测：单张海报平均 ~1s，且部分图床会「连接被重置」）：
//  5) 失败先**退避重试**（瞬时抖动重试通常能成）；
//  6) 重试仍失败则依次尝试 `alts` 里的**其它源海报**——聚合首页同一部剧有多个源，
//     一个源的图床挂了可以换另一个源的，这是聚合模式独有的兜底机会。
import { PosterCache } from '../common/PosterCache';
import { Logger } from '../common/Logger';

const MAX_RETRY: number = 2;

/**
 * 低清判定阈值：**源像素 / 实际绘制像素** 的最小可接受比。
 * 取 0.62（两边都是 px，同单位）：
 *   270×405（采集站常态）在 1080px 宽屏 → 0.25   → 判低清
 *   540×810（豆瓣 m_ratio） 在 1080px 宽屏 → 0.50   → 判低清（放大 2× 必糊）
 *   1080×1620（豆瓣 l_ratio）在 1080px 屏  → 1.00   → 不判
 *   1080×1620 在 1260px 旗舰               → 0.857  → 不判
 * 低于 0.62 即至少被放大 1.6 倍，全屏下肉眼可辨。
 */
const LOW_RES_RATIO: number = 0.62;

@Reusable
@Component
export struct PosterImage {
  @Prop @Watch('onUrlChange') url: string = '';
  @Prop radius: number = 0;
  /**
   * 全屏海报（首屏横幅）模式：占位不用"卡片底 + 硬扫光条"（大海报上很廉价），
   * 改为 **深色媒体底色 + 极淡慢呼吸**；同时不显示失败降级图标（全屏放大很难看）。
   */
  @Prop fullscreen: boolean = false;
  @Prop fallbackSize: number = 34;
  /** 备选海报（其它源的同一部剧）；按顺序尝试，最多取 3 个 */
  @Prop alts: string[] = [];
  /** 填充方式：网格卡片用默认 Cover；全屏 Hero 横屏图配模糊衬底时传 Contain */
  @Prop fit: ImageFit = ImageFit.Cover;
  /**
   * 前景层模式（横屏适配）：占位/底色**全透明**，只显示图片本身——
   * Contain 的留白区要露出底层的模糊衬底，不能被 #14141B 底盖住。
   */
  @Prop clearBg: boolean = false;
  /**
   * 加载完成回调：上报**逻辑地址 + 原始像素尺寸**（w/h，px）。
   * 用途：横竖屏比例适配——横屏海报（w > h）在全屏竖屏容器里 Cover 会被巨幅放大发虚，
   * 调用方据此切到"模糊衬底 + Contain 完整呈现"。不需要时无需传（空实现）。
   */
  onLoadedSize: (url: string, w: number, h: number) => void = (url: string, w: number, h: number): void => {
    url = url;
    w = w;
    h = h;
  };
  /**
   * 是否上报「这张图偏小、放大后发虚」。默认关闭：
   * 网格卡片是 110vp 的小图，源站 270 宽绰绰有余，判定没有意义还多一次计算。
   * 只有首屏全屏大图（HomeView 的 Hero）需要打开。
   */
  @Prop reportLowRes: boolean = false;
  /**
   * 低清上报（加载完成且判定为偏小时触发，同一个 url 只报一次）。
   * 调用方据此决定是否去补高清封面。
   */
  onLowRes: (url: string) => void = (url: string): void => {
    url = url;
  };
  @State loaded: boolean = false;
  @State failed: boolean = false;
  @State sweep: boolean = false;   // 扫光进行中（延迟启动；加载完成/失败即停）
  @State imgUrl: string = '';      // 实际交给 Image 的地址（重试/换源时会变）
  // ★分支翻转位：url 变化时用它强制重建 Image 组件（详见 resetForNewUrl 注释）
  @State imgBranch: boolean = false;
  private sweepTimer: number = -1;
  private retryTimer: number = -1;
  private revealTimer: number = -1;
  private retry: number = 0;
  private altIdx: number = 0;
  private lowResReported: boolean = false; // 同一 url 只上报一次低清

  /**
   * 统一"来源变化"处理（url 热更新 / 复用重挂载）：重置加载状态并强制重建 Image 组件。
   *
   * 为什么要重建（2026-10-15 修复，勿"优化"掉）：
   *   Image 的 src 从"上一张地址"原地更新为"新地址"时，加载完成回调不会到达 →
   *   loaded 永远为 false（图片卡在 opacity 0）且页面内刷新不恢复。
   *   触发场景：收藏/历史卡片数据重排序后（播放新剧把条目提至首位、取消收藏等），
   *   整排缩略图消失；而"全新组件实例"（冷启动 / 重进页面）总能正常显示。
   *   故这里翻转 imgBranch，把"src 更新"转成"带新 src 的全新 Image 挂载"（已验证可靠的路径）。
   */
  private resetForNewUrl(): void {
    this.stopTimers();
    this.loaded = false;
    this.failed = false;
    this.retry = 0;
    this.altIdx = 0;
    this.lowResReported = false;
    this.applyUrl(this.url); // ★先写好 imgUrl，再翻分支（顺序见 setImg 注释）
    this.armSweep();
  }

  /**
   * 低清判定：源像素相对**实际绘制像素**是否偏小。
   *
   * ★必须按 `fit` 分叉才是数学正确的：
   *   Cover   scale = max(cw/w, ch/h) → 实际像素比 = 1/scale = min(w/cw, h/ch)
   *   Contain scale = min(cw/w, ch/h) → 实际像素比 = 1/scale = max(w/cw, h/ch)
   * 用单一公式的后果：1920×1080 横图在竖屏 Contain 下被误判低清（实际 1:1 呈现）。
   *
   * 判定输入不可用时一律返回 false（宁可漏判，不可误判 —— 误判会导致本来清晰的图被反复请求）。
   */
  private isLowRes(w: number, h: number, cw: number, ch: number): boolean {
    if (!this.reportLowRes) {
      return false;
    }
    if (w <= 0 || h <= 0 || cw <= 1 || ch <= 1) {
      return false;
    }
    const sx = w / cw;
    const sy = h / ch;
    const ratio = this.fit === ImageFit.Contain ? Math.max(sx, sy) : Math.min(sx, sy);
    return ratio < LOW_RES_RATIO;
  }

  /**
   * 重新武装"延迟扫光"。
   * ★onAppear 只在组件**首次**出现时触发；LazyForEach 复用 / url 变化时不会再次触发，
   *   所以必须在 resetForNewUrl 里手动重挂——否则换分类后新海报既没图、也没"加载中"动画。
   */
  private armSweep(): void {
    if (this.sweepTimer >= 0) {
      clearTimeout(this.sweepTimer);
      this.sweepTimer = -1;
    }
    this.sweep = false;
    this.sweepTimer = setTimeout(() => {
      this.sweepTimer = -1;
      if (!this.loaded && !this.failed) {
        this.sweep = true;
      }
    }, 400);
    // 兜底：若 onComplete 始终不触发（复用路径的 src 热更新），12s 后收敛扫光，
    // 避免常驻动画（图片本身已靠"始终渲染"显示，不依赖此标志）。
    if (this.revealTimer >= 0) {
      clearTimeout(this.revealTimer);
    }
    this.revealTimer = setTimeout(() => {
      this.revealTimer = -1;
      this.loaded = true;
      this.stopSweep();
    }, 12000);
  }

  // 复用回调：实例被回收再挂到新数据上时，必须清掉上一张图的加载结果与定时器
  // ★同样必须延迟：@Reusable 的复用回调会**在父组件渲染过程中**触发，
  //   同步写 @State 会报 "State variable has changed during render! Application error!"
  //   （真机 2026-10-16 实测：首屏 ForEach 换片单时必现）。
  //
  // ★★url 显式回填（2026-10-17 新增，修"名称对、海报错"）：
  //   本组件的 url 是 @Prop，而**框架在复用路径上是否会把新构造参数写回子组件 @Prop 并无保证**
  //   （@Watch 在复用路径也可能不触发）；一旦不写入，this.url 就停在上一个条目的海报上
  //   → 症状正是"**卡片名字是对的、海报是上一个节目的**"（名字来自 MovieCard 自己的回填）。
  //   这里用 params 里的新 url 做**幂等**回填：框架若已更新过，赋值是空操作；若没更新，这一步即修复。
  //   两种时序都正确 —— 因此**不要**因为"通常不会走到"而删掉它。
  aboutToReuse(params: Record<string, Object>): void {
    const raw = params['url'];
    const next = raw !== undefined ? raw as string : '';
    if (raw !== undefined && next !== this.url) {
      // 只在"框架没同步"这条异常路径上打日志，便于真机核对（正常情况下零噪声）
      Logger.info('PosterImage', `reuse url backfill: prop=${this.url} param=${next}`);
    }
    setTimeout(() => {
      // 回填也放在宏任务里：复用回调处于父组件渲染帧内，同步写状态同样会踩渲染期报错
      if (raw !== undefined && this.url !== next) {
        this.url = next;
      }
      this.resetForNewUrl();
    }, 0);
  }

  aboutToAppear(): void {
    this.applyUrl(this.url);
  }

  onUrlChange(): void {
    // ★@Watch 可能落在父组件的渲染帧里：此时同步写 @State（imgUrl/imgBranch/loaded…）
    //   会触发 ArkUI 的 "State variable has changed during render! Application error!"，
    //   表现为系统弹"如有界面异常，请重新打开应用"（真机实测 2026-10-16）。
    //   挪到下一个宏任务，语义不变（下一帧应用新地址），但不会踩渲染期。
    setTimeout(() => {
      this.resetForNewUrl();
    }, 0);
  }

  /**
   * 优先走磁盘缓存（命中即瞬时显示）；未命中则用网络地址先显示，
   * 同时后台落盘，供下次进入秒开。
   */
  private applyUrl(u: string): void {
    if (u.length === 0) {
      this.setImg('');
      return;
    }
    const cached = PosterCache.hit(u);
    if (cached.length > 0) {
      this.setImg(cached);
      return;
    }
    PosterCache.fetch(u);
    this.setImg(u);
  }

  /**
   * 换图（统一入口）：**先写 imgUrl，再翻转 imgBranch**。
   *
   * ★顺序不能反（2026-10-16 修复，勿"优化"）：
   *   若先翻分支再改 imgUrl，新挂载的 Image 会先拿到**旧 url**，紧接着被"原地热更新"成新 url
   *   → 又落回"src 热更新时 onComplete 不触发、图卡在 opacity 0"的老坑
   *   （症状：切换分类/筛选后部分海报不显示，且无加载中动画）。
   *   先写好 imgUrl，翻分支后新 Image 以**正确的 url 一次性挂载**，走的是已验证可靠的路径。
   */
  private setImg(next: string): void {
    this.imgUrl = next;
    this.imgBranch = !this.imgBranch;
  }

  private stopTimers(): void {
    if (this.sweepTimer >= 0) {
      clearTimeout(this.sweepTimer);
      this.sweepTimer = -1;
    }
    if (this.retryTimer >= 0) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
    if (this.revealTimer >= 0) {
      clearTimeout(this.revealTimer);
      this.revealTimer = -1;
    }
    this.sweep = false;
  }

  private stopSweep(): void {
    if (this.sweepTimer >= 0) {
      clearTimeout(this.sweepTimer);
      this.sweepTimer = -1;
    }
    this.sweep = false;
  }

  aboutToDisappear(): void {
    this.stopTimers();
  }

  /** 失败处理：先退避重试，再换其它源的海报，最后才认输 */
  private handleError(): void {
    if (this.retry < MAX_RETRY) {
      this.retry++;
      const n = this.retry;
      // 退避重试：用查询参数强制走一次新请求（这些图床不校验查询参数）
      this.retryTimer = setTimeout(() => {
        this.retryTimer = -1;
        const sep = this.url.indexOf('?') >= 0 ? '&' : '?';
        this.setImg(`${this.url}${sep}_r=${n}`);
      }, 500 * n);
      return;
    }
    // 换下一个备选海报（最多 3 个）
    if (this.altIdx < this.alts.length && this.altIdx < 3) {
      const next = this.alts[this.altIdx];
      this.altIdx++;
      if (next.length > 0 && next !== this.imgUrl) {
        this.retry = 0;
        this.applyUrl(next); // 备选也优先走磁盘缓存
        return;
      }
    }
    this.failed = true;
    this.stopSweep();
  }

  // 仅当扫光真正进行中才循环播放呼吸动画
  private breathing(): boolean {
    return this.sweep && !this.loaded && !this.failed;
  }

  build() {
    Stack() {
      // 占位：呼吸底 +（失败时）降级图标；失败后动画停止只留静态块
      Column() {
        if (this.failed && !this.fullscreen) {
          // ★占位图（2026-10-17 换）：原先用 ic_movie —— 它是"圆角矩形里挖掉一个三角形"，
          //   在"海报没加载出来"的语境下会被误读成可点击的播放键。
          //   换成 ic_poster_ph：「海报框 + 山峦 + 太阳」＝图片缺省的通用隐喻，
          //   只表达"这里本该有一张图"，不暗示任何可点击行为；多档字号下都清晰。
          Image($r('app.media.ic_poster_ph'))
            .width(this.fallbackSize)
            .height(this.fallbackSize)
            .fillColor($r('app.color.tv_text_faint'))
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.clearBg ? Color.Transparent
        : (this.fullscreen ? '#14141B' : $r('app.color.tv_bg_card')))
      .opacity(this.failed ? 1 : (this.breathing() ? (this.fullscreen ? 0.72 : 0.55) : 0.9))
      .animation({
        duration: this.fullscreen ? 1700 : 900,
        curve: Curve.EaseInOut,
        iterations: this.breathing() ? -1 : 1,
        playMode: PlayMode.Alternate
      })

      // 扫光条：translate 合成器动画（margin 会每帧触发布局，禁用）。
      // ★全屏模式不显示扫光条——小卡片上的扫光在大海报上观感廉价（用户反馈）。
      if (!this.loaded && !this.failed && !this.fullscreen) {
        Row()
          .width(56)
          .height('100%')
          .linearGradient({
            angle: 90,
            colors: [['#00000000', 0], ['#2EFFFFFF', 0.5], ['#00000000', 1]]
          })
          .translate({ x: this.sweep ? 420 : -70 })
          .animation({ duration: 1400, curve: Curve.Linear, iterations: -1, playMode: PlayMode.Alternate })
      }

      // ★双分支镜像：两个分支内容完全相同，靠 imgBranch 翻转来"卸载旧 Image / 挂载新 Image"。
      //   必须保留两个分支（不要合并成单个 Image）——这是 url 变化时强制重建的机制，
      //   原理与现象见 resetForNewUrl() 的注释。
      if (this.imgBranch) {
        this.ImageBody()
      } else {
        this.ImageBody()
      }
    }
    .clip(true)
    .borderRadius(this.radius)
    .backgroundColor(this.clearBg ? Color.Transparent
      : (this.fullscreen ? '#14141B' : $r('app.color.tv_bg_card')))
    .onAppear(() => {
      // 延迟启动扫光：缓存图秒加载时根本不起动画
      this.armSweep();
    })
  }

  // Image 主体（由上面的双分支引用；两个分支共享同一实现，本身无逻辑差异）
  @Builder
  ImageBody() {
    Image(this.imgUrl)
      .width('100%')
      .height('100%')
      .objectFit(this.fit)
      .autoResize(true)
      .interpolation(ImageInterpolation.Medium)
      // ★不再用 loaded 控制 opacity（2026-10-16 修复，勿改回）：
      //   Image 的 src 在**复用组件**上原地热更新时，onComplete 可能**永远不触发**
      //   （旧首页 MovieCard 是 @Reusable，切分类触发复用即命中；聚合首页 SeriesCard
      //    非 @Reusable，每次全新挂载所以一直正常 —— 这就是"只有非聚合态出问题"的原因）。
      //   若靠 loaded 才显示，图会永远隐形（症状：海报不显示且无加载动画）。
      //   改为**始终渲染**：未加载完时 Image 本身是透明的，占位/扫光自然透出；
      //   加载完成即覆盖占位；失败时透明，露出底层降级图标。
      .opacity(this.failed ? 0 : 1)
      // ★★渲染期保护（2026-10-17 真机复现并修复，勿改回同步写法）：
      //   磁盘缓存命中时 Image 会在**同一渲染帧内**同步解码完成并回调 onComplete，
      //   此刻直接写 @State（loaded/sweep）即报
      //   "FIX THIS APPLICATION ERROR: @Component 'PosterImage': State variable 'loaded' has changed
      //    during render!"，并连带 "New UINode objects added to update queue while re-render"。
      //   真机证据：往返滚动触发 @Reusable 复用后，`MovieCard: reuse:` 之后 **5ms 内必现**该报错
      //   （第三十三批只处理了 onUrlChange / aboutToReuse / alts / @Prop 数组 四个源头，**漏了这一路**）。
      //   修法：整块挪到下一个宏任务 —— loaded 已**不控制可见性**（图片始终渲染），
      //   它只用于"收扫光 / 停呼吸"，延迟一帧无任何观感影响。
      .onComplete((ev) => {
        const w = ev !== undefined ? ev.width : 0;
        const h = ev !== undefined ? ev.height : 0;
        const cw = ev !== undefined ? ev.componentWidth : 0;
        const ch = ev !== undefined ? ev.componentHeight : 0;
        const u = this.url; // 固化当时的逻辑地址，避免延后执行时 url 已换代
        const low = this.isLowRes(w, h, cw, ch);
        setTimeout(() => {
          this.loaded = true;
          this.stopSweep();
          if (w > 0 && h > 0) {
            this.onLoadedSize(u, w, h);
          }
          if (low && !this.lowResReported) {
            this.lowResReported = true;
            Logger.info('PosterImage',
              `low-res w=${w} cw=${cw} ratio=${cw > 0 ? (w / cw).toFixed(2) : '?'} ${u.substring(0, 72)}`);
            this.onLowRes(u);
          }
        }, 0);
      })
      // ★同理：onError 也可能落在渲染期，而 handleError() 内部会写 failed/sweep/imgUrl/imgBranch
      .onError(() => {
        setTimeout(() => {
          this.handleError();
        }, 0);
      })
  }
}
