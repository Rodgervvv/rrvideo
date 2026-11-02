import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { Logger } from '../common/Logger';
import { CastDevice } from './CastTypes';

const TAG: string = 'Ssdp';
const SSDP_ADDR: string = '239.255.255.250';
const SSDP_PORT: number = 1900;
// 只要 MediaRenderer（DMR）设备
const ST_MR: string = 'urn:schemas-upnp-org:device:MediaRenderer:1';
// 部分电视只应答 rootdevice / ssdp:all，补发这两个 ST 提高命中率
const ST_ROOT: string = 'upnp:rootdevice';
const ST_ALL: string = 'ssdp:all';

/**
 * SSDP 设备发现：MulticastSocket 发 M-SEARCH，收集响应。
 * 仅负责"发现候选设备"（含 LOCATION），设备名与服务地址由 DlnaDevice 解析。
 */
export class SsdpDiscovery {
  private sock: socket.MulticastSocket | null = null;
  private seen: Map<string, boolean> = new Map<string, boolean>();
  private timers: number[] = [];
  private active: boolean = false;
  private onFound: (d: CastDevice) => void = () => {};

  isActive(): boolean {
    return this.active;
  }

  // 开始搜索：onFound 每发现一个新设备回调一次；durationMs 后自动停止
  async start(onFound: (d: CastDevice) => void, durationMs: number = 6000): Promise<void> {
    await this.stop();
    this.active = true;
    this.seen.clear();
    this.onFound = onFound;
    const sock = socket.constructMulticastSocketInstance();
    this.sock = sock;
    const bindAddr: socket.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
    try {
      await sock.bind(bindAddr);
      Logger.info(TAG, 'bind ok');
    } catch (e) {
      const be = e as BusinessError;
      Logger.error(TAG, `bind fail code=${be.code} msg=${be.message}`);
      this.sock = null;
      throw e as Error;
    }
    // 组播成员必须在 send 之前加入。
    // 不同 OHOS 版本对 NetAddress 参数组合校验不同（2301022 Invalid argument），
    // 依次尝试多种组合，取第一个成功的。
    const variants: socket.NetAddress[] = [
      { address: SSDP_ADDR, port: SSDP_PORT, family: 1 },
      { address: SSDP_ADDR, port: SSDP_PORT },
      { address: SSDP_ADDR, port: 0, family: 1 },
      { address: SSDP_ADDR, port: 0 },
      { address: SSDP_ADDR, family: 1 },
      { address: SSDP_ADDR }
    ];
    let joined = false;
    for (let i = 0; i < variants.length; i++) {
      try {
        await sock.addMembership(variants[i]);
        Logger.info(TAG, `addMembership ok (variant ${i})`);
        joined = true;
        break;
      } catch (e) {
        const be = e as BusinessError;
        Logger.info(TAG, `addMembership variant ${i} fail code=${be.code}`);
      }
    }
    // 关键：M-SEARCH 的响应是"单播"回到本 socket 的临时端口的，
    // 不加入组播组也能收——系统投屏服务常驻占用 SSDP 组（2301098 Address in use），
    // 因此加入失败不作为致命错误，继续发送搜索。
    if (!joined) {
      Logger.info(TAG, 'multicast join unavailable, fallback to unicast-response mode');
    }
    sock.on('message', (info: socket.SocketMessageInfo) => {
      this.onMessage(info);
    });
    sock.on('error', (e: BusinessError) => {
      Logger.error(TAG, `socket error: ${e.message}`);
    });
    Logger.info(TAG, 'M-SEARCH start');
    // 三个 ST 错开发送 + 一轮重发（UDP 可能丢包；有些电视只应答其中某个 ST）
    await this.sendSearch(ST_MR);
    this.timers.push(setTimeout(() => {
      this.sendSearch(ST_ROOT).catch((e: Error) => {
        Logger.error(TAG, `resend: ${e.message}`);
      });
    }, 400));
    this.timers.push(setTimeout(() => {
      this.sendSearch(ST_ALL).catch((e: Error) => {
        Logger.error(TAG, `resend: ${e.message}`);
      });
    }, 800));
    this.timers.push(setTimeout(() => {
      this.sendSearch(ST_MR).catch((e: Error) => {
        Logger.error(TAG, `resend: ${e.message}`);
      });
    }, 1600));
    this.timers.push(setTimeout(() => {
      this.stop().catch((e: Error) => {
        Logger.error(TAG, `auto stop: ${e.message}`);
      });
    }, durationMs));
  }

  async stop(): Promise<void> {
    this.active = false;
    for (const t of this.timers) {
      clearTimeout(t);
    }
    this.timers = [];
    const sock = this.sock;
    this.sock = null;
    if (sock !== null) {
      try {
        sock.off('message');
        await sock.close();
      } catch (e) {
        Logger.error(TAG, `close: ${(e as Error).message}`);
      }
    }
  }

  private async sendSearch(st: string): Promise<void> {
    const sock = this.sock;
    if (sock === null) {
      return;
    }
    const msg: string = 'M-SEARCH * HTTP/1.1\r\n' +
      `HOST: ${SSDP_ADDR}:${SSDP_PORT}\r\n` +
      'MAN: "ssdp:discover"\r\n' +
      'MX: 2\r\n' +
      `ST: ${st}\r\n` +
      '\r\n';
    const target: socket.NetAddress = { address: SSDP_ADDR, port: SSDP_PORT, family: 1 };
    try {
      await sock.send({ data: msg, address: target });
      Logger.info(TAG, 'M-SEARCH sent');
    } catch (e) {
      const be = e as BusinessError;
      Logger.error(TAG, `send fail code=${be.code} msg=${be.message}`);
      throw e as Error;
    }
  }

  private onMessage(info: socket.SocketMessageInfo): void {
    if (!this.active) {
      return;
    }
    try {
      const addr = info.remoteInfo.address;
      // 只认 IPv4 私网响应（组播走错网卡时可能是蜂窝/VPN 地址）
      if (!SsdpDiscovery.isPrivateV4(addr)) {
        return;
      }
      const text = SsdpDiscovery.decode(info.message);
      if (text.indexOf('200 OK') < 0) {
        return;
      }
      const usn = SsdpDiscovery.header(text, 'USN');
      const location = SsdpDiscovery.header(text, 'LOCATION');
      if (location.length === 0) {
        return;
      }
      const st = SsdpDiscovery.header(text, 'ST');
      // ssdp:all 会带回路由器/打印机等全部设备：只收 DMR / rootdevice（rootdevice
      // 的描述文档里才看得到内嵌 DMR，交给 DlnaDevice 最终校验）
      if (st.length > 0 && st.indexOf('MediaRenderer') < 0 && st !== ST_ROOT) {
        return;
      }
      // 同一设备对多个 ST 的响应 USN 后缀不同，按 uuid 前缀去重
      const key = usn.length > 0 ? usn.split('::')[0] : location;
      if (this.seen.has(key)) {
        return;
      }
      this.seen.set(key, true);
      const d = new CastDevice();
      d.udn = usn;
      d.ip = addr;
      d.location = location;
      Logger.info(TAG, `found ${addr} st=${st} loc=${location}`);
      this.onFound(d);
    } catch (e) {
      Logger.error(TAG, `onMessage: ${(e as Error).message}`);
    }
  }

  // HTTP 头取值（大小写不敏感）
  private static header(text: string, name: string): string {
    const lines = text.split('\r\n');
    const lower = name.toLowerCase();
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const idx = line.indexOf(':');
      if (idx <= 0) {
        continue;
      }
      if (line.substring(0, idx).trim().toLowerCase() === lower) {
        return line.substring(idx + 1).trim();
      }
    }
    return '';
  }

  private static decode(buf: ArrayBuffer): string {
    try {
      const decoder = util.TextDecoder.create('utf-8');
      return decoder.decodeToString(new Uint8Array(buf));
    } catch (e) {
      return '';
    }
  }

  // 私网 IPv4（192.168/10./172.16-31），排除 169.254 与公网
  static isPrivateV4(addr: string): boolean {
    if (addr.indexOf(':') >= 0) {
      return false; // IPv6 暂不支持
    }
    if (addr.startsWith('192.168.')) {
      return true;
    }
    if (addr.startsWith('10.')) {
      return true;
    }
    const parts = addr.split('.');
    if (parts.length === 4 && parts[0] === '172') {
      const n = parseInt(parts[1]);
      return n >= 16 && n <= 31;
    }
    return false;
  }
}
