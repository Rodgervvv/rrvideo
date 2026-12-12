// 影片元数据启发式：源方分类/角标数据不可靠时的轻量识别（分类纠偏、进度标注共用）
export class MovieMeta {
  private static readonly SERIES_REMARK_RE: RegExp = /已完结|完结|更新至|连载|第\s*\d+\s*[集话話期]|共\s*\d+\s*集|\d+\s*集全/;

  // 剧集特征角标（完结/更新至第X集/第X期/共X集）；电影角标通常是 HD/TC/中字 等画质标记
  /**
   * 解析源站时间串（"2026-10-16 18:52:02" 或 "2026-09-11"）为毫秒时间戳；无法解析返回 0。
   * 用 Date.UTC 构造，只用于"谁更新得更近"的相对比较，不受设备时区影响。
   */
  static timeMs(s: string): number {
    const t = s.trim();
    if (t.length < 10) {
      return 0;
    }
    const d = t.substring(0, 10).split('-');
    if (d.length !== 3) {
      return 0;
    }
    const y = Number(d[0]);
    const mo = Number(d[1]);
    const da = Number(d[2]);
    if (!Number.isFinite(y) || !Number.isFinite(mo) || !Number.isFinite(da) || y < 1970 || mo < 1 || da < 1) {
      return 0;
    }
    let hh = 0;
    let mi = 0;
    let ss = 0;
    if (t.length >= 19) {
      const hp = t.substring(11, 19).split(':');
      if (hp.length === 3) {
        hh = Number(hp[0]) || 0;
        mi = Number(hp[1]) || 0;
        ss = Number(hp[2]) || 0;
      }
    }
    return Date.UTC(y, mo - 1, da, hh, mi, ss);
  }

  /**
   * 源站 typeName → 内容类型：1 = 剧集，0 = 电影，-1 = 未知（2026-11-13 第五十九批）。
   *
   * ★不能用 `/剧|连续/` 粗判：'剧情片'、'喜剧片' 含「剧」字会被误判成剧集，
   *   后果是豆瓣匹配按剧集维度扣 2 分直接否掉、IMDb 候选被类型护栏全部过滤
   *   （真机案例：绵羊侦探团（剧情片）→ 豆瓣 7.5 分、IMDb tt32565993 全部丢失）。
   * 判定顺序：动画先归「未知」（剧场版/番剧都有）→ 综艺按多期 → 电影/…片 → 剧集。
   */
  static kindOf(typeName: string): number {
    const t = typeName.trim();
    if (t.length === 0) {
      return -1;
    }
    if (/动漫|动画/.test(t)) {
      return -1;
    }
    if (/综艺|真人秀|脱口秀/.test(t)) {
      return 1;
    }
    if (/电影/.test(t)) {
      return 0;
    }
    if (/片$/.test(t)) {
      return 0;
    }
    if (/剧$/.test(t) || /连续|剧集|电视剧|短剧/.test(t)) {
      return 1;
    }
    if (/(美|韩|日|港|台|泰|英|国产|欧美|香港|台湾|内地)剧/.test(t)) {
      return 1;
    }
    return -1;
  }

  /** 备注里的「全/共 N 集」或「N 集全」；无则 0（电影/无集数备注返回 0） */
  static epTotalFromRemark(r: string): number {
    const mm = /(?:全|共)\s*([0-9]+)\s*集/.exec(r);
    if (mm !== null) {
      return Number(mm[1]);
    }
    const m2 = /([0-9]+)\s*集全/.exec(r);
    return m2 !== null ? Number(m2[1]) : 0;
  }

  /** 备注里的「更新至/更新 N 集」；无则 0 */
  static epUpdatedFromRemark(r: string): number {
    const mm = /(?:更新至|更新)\s*第?\s*([0-9]+)\s*[集话話期]/.exec(r);
    return mm !== null ? Number(mm[1]) : 0;
  }

  /** 兜底集数：优先「全 N 集」，其次「更新至 N 集」；都无则 0 */
  static epFromRemark(r: string): number {
    const total = MovieMeta.epTotalFromRemark(r);
    return total > 0 ? total : MovieMeta.epUpdatedFromRemark(r);
  }

  static isSeriesRemark(remark: string): boolean {
    return MovieMeta.SERIES_REMARK_RE.test(remark);  }

  // 电影类目判定：含"电影/片"，且不含剧集类字样（连续剧/综艺/动漫/纪录/短剧等）
  static isMovieCategory(name: string): boolean {
    return name.length > 0 && !/连续|综艺|动漫|纪录|短剧|剧/.test(name) && /电影|片/.test(name);
  }

  // 简介是否中文：含假名（日文）→ 非中文；中日韩字符占比 < 30% → 非中文
  static isChineseText(text: string): boolean {
    if (text.trim().length === 0) {
      return true; // 空文本交给"缺失"逻辑处理
    }
    let cjk = 0;
    let kana = 0;
    let letters = 0;
    for (let i = 0; i < text.length; i++) {
      const c = text.charCodeAt(i);
      if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)) {
        cjk++;
        letters++;
      } else if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0x31F0 && c <= 0x31FF)) {
        kana++;
        letters++;
      } else if ((c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
        || (c >= 0xAC00 && c <= 0xD7AF) || (c >= 0x30 && c <= 0x39)) {
        letters++;
      }
    }
    if (kana > 0 && kana * 4 >= letters) {
      return false; // 假名占比可观 → 日文，视为非中文
    }
    return letters === 0 || cjk * 10 >= letters * 3;
  }

  // 翻译源语言推断（mymemory langpair 用）
  static langOf(text: string): string {
    let kana = 0;
    let hangul = 0;
    let latin = 0;
    for (let i = 0; i < text.length && i < 600; i++) {
      const c = text.charCodeAt(i);
      if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0x31F0 && c <= 0x31FF)) {
        kana++;
      } else if (c >= 0xAC00 && c <= 0xD7AF) {
        hangul++;
      } else if ((c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)) {
        latin++;
      }
    }
    if (kana > 0) {
      return 'ja';
    }
    if (hangul > 0) {
      return 'ko';
    }
    return 'en';
  }
}
