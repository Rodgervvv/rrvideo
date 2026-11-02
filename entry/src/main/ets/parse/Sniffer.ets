import web_webview from '@ohos.web.webview';

/**
 * §3.6 ArkWeb 网页嗅探解析（影视仓 ParseJobNew 的机制移植）：
 * type 0 网页解析器（`jx: url + 播放页`）需要真实浏览器环境跑完解析页的 JS，
 * 从页面发出的网络请求里嗅探出视频直链。
 *
 * 约束与实现：
 * - ArkWeb 的 Web 组件必须挂在 UI 树上才有加载行为 → 宿主（Player）把它渲染在**屏幕外**
 *   （2×2 + 越界 position），平时 target 为空串、组件不渲染，零开销；
 * - onLoadIntercept 捕获页面发出的全部资源请求，命中视频特征即回调 onHit；
 * - ⚠️ 已知风险（spike 未完全覆盖）：后台 Web 的可见性/内存限制在部分系统版本上可能
 *   抑制渲染进程 → 表现为嗅探超时。真机验证时若全部超时，优先排查这一点
 *   （后备方案：宿主侧给 Web 一个 1px 可见位置而不是屏幕外）。
 * - 超时（15s）由宿主管；嗅探失败由宿主回退"提示 + 换源"。
 */

const VIDEO_URL_RE: RegExp = /\.(m3u8|mp4|mkv|ts|flv|avi|mov|wmv|rmvb|mpd)([?#]|$)/i;

@Component
export struct SnifferView {
  /** 待嗅探的解析页地址；空串 = 空闲（不渲染 Web） */
  @Prop @Watch('onTargetChange') target: string = '';
  /** 嗅探命中回调（同一目标只回调一次） */
  onHit: (url: string) => void = () => {};
  private controller: web_webview.WebviewController = new web_webview.WebviewController();
  private lastHit: string = '';

  private onTargetChange(): void {
    if (this.target.length === 0) {
      this.lastHit = '';
    }
  }

  build() {
    if (this.target.length > 0) {
      Web({ src: this.target, controller: this.controller })
        .width(2)
        .height(2)
        .position({ x: -2000, y: -2000 }) // 屏幕外：不遮挡、不可见，但 Web 正常加载
        .hitTestBehavior(HitTestMode.None)
        .javaScriptAccess(true)
        .onControllerAttached(() => {
          this.lastHit = '';
        })
        .onLoadIntercept((event: OnLoadInterceptEvent) => {
          if (this.target.length === 0) {
            return false;
          }
          const url = event.data.getRequestUrl();
          // 解析页自身与协议内部请求不判
          if (url === this.target || url.indexOf('about:') === 0 || url.indexOf('data:') === 0
            || url.indexOf('devtools') >= 0) {
            return false;
          }
          if (VIDEO_URL_RE.test(url) && url !== this.lastHit) {
            this.lastHit = url;
            this.onHit(url);
          }
          return false; // 只嗅探，不拦截
        })
    }
  }
}
