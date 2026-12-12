/**
 * 网格列数（响应式断点）。
 *
 * 原先 HomeView.gridColumns() 与 Search.gridColumns() 各写了一份完全相同的实现，
 * 这里提取为单一来源，新增页面直接复用。
 */
export class GridLayout {
  /** 手机 3 列 / ≥720vp 4 列 / ≥1000vp 6 列 */
  static columns(winWidth: number): string {
    if (winWidth >= 1000) {
      return '1fr 1fr 1fr 1fr 1fr 1fr';
    }
    if (winWidth >= 720) {
      return '1fr 1fr 1fr 1fr';
    }
    return '1fr 1fr 1fr';
  }
}
