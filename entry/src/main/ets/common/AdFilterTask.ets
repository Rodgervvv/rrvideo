import { AdFilter, AdFilterResult } from './AdFilter';

/**
 * AdFilter 的 TaskPool 并发壳（2026-10-18）。
 *
 * 为什么单独放文件：@Concurrent 函数不能访问闭包，且要求是模块级普通函数；
 * 放在 Player.ets 里虽然能编译，但与页面生命周期/import 耦合，后续容易误加 this。
 *
 * 只接受纯字符串入参，返回 JSON 字符串；主线程 parse 成 AdFilterResult 后
 * 只读其字段（AdRange[] 的字段名与 JSON 一致），不依赖类方法。
 */
@Concurrent
export function filterAdConcurrent(text: string, baseUrl: string): string {
  const r: AdFilterResult = AdFilter.filter(text, baseUrl);
  return JSON.stringify(r);
}
