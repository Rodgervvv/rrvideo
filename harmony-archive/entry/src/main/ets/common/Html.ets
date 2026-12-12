// 采集站返回的简介/演员等字段常带 HTML 片段（<p>、<br/>、&nbsp; 等），
// 直接展示会破坏排版。此类把 HTML 片段转为纯文本。
// 注意：ArkTS 不支持正则字面量，这里用手动扫描实现。
export class Html {
  static toText(src: string): string {
    if (src === undefined || src === null || src.length === 0) {
      return '';
    }
    let out = '';
    let i = 0;
    while (i < src.length) {
      const c = src.charAt(i);
      if (c === '<') {
        const close = src.indexOf('>', i);
        if (close < 0) {
          break; // 未闭合的标签：丢弃剩余
        }
        const tag = src.substring(i + 1, close).toLowerCase();
        // 结构性标签换成换行，其余（字体/加粗/span 等）剥离
        if (tag.indexOf('br') === 0 || tag.indexOf('p') === 0 || tag.indexOf('div') === 0
          || tag.indexOf('/p') === 0 || tag.indexOf('/div') === 0) {
          out += '\n';
        }
        i = close + 1;
        continue;
      }
      if (c === '&') {
        const semi = src.indexOf(';', i);
        if (semi > i && semi - i <= 8) {
          const ent = src.substring(i + 1, semi);
          if (ent === 'nbsp' || ent === '#160' || ent === '#xa0' || ent === '#xA0') {
            out += ' ';
            i = semi + 1;
            continue;
          }
          if (ent === 'amp') {
            out += '&';
            i = semi + 1;
            continue;
          }
          if (ent === 'lt') {
            out += '<';
            i = semi + 1;
            continue;
          }
          if (ent === 'gt') {
            out += '>';
            i = semi + 1;
            continue;
          }
          if (ent === 'quot') {
            out += '"';
            i = semi + 1;
            continue;
          }
          if (ent === 'apos' || ent === '#39' || ent === '#x27') {
            out += '\'';
            i = semi + 1;
            continue;
          }
        }
        out += c;
        i++;
        continue;
      }
      out += c;
      i++;
    }
    // 逐行 trim、丢空行、折叠行内连续空格
    const lines = out.split('\n');
    const kept: string[] = [];
    for (let li = 0; li < lines.length; li++) {
      let line = lines[li].trim();
      while (line.indexOf('  ') >= 0) {
        line = line.split('  ').join(' ');
      }
      if (line.length > 0) {
        kept.push(line);
      }
    }
    return kept.join('\n');
  }
}
