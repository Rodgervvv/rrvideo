import { BackupExtensionAbility, BundleVersion } from '@kit.CoreFileKit';
import { Logger } from '../common/Logger';

const TAG: string = 'BackupExtension';

/**
 * 系统备份/恢复扩展（换机克隆、系统备份共用）。
 *
 * 只备份 preferences（收藏/历史/配置源/续播），不备份海报缓存（cacheDir 系统默认不备份）。
 * 空实现即可：具体备份范围由 resources/base/profile/backup_config.json 的 includes 决定。
 */
export default class BackupExtension extends BackupExtensionAbility {
  onBackup(): void {
    Logger.info(TAG, 'onBackup');
  }

  onRestore(bundleVersion: BundleVersion): void {
    Logger.info(TAG, `onRestore version=${bundleVersion.code}`);
  }
}
