import hilog from '@ohos.hilog';

// hilog 用户域有效范围 0x0000-0xFFFF，超出范围的日志会被静默丢弃
const DOMAIN: number = 0x5456;

export class Logger {
  static info(tag: string, msg: string): void {
    hilog.info(DOMAIN, tag, '%{public}s', msg);
  }

  static error(tag: string, msg: string): void {
    hilog.error(DOMAIN, tag, '%{public}s', msg);
  }
}
