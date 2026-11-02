/**
 * 全局导航栈单例。
 *
 * 为什么用单例：Navigation 组件与各页面必须共用同一个 NavPathStack 实例。
 * 相比 @Provide/@Consume 需要在 9 个页面各写一次注入声明，单例让任意页面
 * 直接 `NavStack.push('Detail', p)` 即可，改动面最小。
 */

/** 无参数页面的占位参数（NavPathStack 的 param 为必填） */
export class NavEmpty {
}

export class NavStack {
  private static stack: NavPathStack | null = null;

  static init(): NavPathStack {
    if (NavStack.stack === null) {
      NavStack.stack = new NavPathStack();
    }
    return NavStack.stack;
  }

  /** 推入带参页面（替代 router.pushUrl） */
  static push(name: string, param: Object): void {
    NavStack.init().pushPathByName(name, param);
  }

  /** 推入无参页面 */
  static pushPage(name: string): void {
    NavStack.init().pushPathByName(name, new NavEmpty());
  }

  /** 返回上一页（替代 router.back） */
  static pop(): void {
    NavStack.init().pop();
  }

  /** 栈深 */
  static size(): number {
    return NavStack.init().size();
  }
}
