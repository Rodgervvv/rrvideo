// 跨边界取值兜底：路由参数与原生回调带回来的值可能是 undefined 或非字符串，
// 直接读 .length 会抛 TypeError 并让应用整体退出（Detail.ets:189 曾因此崩溃）。
export class Safe {
  static str(v: string | undefined | null): string {
    if (v === undefined || v === null) {
      return '';
    }
    if (typeof v === 'string') {
      return v as string;
    }
    return `${v}`;
  }

  /** 宽松入参检测：跨边界字段是否仍为字符串 */
  static isStr(v: string | undefined | null): boolean {
    return typeof v === 'string';
  }

  static num(v: number | undefined | null, dft: number = 0): number {
    if (typeof v === 'number' && !isNaN(v as number)) {
      return v as number;
    }
    return dft;
  }

  /** 异常转可展示文案：优先 message，其次字符串化，兜底默认值 */
  static errMsg(e: Object | undefined | null, dft: string = '未知错误'): string {
    if (e === undefined || e === null) {
      return dft;
    }
    const msg = (e as Error).message as string | undefined;
    if (typeof msg === 'string' && msg.length > 0) {
      return msg;
    }
    const s = `${e}`;
    if (s.length === 0 || s === 'undefined' || s === 'null' || s === '[object Object]') {
      return dft;
    }
    return s;
  }
}
