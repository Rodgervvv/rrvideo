import { AbilityConstant, AbilityStage } from '@kit.AbilityKit';
import { AggCache } from '../common/AggCache';
import { SearchCache } from '../common/SearchCache';
import { PosterCache } from '../common/PosterCache';
import { AppState } from '../model/AppState';
import { Logger } from '../common/Logger';

const TAG: string = 'AppAbilityStage';

/**
 * 模块级组件管理器（API 9+，module.json5 的 module.srcEntry 指向本文件）。
 *
 * 目前只做一件事：在系统内存压力回调里**释放可重建的纯内存缓存**。
 * 为什么放这里而不是 UIAbility：onMemoryLevel 是 AbilityStage 的进程级回调，
 * UIAbility 虽然也有同名回调，但本工程只有一个 Ability 且长期常驻，
 * 放 AbilityStage 能覆盖“Ability 尚未创建/已销毁”的窗口期。
 *
 * ★红线（与交接文档 §3.3/§4.3 一致）：
 *   - 不碰收藏/历史/续播（持久化数据）；
 *   - 不碰播放器实例/投屏会话；
 *   - 回调里只做轻量释放，不做同步网络/大量 IO（文档明确提醒会阻塞主线程）。
 */
export default class AppAbilityStage extends AbilityStage {
  onCreate(): void {
    Logger.info(TAG, 'onCreate');
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    Logger.info(TAG, `onMemoryLevel: ${level}`);
    // MEMORY_LEVEL_MODERATE=0 / LOW=1 / CRITICAL=2；
    // API 24 起还有 UI_HIDDEN=3 / BACKGROUND_MODERATE=4 / BACKGROUND_LOW=5。
    // 这里用 >= LOW 作为“开始回收”的门槛，MODERATE 只记录，避免频繁清缓存导致列表反复重拉。
    if (level >= AbilityConstant.MemoryLevel.MEMORY_LEVEL_LOW) {
      const aggBefore = AggCache.size();
      const searchBefore = SearchCache.size();
      AggCache.clear();
      SearchCache.clear();
      Logger.info(TAG, `trim caches: agg ${aggBefore} -> 0, search ${searchBefore} -> 0`);
    }
    if (level >= AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL) {
      // 极端压力：把待落盘数据刷下去，并把**两个池按同一比例**砍半
      //（用 trimToRatio 而非固定 30MB：固定值会只砍一个池，高清被清空后首屏又要重下大图）
      AppState.flushNow();
      PosterCache.trimToRatio(0.5);
    }
  }
}
