/**
 * 片名标准化：把同一部片在不同源里的不同写法归一到同一个 key。
 *
 * 用途：搜索的「按片聚合」视图需要跨源去重——同一个片名在不同源里可能写作
 * 「XXX 国语版」「XXX(2024)」「XXX 第1季」「XXX.HD1080P」等。
 *
 * 策略（**保守优先**）：只做确定安全的归一，宁可少合并也不错合并。
 *   1. 全角→半角、去首尾空白
 *   2. 去括号内容（年份/别名）
 *   3. 去季数后缀（第X季 / Season X / S01）
 *   4. 反复剥离**结尾**的噪词（国语版/HD/4K/全集…）——只剥后缀，避免误伤片名中段
 *   5. 去空白与常见标点
 * 不做繁简转换（映射表过大且易误伤），如需可后续单独引入。
 */
export class TitleKey {
  /** 结尾噪词（按长度降序，保证「国语版」先于「国语」被剥离） */
  private static readonly NOISE: string[] = [
    '导演剪辑版', '未删减版', '加长版', '重制版', '修复版', '完整版', '抢先版',
    '国语版', '粤语版', '普通话版', '双语版', '中字版', '原声版',
    '粤语中字', '国语中字', '中文字幕', '日语版', '英语版', '韩语版',
    '2160p', '1080p', '720p', 'bluray', 'hdtv', 'web-dl',
    '高清版', '高清', '蓝光', '抢先', '枪版',
    '国语配音', '粤语配音', '国语', '粤语', '普通话', '双语', '粤配', '国配', '中配', '中字',
    '港版', '台湾版', '台配', '内地版',
    '4k', 'hd', 'tc', 'ts', 'cam', 'hdtc',
    '全集', '已完结', '更新中', '完结'
  ];

  /**
   * 语种/版本标记：**任意位置**都要清掉——「诛仙（国语）」「诛仙 粤语版 第2季」
   * 「诛仙国语精编版」本质都是同一部片，留着会让匹配/聚合对不上。
   */
  private static readonly LANG_TAG_RE: RegExp =
    /中文字幕|中文配音|中文版|国语配音|粤语配音|国语版|粤语版|普通话版|双语版|中字版|原声版|国配|粤配|台配|港配|中配|国语|粤语|普通话|双语|中字|原声/g;

  /** 开头的语言/版本标记（如「粤语版XXX」「国语XXX」） */
  private static readonly HEAD_NOISE: string[] = [
    '国语配音', '粤语配音', '普通话版', '粤语版', '国语版', '双语版', '中字版',
    '粤语', '国语', '普通话', '双语', '粤配', '国配', '港版', '台湾版', '台配'
  ];

  /** 全角 → 半角（仅处理 ASCII 可见区，中文全角标点由后续步骤清除） */
  private static toHalfWidth(s: string): string {
    let out = '';
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if (c === 12288) {
        out += ' ';
      } else if (c >= 65281 && c <= 65374) {
        out += String.fromCharCode(c - 65248);
      } else {
        out += s.charAt(i);
      }
    }
    return out;
  }

  /**
   * 生成归一化 key；返回空串表示该片名不可用（调用方应跳过）。
   *
   * 季数处理原则：**归一而非删除**。
   * 早期版本直接剥掉「第X季」，导致「庆余年」与「庆余年第二季」被合并成同一部
   *（会在 S2 的卡片上点到 S1 的源）。改为把各种写法归一成「第N季」，
   * 不同季保持不同 key —— 宁可少合并（多一张卡），也不错合并（放错季）。
   */
  static key(name: string): string {
    let s = (name === undefined || name === null) ? '' : name;
    s = TitleKey.toHalfWidth(s).trim().toLowerCase();
    if (s.length === 0) {
      return '';
    }
    // 去括号及其内容（年份、别名）
    s = s.replace(/[（(【\[〔][^）)】\]〕]*[）)】\]〕]/g, '');
    // 季数归一：中文数字 → 阿拉伯数字，英文写法 → 中文写法
    s = s.replace(/第一(季|部|辑)/g, '第1$1');
    s = s.replace(/第二(季|部|辑)/g, '第2$1');
    s = s.replace(/第三(季|部|辑)/g, '第3$1');
    s = s.replace(/第四(季|部|辑)/g, '第4$1');
    s = s.replace(/第五(季|部|辑)/g, '第5$1');
    s = s.replace(/第六(季|部|辑)/g, '第6$1');
    s = s.replace(/第七(季|部|辑)/g, '第7$1');
    s = s.replace(/第八(季|部|辑)/g, '第8$1');
    s = s.replace(/第九(季|部|辑)/g, '第9$1');
    s = s.replace(/第十(季|部|辑)/g, '第10$1');
    s = s.replace(/season\s*([0-9]+)/g, '第$1季');
    s = s.replace(/\bs([0-9]{1,2})\b/g, '第$1季');
    s = s.replace(/第0+([0-9])/g, '第$1'); // 去季数前导零：S04 -> 第04季 -> 第4季
    s = s.replace(TitleKey.LANG_TAG_RE, ''); // 语种/版本标记（任意位置）
    // 去空白与标点（保留中英文与数字）
    s = s.replace(/[\s\-_:：·、,，。.!！?？'"“”‘’~～|/\\+*#@&^%$=]/g, '');
    // 反复剥离结尾噪词
    return TitleKey.stripTailNoise(s);
  }

  /** 反复剥离结尾噪词（key() 与 seriesKey() 共用，逻辑等价于原内联实现） */
  private static stripTailNoise(src: string): string {
    let s = src;
    let changed = true;
    while (changed) {
      changed = false;
      for (let i = 0; i < TitleKey.NOISE.length; i++) {
        const n = TitleKey.NOISE[i];
        if (s.length > n.length && s.endsWith(n)) {
          s = s.slice(0, s.length - n.length);
          changed = true;
        }
      }
    }
    return s;
  }

  // =====================================================================
  // 以下为「系列聚合」专用能力。
  // 刻意不改动上面的 key()——搜索页按季独立，保持既有行为零变化。
  // 这里用更宽松的季数识别（见 normSeason），供首页「多季合并」使用。
  // =====================================================================

  /** 中文数字 → 阿拉伯数字；支持 一~九十九；非法返回空串 */
  private static cn2num(cn: string): string {
    if (cn.length === 0) {
      return '';
    }
    const D: string = '一二三四五六七八九';
    if (cn === '十') {
      return '10';
    }
    if (cn.length === 1) {
      const i = D.indexOf(cn);
      return i >= 0 ? `${i + 1}` : '';
    }
    if (cn.length === 2) {
      if (cn.charAt(0) === '十') {
        const i = D.indexOf(cn.charAt(1));
        return i >= 0 ? `1${i + 1}` : '';
      }
      if (cn.charAt(1) === '十') {
        const i = D.indexOf(cn.charAt(0));
        return i >= 0 ? `${i + 1}0` : '';
      }
      return '';
    }
    if (cn.length === 3 && cn.charAt(1) === '十') {
      const a = D.indexOf(cn.charAt(0));
      const b = D.indexOf(cn.charAt(2));
      if (a >= 0 && b >= 0) {
        return `${a + 1}${b + 1}`;
      }
    }
    return '';
  }

  /** 去数字前导零："04" → "4" */
  private static trimZero(n: string): string {
    let i = 0;
    while (i < n.length - 1 && n.charAt(i) === '0') {
      i++;
    }
    return n.slice(i);
  }

  /**
   * 季标记归一（比 key() 更宽松）：
   *   第N季 / 第N部 / 第N辑（N 为阿拉伯或中文数字，中文支持到九十九）→「第N季」
   *   Season N / S N / S0N（允许空格）→「第N季」
   * 「部/辑」统一按「季」处理（第2部 与 第2季 视为同一季号）。
   */
  private static normSeason(s: string): string {
    let out = '';
    let i = 0;
    while (i < s.length) {
      if (s.charAt(i) === '第') {
        let j = i + 1;
        let num = '';
        while (j < s.length) {
          const c = s.charAt(j);
          if ((c >= '0' && c <= '9') || '一二三四五六七八九十'.indexOf(c) >= 0) {
            num += c;
            j++;
          } else {
            break;
          }
        }
        if (num.length > 0 && j < s.length
          && (s.charAt(j) === '季' || s.charAt(j) === '部' || s.charAt(j) === '辑')) {
          const isDigit = /^[0-9]+$/.test(num);
          const n = isDigit ? num : TitleKey.cn2num(num);
          if (n.length > 0) {
            out += `第${TitleKey.trimZero(n)}季`;
            i = j + 1;
            continue;
          }
        }
      }
      out += s.charAt(i);
      i++;
    }
    // Season N → 第N季
    out = out.replace(/season\s*([0-9]+)/g, '第$1季');
    // S N / S0N → 第N季（要求 s 前后不是字母数字，避免误伤词内 s）
    out = out.replace(/(^|[^a-z0-9])s\s*([0-9]{1,2})($|[^0-9a-z])/g, '$1第$2季$3');
    // 去前导零
    out = out.replace(/第0+([0-9])/g, '第$1');
    return out;
  }

  /** 反复剥离**开头**的语言/版本标记（「粤语版XXX」→「XXX」） */
  private static stripHeadNoise(src: string): string {
    let s = src;
    let changed = true;
    while (changed) {
      changed = false;
      for (let i = 0; i < TitleKey.HEAD_NOISE.length; i++) {
        const n = TitleKey.HEAD_NOISE[i];
        if (s.length > n.length && s.startsWith(n)) {
          s = s.slice(n.length);
          changed = true;
        }
      }
    }
    return s;
  }

  /**
   * 剥离**结尾的年份**（同一部剧在不同源常写作「XXX」/「XXX2026」/「XXX（2026）」）。
   *
   * 安全闸门：要求年份前至少还有一个**非数字**字符且剩余长度 ≥ 2，
   * 这样「2012」「1921」这类**片名本身就是年份**的影片不会被误剥成空串而消失。
   */
  private static stripTailYear(src: string): string {
    const m = /^(.*[^0-9])(19|20)[0-9]{2}$/.exec(src);
    if (m === null) {
      return src;
    }
    const head = m[1];
    return head.length >= 2 ? head : src;
  }

  /** 系列聚合的公共前段：全角→半角 / 去括号 / 去头噪词 / 季归一 / 去空白标点 */
  /**
   * **检索用标题**（公开；保留原大小写与空格，只去掉"跟随描述"）。
   *
   * 背景（用户 2026-10-16 报障）：源站标题常带尾随描述，如「你却爱着一个他(原声)」
   * 「XX（国语版）」「XX【粤语】」。把整串丢给豆瓣联想接口会**搜不到**
   * （实测：`q=你却爱着一个他(原声)` → `[]`；去掉括号 → 正常命中，有评分有海报）。
   *
   * 与 base()/seriesKey() 的分工：
   *   · base()/seriesKey() 用于**比较**（小写、去标点、去季）——不能拿来当查询串；
   *   · 本方法用于**查询**：只剥掉"括号片段 + 语种/版本标记 + 头部噪声"，尽量保住原样，
   *     以命中搜索引擎的前缀匹配。
   */
  static searchName(name: string): string {
    let s = (name === undefined || name === null) ? '' : name;
    s = TitleKey.toHalfWidth(s).trim();
    if (s.length === 0) {
      return '';
    }
    s = s.replace(/[（(【\[〔][^）)】\]〕]*[）)】\]〕]/g, ''); // 去括号片段（别名/语种/版本/年份）
    s = s.replace(TitleKey.LANG_TAG_RE, '');                    // 去语种/版本标记（任意位置）
    s = TitleKey.stripHeadNoise(s);
    s = s.replace(/\s+/g, ' ').trim();
    return s;
  }

  private static base(name: string): string {
    let s = (name === undefined || name === null) ? '' : name;
    s = TitleKey.toHalfWidth(s).trim().toLowerCase();
    if (s.length === 0) {
      return '';
    }
    // ★先把季标记归一化并**保住**它（含括号内写法：「庆余年（第二季）」「某剧(S02)」）：
    //   下一步要去括号（丢别名/年份），若不先取出来，季号会被一起丢掉 →
    //   聚合错季（S2 并进 S1）、海报按无季匹配。
    const normed = TitleKey.normSeason(s);
    const sm = /第([0-9]+)季/.exec(normed);
    const seasonTag = sm !== null ? `第${TitleKey.trimZero(sm[1])}季` : '';
    s = s.replace(/[（(【\[〔][^）)】\]〕]*[）)】\]〕]/g, '');
    s = TitleKey.stripHeadNoise(s);
    s = TitleKey.normSeason(s);
    s = s.replace(TitleKey.LANG_TAG_RE, ''); // 语种/版本标记（任意位置）
    if (seasonTag.length > 0 && s.indexOf(seasonTag) < 0) {
      s += seasonTag; // 把括号里找到的季标记补回末尾（「第N季」保持在尾部）
    }
    s = s.replace(/[\s\-_:：·、,，。.!！?？'"“”‘’~～|/\\+*#@&^%$=]/g, '');
    return s;
  }

  /** 移除「第N季」整体（输入须已过 normSeason，即季号已是阿拉伯数字） */
  private static stripSeason(s: string): string {
    let out = '';
    let i = 0;
    while (i < s.length) {
      if (s.charAt(i) === '第') {
        let j = i + 1;
        while (j < s.length && s.charAt(j) >= '0' && s.charAt(j) <= '9') {
          j++;
        }
        if (j > i + 1 && j < s.length && s.charAt(j) === '季') {
          i = j + 1;
          continue;
        }
      }
      out += s.charAt(i);
      i++;
    }
    return out;
  }

  /**
   * 系列基名 key：把同一部剧的各季归到同一个 key，用于首页「多季合并」。
   *
   * 保守闸门（宁可少合并，也不错合并）：
   *   - 结果长度 < 2 视为不可聚合，返回空串（调用方跳过）
   *   - 不做模糊匹配、不做繁简转换、不做罗马数字
   *   - 特别篇 / 番外 / 剧场版 / OVA 等不剥离（与正片保持不同 key）
   */
  static seriesKey(name: string): string {
    let s = TitleKey.base(name);
    if (s.length === 0) {
      return '';
    }
    s = TitleKey.stripSeason(s);
    // 反复剥离「结尾噪词 + 结尾年份」直到稳定——两者可能交替出现：
    //   「XXX粤语2026」→ 剥年份 → 「XXX粤语」→ 剥噪词 → 「XXX」
    let changed = true;
    while (changed) {
      changed = false;
      const a = TitleKey.stripTailNoise(s);
      if (a !== s) {
        s = a;
        changed = true;
      }
      const b = TitleKey.stripTailYear(s);
      if (b !== s) {
        s = b;
        changed = true;
      }
    }
    return s.length >= 2 ? s : '';
  }

  /**
   * 季号：无季标记返回 0（合并时按第 1 季处理）。
   * 第2部 / 第2辑 与 第2季 返回同一数字。
   */
  static seasonOf(name: string): number {
    const s = TitleKey.base(name);
    if (s.length === 0) {
      return 0;
    }
    const m = /第([0-9]+)季/.exec(s);
    if (m === null) {
      return 0;
    }
    const n = parseInt(m[1], 10);
    return (isNaN(n) || n <= 0) ? 0 : n;
  }

  /**
   * **展示用**基名：从原始片名去掉季标记与年份后缀，**保留原始大小写与标点**。
   *
   * 为什么单独需要：聚合卡的标题如果直接用第一条片名，单季条目会显示成
   * 「某某第三季」——用户看到就以为"没做合并"。用基名做标题才是正确的系列名。
   * （不能用 seriesKey：那是归一化后的内部 key，全小写且去掉了标点，不适合展示。）
   *
   * 结果过短时回退为原片名，绝不返回空串。
   */
  static displayBase(name: string): string {
    const raw = (name === undefined || name === null) ? '' : name.trim();
    if (raw.length === 0) {
      return '';
    }
    let s = raw;
    s = s.replace(/[（(【\[〔][^）)】\]〕]*[）)】\]〕]/g, '');          // 去括号内容
    s = s.replace(/第[一二三四五六七八九十0-9]+[季部辑]/g, '');          // 去季标记
    s = s.replace(/season\s*[0-9]+/gi, '');
    s = s.replace(/(^|[^a-zA-Z0-9])s\s*[0-9]{1,2}($|[^0-9a-zA-Z])/g, '$1');
    s = s.replace(/([^0-9])(19|20)[0-9]{2}$/, '$1');                    // 去尾部年份
    s = s.replace(/[\s\-_:：·、,，。.!！?？'"“”‘’~～|/\\]+$/, '');       // 去尾部残留标点
    s = s.replace(/\s{2,}/g, ' ').trim();
    return s.length >= 2 ? s : raw;
  }
}
