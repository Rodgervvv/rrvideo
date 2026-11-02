import { vibrator } from '@kit.SensorServiceKit';

// 触觉反馈：主操作/切换类按钮的轻触觉。
// ohos.permission.VIBRATE 为 normal 级 system_grant 权限，module.json5 声明即得；
// 无振动器设备（平板/2in1）调用静默失败，不影响交互。
export class Haptic {
  // 轻点：选择类（分类/分集/开关）
  static light(): void {
    Haptic.fire(8);
  }

  // 中等：主操作确认（收藏/换源/搜索）
  static medium(): void {
    Haptic.fire(18);
  }

  private static fire(duration: number): void {
    try {
      vibrator.startVibration(
        { type: 'time', duration: duration },
        { usage: 'touch' }
      ).catch(() => {});
    } catch (e) {
      // 无振动器设备：静默
    }
  }
}
