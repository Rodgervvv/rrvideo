import { TypeClass } from '../model/Models';

/**
 * 两级分类表恢复。
 *
 * 背景：部分 Apple CMS 源的 ac=list 只返回扁平 class 数组（完全没有 type_pid），
 * 结果是首页顶部堆起几十个平铺分类 chip，点击后也拿不到「类型」筛选维度。
 * 这类源本身是两级结构（电影 → 动作片/喜剧片/…），只是 API 不吐 type_pid。
 *
 * 策略（**仅在整表都没有 type_pid 时才启用**；带 pid 的源一律以源数据为准，绝不推断）：
 *   1. 苹果 CMS 惯例：一级大类总在数组**最前面且连续**（电影/电视剧/综艺/动漫…），
 *      因此只在「开头的连续块」里识别一级名——避免把作为子项的「纪录片」「动画片」
 *      误判成一级，从而吞掉电视剧/动漫的子分类。
 *   2. 子项归属按**名称关键词**判定（苹果 CMS 的强约定）：
 *      动作片→电影、大陆剧→电视剧、大陆综艺→综艺、国产动漫→动漫。
 *      ⚠️ 不能用「跟随上一个一级」的写法：一级块会把游标推到最后一个大类，
 *      导致全部子项都挂到最后一个大类下（实测踩过这个坑，children 恒为 0）。
 *   3. 关键词不命中时，沿用「上一个已归属条目的父级」；仍无则保持一级（安全兜底）。
 *   4. 名称以独立标记开头（体育/赛事/预告/演唱会/4K…）的条目提升为一级，
 *      避免尾部的独立分类全被挂到大类下。
 *
 * 推断失败（开头连续块里一级名 <2 个）时返回 0 并保持平铺，不影响可达性。
 */
export class ClassTree {
  /** 一级大类名（仅在开头连续块内做精确匹配） */
  private static readonly ROOTS: string[] = [
    '电影', '电影片', '连续剧', '剧集', '电视剧', '电视剧片',
    '综艺', '综艺片', '动漫', '动漫片', '动画', '动画片', '纪录片', '记录片'
  ];

  /** 独立一级标记：名称以此**开头**即提升为一级 */
  private static readonly MARKS: string[] = [
    '体育', '赛事', '预告', '斯诺克', '演唱会', '写真', '课堂', '4k',
    '有声', '直播', '热舞', '邵氏', '两性', '知识', '影视', '短剧'
  ];

  private static isRootName(name: string): boolean {
    const t = name.trim().toLowerCase();
    for (let i = 0; i < ClassTree.ROOTS.length; i++) {
      if (t === ClassTree.ROOTS[i]) {
        return true;
      }
    }
    return false;
  }

  private static isMarkedRoot(name: string): boolean {
    const t = name.trim().toLowerCase();
    for (let i = 0; i < ClassTree.MARKS.length; i++) {
      if (t.indexOf(ClassTree.MARKS[i]) === 0) {
        return true;
      }
    }
    return false;
  }

  /**
   * 一级大类对应的子项关键词。
   * 顺序即优先级：「动漫/动画」放在「电影/片」之前，否则「动画电影」会被判成电影的子项。
   */
  private static keywordsOf(rootName: string): string[] {
    const n = rootName.trim().toLowerCase();
    if (n === '动漫' || n === '动漫片' || n === '动画' || n === '动画片') {
      return ['动漫', '动画'];
    }
    if (n === '综艺' || n === '综艺片') {
      return ['综艺'];
    }
    if (n === '电视剧' || n === '电视剧片' || n === '连续剧' || n === '剧集') {
      return ['电视剧', '连续剧', '剧'];
    }
    if (n === '电影' || n === '电影片') {
      return ['电影', '片'];
    }
    if (n === '纪录片' || n === '记录片') {
      return ['纪录'];
    }
    return [n];
  }

  /** 是否整表都没有 type_pid（或全为 '0'/空）——只有这种才需要恢复 */
  static isFlat(list: TypeClass[]): boolean {
    for (let i = 0; i < list.length; i++) {
      const p = list[i].typePid;
      if (p.length > 0 && p !== '0') {
        return false;
      }
    }
    return true;
  }

  /**
   * 就地写入 typePid，构建两级结构。
   * 只补「父级缺失」的条目——已有明确父级的条目一律尊重源数据不动。
   * （早期版本要求整表都没有 pid 才推断，导致「部分缺 pid」的源被整体跳过：
   *  缺 pid 的子分类被当成一级，children 也为空 → 父类无内容时的子类聚合兜底不触发）
   * @return 被补上父级的条目数量；0 表示未做任何改动
   */
  static inferFlatHierarchy(list: TypeClass[]): number {
    if (list.length < 3) {
      return 0;
    }
    let missing = 0;
    for (let i = 0; i < list.length; i++) {
      if (list[i].typePid.length === 0) {
        missing++;
      }
    }
    if (missing < 2) {
      return 0; // 没有可补的
    }
    // 1) 开头连续块：从 index 0 起连续命中一级名的最长前缀
    let block = 0;
    while (block < list.length && ClassTree.isRootName(list[block].typeName)) {
      block++;
    }
    if (block < 2) {
      return 0; // 不是两级表，保持原样以免误伤真平铺源
    }
    // 2) 关键词 → 一级 id 映射表（扁平存储，ArkTS 避免 Map 遍历 API 差异）
    const kw: string[] = [];
    for (let i = 0; i < block; i++) {
      const kws = ClassTree.keywordsOf(list[i].typeName);
      for (let k = 0; k < kws.length; k++) {
        kw.push(kws[k]);
        kw.push(list[i].typeId);
      }
    }
    let lastPid = list[block - 1].typeId;
    let assigned = 0;
    for (let i = 0; i < list.length; i++) {
      const c = list[i];
      if (i < block) {
        if (c.typePid.length === 0) {
          c.typePid = '0';
        }
        continue;
      }
      // 源已给出明确父级：尊重它
      if (c.typePid.length > 0 && c.typePid !== '0') {
        lastPid = c.typePid;
        continue;
      }
      if (ClassTree.isMarkedRoot(c.typeName)) {
        c.typePid = '0';
        lastPid = c.typeId;
        continue;
      }
      // 关键词匹配
      const nm = c.typeName.trim().toLowerCase();
      let pid = '';
      for (let k = 0; k + 1 < kw.length; k += 2) {
        if (nm.indexOf(kw[k]) >= 0) {
          pid = kw[k + 1];
          break;
        }
      }
      if (pid.length === 0) {
        pid = lastPid; // 沿用上一个已归属条目的父级
      }
      if (pid.length > 0) {
        c.typePid = pid;
        lastPid = pid;
        assigned++;
      }
      // 仍未归属：保持原样（安全兜底，不影响可达性）
    }
    return assigned;
  }
}
