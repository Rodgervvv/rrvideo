/**
 * 本机局域网 IPv4 探测（从 CastProxy.detectLanIp 提取，供 AdProxy 复用）。
 *
 * 用途：AdProxy 原本绑 `127.0.0.1`，真机 AVPlayer 对该回环媒体源一律报
 * `CONTAINER_ERR-unsupport interface`；改绑局域网地址是唯一还没试过的变量
 * （CastProxy 用同样的机制给电视供流一直是通的）。
 */

import { connection } from '@kit.NetworkKit';
import { Logger } from './Logger';

const TAG: string = 'LanIp';

/** 是否 RFC1918 私有 IPv4（10/8、172.16/12、192.168/16） */
export function isPrivateV4(addr: string): boolean {
  if (addr.length === 0 || addr.indexOf(':') >= 0) {
    return false;
  }
  if (addr.startsWith('192.168.') || addr.startsWith('10.')) {
    return true;
  }
  const parts = addr.split('.');
  if (parts.length === 4 && parts[0] === '172') {
    const n = parseInt(parts[1], 10);
    return !isNaN(n) && n >= 16 && n <= 31;
  }
  return false;
}

/** 默认网络上的第一个私有 IPv4；取不到返回空串 */
export function lanIpv4(): string {
  try {
    const handle = connection.getDefaultNetSync();
    const props = connection.getConnectionPropertiesSync(handle);
    const list = props.linkAddresses;
    for (let i = 0; i < list.length; i++) {
      const a = list[i].address.address;
      if (isPrivateV4(a)) {
        return a;
      }
    }
  } catch (e) {
    Logger.error(TAG, `lan ip: ${(e as Error).message}`);
  }
  return '';
}
