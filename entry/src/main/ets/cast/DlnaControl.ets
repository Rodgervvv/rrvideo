import http from '@ohos.net.http';
import { Logger } from '../common/Logger';
import { CastXml } from './CastXml';
import { CastPosition, CastTransport } from './CastTypes';

const TAG: string = 'DlnaCtl';
const AVT: string = 'urn:schemas-upnp-org:service:AVTransport:1';

/** 单次 SOAP 请求结果（网络错误与业务 Fault 分开报） */
interface SoapResp {
  network: boolean; // true = 传输层失败（连接被拒/超时）
  code: number;
  text: string;
  errText: string;
}

/**
 * DLNA 控制通道：UPnP SOAP 动作封装（AVTransport）。
 * 全部动作返回 false = 设备拒绝/不支持（静默降级），异常仅在网络层抛出并记录。
 */
export class DlnaControl {
  // SOAP client 复用池：轮询 2 次/1.5s，减少 createHttp/destroy 开销
  private static pool: http.HttpRequest[] = [];

  private static release(client: http.HttpRequest, broken: boolean): void {
    if (broken || DlnaControl.pool.length >= 4) {
      try {
        client.destroy();
      } catch (e) {
      }
      return;
    }
    DlnaControl.pool.push(client);
  }

  private static async tryRequest(client: http.HttpRequest, ctrl: string, action: string,
    body: string, headers: Record<string, string>, timeoutMs: number): Promise<SoapResp> {
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: body,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(ctrl, options);
      const text = typeof resp.result === 'string' ? resp.result as string : '';
      const out: SoapResp = { network: false, code: resp.responseCode, text: text, errText: '' };
      return out;
    } catch (e) {
      const out: SoapResp = { network: true, code: 0, text: '', errText: (e as Error).message };
      return out;
    }
  }
  // 下发媒体地址（LG 等电视要求 metadata 必须非空）
  static async setUri(ctrl: string, uri: string, title: string, mime: string): Promise<boolean> {
    const didl = DlnaControl.buildDidl(title, uri, mime);
    const inner = `<InstanceID>0</InstanceID>` +
      `<CurrentURI>${CastXml.escape(uri)}</CurrentURI>` +
      `<CurrentURIMetaData>${didl}</CurrentURIMetaData>`;
    try {
      await DlnaControl.soap(ctrl, AVT, 'SetAVTransportURI', inner);
      return true;
    } catch (e) {
      Logger.error(TAG, `setUri: ${(e as Error).message}`);
      return false;
    }
  }

  static async play(ctrl: string): Promise<boolean> {
    try {
      await DlnaControl.soap(ctrl, AVT, 'Play', '<InstanceID>0</InstanceID><Speed>1</Speed>');
      return true;
    } catch (e) {
      Logger.error(TAG, `play: ${(e as Error).message}`);
      return false;
    }
  }

  static async pause(ctrl: string): Promise<boolean> {
    try {
      await DlnaControl.soap(ctrl, AVT, 'Pause', '<InstanceID>0</InstanceID>');
      return true;
    } catch (e) {
      Logger.error(TAG, `pause: ${(e as Error).message}`);
      return false;
    }
  }

  static async stop(ctrl: string): Promise<boolean> {
    try {
      await DlnaControl.soap(ctrl, AVT, 'Stop', '<InstanceID>0</InstanceID>');
      return true;
    } catch (e) {
      Logger.error(TAG, `stop: ${(e as Error).message}`);
      return false;
    }
  }

  // 拖动进度（REL_TIME 兼容性最好）
  static async seek(ctrl: string, ms: number): Promise<boolean> {
    const target = CastXml.fmtRelTime(ms);
    try {
      await DlnaControl.soap(ctrl, AVT, 'Seek',
        `<InstanceID>0</InstanceID><Unit>REL_TIME</Unit><Target>${target}</Target>`);
      return true;
    } catch (e) {
      Logger.error(TAG, `seek: ${(e as Error).message}`);
      return false;
    }
  }

  // 进度 + 电视侧总时长（轮询路径：2s 超时足够，断连判定更快）
  static async getPosition(ctrl: string): Promise<CastPosition> {
    const out = new CastPosition();
    try {
      const xml = await DlnaControl.soap(ctrl, AVT, 'GetPositionInfo', '<InstanceID>0</InstanceID>', 2000);
      out.positionMs = CastXml.parseDuration(CastXml.value(xml, 'RelTime'));
      out.durationMs = CastXml.parseDuration(CastXml.value(xml, 'TrackDuration'));
    } catch (e) {
      Logger.info(TAG, `getPosition fail: ${(e as Error).message}`);
    }
    return out;
  }

  static async getTransportState(ctrl: string): Promise<string> {
    try {
      const xml = await DlnaControl.soap(ctrl, AVT, 'GetTransportInfo', '<InstanceID>0</InstanceID>', 2000);
      const s = CastXml.value(xml, 'CurrentTransportState');
      return s.length > 0 ? s : CastTransport.NO_MEDIA;
    } catch (e) {
      Logger.info(TAG, `getTransportInfo fail: ${(e as Error).message}`);
      return '';
    }
  }

  // DIDL-Lite 元数据（标题显示在电视端；URI 与 protocolInfo 与实际流匹配）
  static buildDidl(title: string, url: string, mime: string): string {
    const prot = `http-get:*:${mime}:DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000`;
    const didl = '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" ' +
      'xmlns:dc="http://purl.org/dc/elements/1.1/" ' +
      'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">' +
      '<item id="0" parentID="-1" restricted="1">' +
      `<dc:title>${CastXml.escape(title)}</dc:title>` +
      '<upnp:class>object.item.videoItem</upnp:class>' +
      `<res protocolInfo="${prot}">${CastXml.escape(url)}</res>` +
      '</item></DIDL-Lite>';
    // CurrentURIMetaData 参数要求整个 DIDL 串再转义一次
    return CastXml.escape(didl);
  }

  // 按扩展名/MIME 猜测（HLS 需电视支持）
  static guessMime(url: string): string {
    const u = url.toLowerCase();
    if (u.indexOf('.m3u8') >= 0 || u.indexOf('m3u') >= 0) {
      return 'application/vnd.apple.mpegurl';
    }
    if (u.indexOf('.mp4') >= 0) {
      return 'video/mp4';
    }
    if (u.indexOf('.ts') >= 0) {
      return 'video/mpeg';
    }
    if (u.indexOf('.mkv') >= 0) {
      return 'video/x-matroska';
    }
    return 'video/mp4';
  }

  private static async soap(ctrl: string, service: string, action: string, inner: string,
    timeoutMs: number = 4000): Promise<string> {
    const body = '<?xml version="1.0" encoding="utf-8"?>' +
      '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" ' +
      's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">' +
      `<s:Body><u:${action} xmlns:u="${service}">${inner}</u:${action}></s:Body>` +
      '</s:Envelope>';
    const headers: Record<string, string> = {
      'Content-Type': 'text/xml; charset="utf-8"',
      'SOAPACTION': `"${service}#${action}"`
    };
    // 池里的连接可能已被电视侧关闭：传输层失败时换全新 client 重试一次
    // （SOAP 业务 Fault 是设备明确拒绝，不重试）
    let pooled: boolean = DlnaControl.pool.length > 0;
    let client: http.HttpRequest = pooled ? DlnaControl.pool.pop() as http.HttpRequest : http.createHttp();
    let resp = await DlnaControl.tryRequest(client, ctrl, action, body, headers, timeoutMs);
    if (resp.network && pooled) {
      DlnaControl.release(client, true);
      client = http.createHttp();
      pooled = false;
      resp = await DlnaControl.tryRequest(client, ctrl, action, body, headers, timeoutMs);
    }
    DlnaControl.release(client, resp.network);
    if (resp.network) {
      throw new Error(`${resp.errText}`);
    }
    if (resp.code !== 200) {
      // SOAP Fault：设备不支持该动作（701/712 等），静默降级
      Logger.info(TAG, `${action} -> HTTP ${resp.code}`);
      throw new Error(`SOAP ${resp.code}`);
    }
    return resp.text;
  }
}
