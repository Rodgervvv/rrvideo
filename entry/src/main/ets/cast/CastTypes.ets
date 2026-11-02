// DLNA 投屏：类型定义
export class CastDevice {
  udn: string = '';
  name: string = '';        // friendlyName（描述解析后填充）
  ip: string = '';
  location: string = '';    // description.xml 地址
  avTransportUrl: string = '';      // AVTransport 控制 URL（绝对）
  verified: boolean = false;        // 是否为可用 DMR（描述解析成功且含 AVTransport）
  // 设备信息（从描述文档补充；投屏列表展示用，帮助用户判断投到哪个端最合适）
  manufacturer: string = '';        // 厂商（如 Xiaomi / Apple）
  modelName: string = '';           // 型号（如 MiTV / 小爱音箱）
}

// 电视端播放状态（UPnP TransportState 子集）
export class CastTransport {
  static readonly PLAYING: string = 'PLAYING';
  static readonly PAUSED: string = 'PAUSED_PLAYBACK';
  static readonly STOPPED: string = 'STOPPED';
  static readonly TRANSITIONING: string = 'TRANSITIONING';
  static readonly NO_MEDIA: string = 'NO_MEDIA_PRESENT';
}

// 电视端进度快照
export class CastPosition {
  positionMs: number = 0;
  durationMs: number = -1; // -1 = 电视未提供
  state: string = '';
}
