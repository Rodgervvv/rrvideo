// DLNA 用轻量 XML 取值工具（ArkTS 无正则字面量，全部手写扫描）
export class CastXml {
  // 取第一个匹配标签的文本值（容忍命名空间前缀，如 <u:TrackDuration>）
  static value(xml: string, tag: string): string {
    const all = CastXml.all(xml, tag);
    return all.length > 0 ? all[0] : '';
  }

  // 取全部匹配标签的文本值（按文档顺序）
  static all(xml: string, tag: string): string[] {
    const out: string[] = [];
    const needle = tag + '>';
    let i = xml.indexOf(needle);
    while (i >= 0) {
      const lt = xml.lastIndexOf('<', i);
      if (lt >= 0) {
        // i 是 needle（tag+'>'）的起点，标签名终点 = i + tag.length
        const name = xml.substring(lt + 1, i + tag.length); // "Tag" 或 "ns:Tag"
        // 排除闭标签 </Tag>（name 以 / 开头）
        if (!name.startsWith('/') && (name === tag || name.endsWith(':' + tag))) {
          const start = i + needle.length;
          const end = xml.indexOf('<', start);
          if (end >= 0) {
            out.push(CastXml.unescape(xml.substring(start, end).trim()));
          }
        }
      }
      i = xml.indexOf(needle, i + 1);
    }
    return out;
  }

  // XML 文本转义（写入 SOAP 参数用）
  static escape(s: string): string {
    let out = '';
    for (let i = 0; i < s.length; i++) {
      const c = s.charAt(i);
      if (c === '&') {
        out += '&amp;';
      } else if (c === '<') {
        out += '&lt;';
      } else if (c === '>') {
        out += '&gt;';
      } else if (c === '"') {
        out += '&quot;';
      } else if (c === '\'') {
        out += '&apos;';
      } else {
        out += c;
      }
    }
    return out;
  }

  static unescape(s: string): string {
    return s.split('&lt;').join('<')
      .split('&gt;').join('>')
      .split('&quot;').join('"')
      .split('&apos;').join('\'')
      .split('&amp;').join('&');
  }

  // 解析 UPnP 时长（hh:mm:ss[.ms] / H:MM:SS），返回毫秒；不可用返回 -1
  // 电视常见返回 "NOT_IMPLEMENTED" / "NOT IMPLEMENTED" / "00:00:00"
  static parseDuration(s: string): number {
    const t = s.trim();
    if (t.length === 0 || t.toUpperCase().indexOf('NOT') >= 0) {
      return -1;
    }
    const parts = t.split(':');
    if (parts.length < 2 || parts.length > 3) {
      return -1;
    }
    let h = 0;
    let m = 0;
    let sec = 0;
    if (parts.length === 3) {
      h = parseInt(parts[0]);
      m = parseInt(parts[1]);
      sec = parseFloat(parts[2]);
    } else {
      m = parseInt(parts[0]);
      sec = parseFloat(parts[1]);
    }
    if (isNaN(h) || isNaN(m) || isNaN(sec)) {
      return -1;
    }
    return Math.round(((h * 60 + m) * 60 + sec) * 1000);
  }

  // 毫秒 → hh:mm:ss（UPnP Seek 目标格式）
  static fmtRelTime(ms: number): string {
    if (ms < 0) {
      ms = 0;
    }
    const total = Math.floor(ms / 1000);
    const h = Math.floor(total / 3600);
    const m = Math.floor((total % 3600) / 60);
    const s = total % 60;
    return `${CastXml.pad2(h)}:${CastXml.pad2(m)}:${CastXml.pad2(s)}`;
  }

  private static pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }
}
