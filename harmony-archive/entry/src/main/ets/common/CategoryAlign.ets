import { TypeClass } from '../model/Models';

/**
 * 分类别名组：同一语义在不同源里的不同叫法。
 *
 * 说明：不同源的分类 id 完全不同，聚合时必须把「当前分类」映射到每个源自己的 typeId。
 * 这里**只做精确匹配 + 别名组匹配**，刻意不做"双向包含"这类模糊匹配——
 * 否则「电影」会匹配上「电影解说」，把不相关内容混进电影分类。
 * 匹配不到的分类名 → 该源在本次聚合中跳过（宁可少一个源，也不混内容）。
 */
const ALIAS_GROUPS: string[][] = [
  ['电影', '电影片', '影片', '高清电影', '电影频道'],
  ['电视剧', '连续剧', '剧集', '电视连续剧', '国产剧', '欧美剧', '日韩剧'],
  ['综艺', '综艺片', '综艺节目', '真人秀', '综艺频道'],
  ['动漫', '动画', '动画片', '番剧', '国漫', '日漫'],
  ['纪录片', '记录片', '记录', '纪实'],
  ['短剧', '微短剧', '竖屏短剧'],
  ['体育', '体育赛事', '体育频道'],
  ['新闻', '新闻资讯', '资讯'],
  ['少儿', '儿童', '亲子', '少儿频道'],
  ['电影解说', '影视解说', '解说']
];

export class CategoryAlign {
  /**
   * 把「当前分类名」映射到目标源自己的 typeId。
   * @returns 匹配到的 typeId；空串表示该源没有这个分类，调用方应跳过该源。
   */
  static matchTypeId(classes: TypeClass[], targetName: string): string {
    const target = targetName.trim();
    if (target.length === 0 || classes.length === 0) {
      return '';
    }
    // 1) 精确匹配
    for (let i = 0; i < classes.length; i++) {
      if (classes[i].typeName.trim() === target) {
        return classes[i].typeId;
      }
    }
    // 2) 别名组匹配
    const group = CategoryAlign.aliasGroupOf(target);
    if (group !== null) {
      for (let i = 0; i < classes.length; i++) {
        const n = classes[i].typeName.trim();
        for (let j = 0; j < group.length; j++) {
          if (n === group[j]) {
            return classes[i].typeId;
          }
        }
      }
    }
    return '';
  }

  private static aliasGroupOf(name: string): string[] | null {
    for (let i = 0; i < ALIAS_GROUPS.length; i++) {
      const g = ALIAS_GROUPS[i];
      for (let j = 0; j < g.length; j++) {
        if (g[j] === name) {
          return g;
        }
      }
    }
    return null;
  }
}
