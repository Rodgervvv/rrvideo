/**
 * 通用 IDataSource：配合 LazyForEach 使用。
 *
 * 为什么需要它：ForEach 会在首次渲染时构建全部子组件，长列表（首页网格、收藏/历史）
 * 随翻页累积后首帧构建变慢、内存升高，且 cachedCount 对 ForEach 基本无效。
 * LazyForEach + IDataSource 只构建可视区与 cachedCount 范围内的条目，是鸿蒙长列表的标准做法。
 */
export class ArrayDataSource<T> implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private items: T[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): T {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  /** 全量替换：通知整表重载 */
  replaceAll(list: T[]): void {
    this.items = list;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  /** 追加：只通知新增区间，避免整表重建（翻页追加的关键优化） */
  append(list: T[]): void {
    if (list.length === 0) {
      return;
    }
    const start = this.items.length;
    this.items = this.items.concat(list);
    // 逐条通知新增索引（onDataAdd 为当前非废弃接口，LazyForEach 据此增量构建）
    for (let n = 0; n < list.length; n++) {
      const idx = start + n;
      for (let i = 0; i < this.listeners.length; i++) {
        this.listeners[i].onDataAdd(idx);
      }
    }
  }

  /** 清空 */
  clear(): void {
    if (this.items.length === 0) {
      return;
    }
    this.items = [];
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}
