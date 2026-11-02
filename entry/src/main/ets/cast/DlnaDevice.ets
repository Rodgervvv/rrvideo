import { Http } from '../api/Http';
import { Logger } from '../common/Logger';
import { Html } from '../common/Html';
import { CastDevice } from './CastTypes';
import { CastXml } from './CastXml';

const TAG: string = 'DlnaDevice';

/**
 * DLNA 设备描述解析：拉取 description.xml，校验是否为可用 DMR，
 * 解析 friendlyName 与 AVTransport / RenderingControl 控制地址。
 */
export class DlnaDevice {
  // 解析成功返回 true（device 原地填充）
  static async resolve(device: CastDevice): Promise<boolean> {
    if (device.location.length === 0) {
      return false;
    }
    try {
      const bytes = await Http.getBytes(device.location, 5000, 5000);
      const xml = Http.decodeUtf8(bytes);
      // 调试：确认实际抓到的内容
      Logger.info(TAG, `${device.ip} fetch len=${bytes.length} head=${xml.substring(0, 120).split('\n').join(' ')}`);
      if (xml.indexOf('<root') < 0 && xml.indexOf('root>') < 0) {
        Logger.info(TAG, `${device.ip} 描述非 UPnP 文档`);
        return false;
      }
      const name = CastXml.value(xml, 'friendlyName');
      if (name.length > 0) {
        device.name = Html.toText(name).trim();
      }
      if (device.name.length === 0) {
        device.name = `DLNA 设备 ${device.ip}`;
      }
      // 厂商/型号：投屏列表的关键信息（用户据此判断该投到哪个设备）
      const manu = CastXml.value(xml, 'manufacturer');
      if (manu.length > 0) {
        device.manufacturer = Html.toText(manu).trim();
      }
      let model = CastXml.value(xml, 'modelName');
      if (model.length === 0) {
        model = CastXml.value(xml, 'modelDescription'); // 部分设备 modelName 为空
      }
      if (model.length > 0) {
        device.modelName = Html.toText(model).trim();
      }
      // 服务块按文档顺序一一对应：serviceType[i] ↔ controlURL[i]
      const types = CastXml.all(xml, 'serviceType');
      const ctrls = CastXml.all(xml, 'controlURL');
      const n = Math.min(types.length, ctrls.length);
      for (let i = 0; i < n; i++) {
        const t = types[i];
        const url = DlnaDevice.resolveUrl(ctrls[i], device.location);
        if (t.indexOf(':AVTransport:') >= 0 && device.avTransportUrl.length === 0) {
          device.avTransportUrl = url;
        }
      }
      device.verified = device.avTransportUrl.length > 0;
      Logger.info(TAG, `${device.ip} name=${device.name} av=${device.avTransportUrl} verified=${device.verified}`);
      return device.verified;
    } catch (e) {
      Logger.error(TAG, `${device.ip} resolve: ${(e as Error).message}`);
      return false;
    }
  }

  // 相对路径拼接（含 Redmi 等返回 _urn:xxx 形式的特殊路径）
  static resolveUrl(ctrl: string, location: string): string {
    const u = ctrl.trim();
    if (u.startsWith('http://') || u.startsWith('https://')) {
      return u;
    }
    const m = location.indexOf('://');
    if (m < 0) {
      return u;
    }
    const pathStart = location.indexOf('/', m + 3);
    const origin = pathStart < 0 ? location : location.substring(0, pathStart);
    if (u.startsWith('/')) {
      return origin + u;
    }
    // 相对 description.xml 所在目录（取路径部分，避免 origin 重复拼接）
    const lastSlash = location.lastIndexOf('/');
    const dirPath = (pathStart < 0 || lastSlash < pathStart) ? '/' : location.substring(pathStart, lastSlash + 1);
    return origin + dirPath + u;
  }
}
