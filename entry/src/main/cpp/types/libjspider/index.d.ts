/**
 * QuickJS 蜘蛛引擎（原生模块）。所有 eval 在独立 JS 线程执行，
 * 结果与请求均通过回调投递回 ArkTS 主线程。
 */

/** 请求宿主发起一次 HTTP（reqJson: {url, method?, headers?, body?, timeout?, charset?, buffer?}） */
export type HttpSink = (id: string, reqJson: string) => void;
/** 日志（level: debug|info|warn|error） */
export type LogSink = (level: string, msg: string) => void;
/** 一次脚本执行结束；resultJson 形如 {"ok":true,"value":...} 或 {"ok":false,"error":"..."} */
export type DoneSink = (taskId: string, resultJson: string) => void;

export const configure: (filesDir: string, cacheDir: string) => boolean;
export const setSinks: (onHttp: HttpSink, onLog: LogSink, onDone: DoneSink) => boolean;
export const evalAsync: (code: string, filename: string) => string;
export const resolveHttp: (id: string, respJson: string) => boolean;
export const interrupt: () => boolean;
export const reset: () => boolean;
