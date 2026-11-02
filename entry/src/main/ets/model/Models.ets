export class Site {
  key: string = '';
  name: string = '';
  /** 源类型：0=JSON 采集，1=XML 采集，3=JS 蜘蛛（drpy），4=Emby 媒体服务器 */
  type: number = 0;
  api: string = '';
  searchable: boolean = false;
  /** type3 专用：驱动脚本地址（api 解析结果，已绝对化） */
  driver: string = '';
  /** type3 专用：规则说明（ext，已绝对化）——规则文件 URL / 规则代码 / 规则 JSON */
  ext: string = '';
  /** type3 专用：驱动与资源的相对路径基准（配置源 spider 包地址，缺省用配置源地址） */
  base: string = '';
  /** type3 专用：该源能否运行（csp_* 类依赖 Java 虚拟机，本客户端不支持） */
  runnable: boolean = true;
  /** type3 专用：不可运行的原因（用于列表提示与排查） */
  unsupported: string = '';
  /** type4(Emby) 专用：访问令牌（JWT，服务器下发；随 api_key 查询参数使用） */
  token: string = '';
  /** type4(Emby) 专用：用户 Id（Items 查询的作用域） */
  userId: string = '';
  /**
   * type4(Emby) 专用：设备 Id。
   * ★服务器按设备 Id 授权（实测新设备会返回 403 device limit exceeded），
   *   因此必须稳定：由「服务器+账号」派生，重装/重加不会占用新设备名额。
   */
  deviceId: string = '';
  /** type4(Emby) 专用：登录账号（token 失效后重登一次用；仅内存，不落库） */
  account: string = '';
  /** type4(Emby) 专用：登录密码（同上） */
  pass: string = '';
  /** 站点级覆盖：连接超时 ms（0=用全局预设档）；配置里 `timeout` 字段透传，专治个别慢站拖住聚合 */
  timeoutMs: number = 0;
  /** 站点级覆盖：User-Agent（空=用全局默认 UA）；配置里 `ua` 字段透传 */
  ua: string = '';
}

export class TypeClass {
  typeId: string = '';
  typeName: string = '';
  typePid: string = '0'; // 父分类 id（'0'=顶级）；源未提供时为空串

  constructor(id: string, name: string) {
    this.typeId = id;
    this.typeName = name;
  }
}

// 筛选维度（Apple CMS v10 filters / 合成默认）
export class FilterValue {
  v: string = '';
  n: string = '';

  constructor(v: string, n: string) {
    this.v = v;
    this.n = n;
  }
}

export class FilterGroup {
  key: string = '';
  name: string = '';
  values: FilterValue[] = [];

  constructor(key: string, name: string) {
    this.key = key;
    this.name = name;
  }
}

export class Movie {
  vodId: string = '';
  name: string = '';
  pic: string = '';
  remarks: string = '';
  year: string = '';
  // 源站时间戳（毫秒；0 = 无）：updateMs 来自 vod_time/<last>（更新热度），pubMs 来自 vod_pubdate（释出时间）
  updateMs: number = 0;
  pubMs: number = 0;
  area: string = '';
  typeName: string = '';
  typeId: string = '';
  actor: string = '';
  director: string = '';
  content: string = '';
  playFrom: string = '';
  playUrl: string = '';
  siteKey: string = '';
}

export class Episode {
  name: string = '';
  url: string = '';

  constructor(name: string, url: string) {
    this.name = name;
    this.url = url;
  }
}

export class PlayGroup {
  from: string = '';
  episodes: Episode[] = [];
}

export class VideoPage {
  list: Movie[] = [];
  classes: TypeClass[] = [];
  page: number = 1;
  pageCount: number = 1;
  total: number = 0;
}

// ===== 聚合首页（SeriesItem 系列级聚合）=====

/** 一个「季」：该季在各源的条目 */
export class SeasonEntry {
  season: number = 1;      // 季号，1 起；无季标记视为 1
  label: string = '';      // 展示用 "第1季"；单季时为空串
  movies: Movie[] = [];    // 该季各源条目（每源至多 1 条）
  sources: string[] = [];  // 与 movies 一一对应的源名
}

/** 系列级聚合条目：首页一张卡 = 一部剧（含多季） */
export class SeriesItem {
  key: string = '';        // TitleKey.seriesKey(name)
  name: string = '';
  pic: string = '';
  remarks: string = '';    // 取信息量最大的一条（优先"更新至…"）
  rating: number = 0;      // 各源豆瓣缓存取最高
  seasons: SeasonEntry[] = []; // 按 season 升序
  sourceCount: number = 0;     // 跨全部季去重后的源数
}

/** 季切换引用：由首页聚合结果或详情页跨源搜索产出 */
export class SeasonRef {
  season: number = 1;
  label: string = '';      // "第1季"
  siteKey: string = '';
  vodId: string = '';
  name: string = '';
  remarks: string = '';
}

export class RepoEntry {
  name: string = '';
  url: string = '';
}

export class PlayerParams {
  title: string = '';
  url: string = '';
  episodeIndex: number = 0;
  episodes: Episode[] = [];
  subtitles: string[] = [];
  siteKey: string = '';
  vodId: string = '';
  vodName: string = '';
  groups: PlayGroup[] = []; // 全部播放组（横屏换线路用）
  groupIndex: number = 0;
  /** type3 源播放线路名（JS play(flag, id) 的第一个参数） */
  playFlag: string = '';
  /** 影片海报 URL（系统播控媒体卡元数据；可选） */
  poster: string = '';
  /** 从迷你悬浮条恢复进入（页面接管全局会话，不重新初始化播放） */
  fromMini: boolean = false;
}

export class DetailParams {
  siteKey: string = '';
  vodId: string = '';
  movie: Movie | null = null;
  /**
   * 同系列各季（聚合首页进入时携带，详情页直接显示季切换）。
   * 默认空数组：其它入口（搜索/收藏/历史）零改动，详情页会走跨源搜索补齐。
   */
  series: SeasonRef[] = [];
}

export class ResumeSpot {
  episodeIndex: number = 0;
  positionMs: number = 0;
  durationMs: number = 0;
  time: number = 0;
}

export class MyListParams {
  mode: string = 'history'; // 'fav' | 'history'
}
