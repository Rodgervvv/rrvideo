// 宽松 JSON 清洗：真实世界的 TVBox 配置普遍带 // 注释、/* */ 注释、尾逗号、BOM，
// 严格 JSON.parse 会全部失败。此类把"带瑕疵的 JSON"修复为可解析文本。
export class JsonFix {
  static clean(text: string): string {
    let t = text.trim();
    // 去 UTF-8 BOM
    while (t.length > 0 && t.charCodeAt(0) === 0xFEFF) {
      t = t.substring(1);
    }
    // 去开头非 JSON 垃圾（定位首个 { 或 [）
    const firstObj = t.indexOf('{');
    const firstArr = t.indexOf('[');
    let start = -1;
    if (firstObj >= 0 && (firstArr < 0 || firstObj < firstArr)) {
      start = firstObj;
    } else if (firstArr >= 0) {
      start = firstArr;
    }
    if (start < 0) {
      return t;
    }
    const lastObj = t.lastIndexOf('}');
    const lastArr = t.lastIndexOf(']');
    const end = lastObj > lastArr ? lastObj : lastArr;
    if (end <= start) {
      return t;
    }
    t = t.substring(start, end + 1);

    // 单遍状态机：去注释（尊重字符串与转义）+ 去尾逗号
    let out = '';
    let inStr = false;
    let esc = false;
    let lastSig = '';
    let i = 0;
    while (i < t.length) {
      const c = t.charAt(i);
      if (inStr) {
        out += c;
        if (esc) {
          esc = false;
        } else if (c === '\\') {
          esc = true;
        } else if (c === '"') {
          inStr = false;
        }
        lastSig = c;
        i++;
        continue;
      }
      if (c === '"') {
        inStr = true;
        out += c;
        lastSig = c;
        i++;
        continue;
      }
      if (c === '/' && i + 1 < t.length && t.charAt(i + 1) === '/') {
        // 行注释（保留 lastSig：", // 注释 ]" 的尾逗号仍需移除）
        while (i < t.length && t.charAt(i) !== '\n') {
          i++;
        }
        out += '\n';
        continue;
      }
      if (c === '/' && i + 1 < t.length && t.charAt(i + 1) === '*') {
        // 块注释
        i += 2;
        while (i + 1 < t.length && !(t.charAt(i) === '*' && t.charAt(i + 1) === '/')) {
          i++;
        }
        i++;
        i++;
        continue;
      }
      if ((c === '}' || c === ']') && lastSig === ',') {
        // 去掉尾逗号
        let j = out.length - 1;
        while (j >= 0 && out.charAt(j) !== ',') {
          j--;
        }
        if (j >= 0) {
          out = out.substring(0, j) + out.substring(j + 1);
        }
      }
      if (c !== ' ' && c !== '\n' && c !== '\t' && c !== '\r') {
        lastSig = c;
      }
      out += c;
      i++;
    }
    return out.trim();
  }
}
