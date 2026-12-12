import { Theme } from '../common/Theme';

/**
 * 设置页统一行组件 —— 全 App 设置项只允许以下 4 种交互形态：
 *   1. SettingSwitchRow  开关行：布尔项（图标 + 标题/副标 + Switch）
 *   2. SettingRadioRow   单选行：二级页里的互斥选项列表（标题 + 说明 + 选中勾）
 *                        ★多选项一律走「入口行 → 二级页纵向列表」，
 *                        不做横向展开的胶囊——横向排列放不下每一项的说明文字
 *   3. SettingNavRow     入口行：进入二级页（图标 + 标题/副标 + 当前值 + ›）
 *   4. SettingActionRow  动作行：执行动作/弹确认，不跳页（图标 + 标题/副标，无箭头）
 *
 * 统一视觉规范（改版基线，勿在页面里私自定义尺寸/颜色）：
 *   图标 20 × 20、主色；标题 15 常规色；副标/说明 11 弱色；
 *   行内边距左右 14、上下 12；分隔线 tv_divider、左缩进 46（与标题文字对齐）。
 */

/** 开关行：布尔配置项的标准形态 */
@Component
export struct SettingSwitchRow {
  icon: Resource = $r('app.media.ic_settings');
  title: string = '';
  sub: string = '';
  @Prop on: boolean = false;
  onToggle: (v: boolean) => void = () => {};

  build() {
    Row({ space: 12 }) {
      Image(this.icon)
        .width(20)
        .height(20)
        .fillColor($r('app.color.tv_primary'))
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(15)
          .fontColor($r('app.color.tv_text'))
        if (this.sub.length > 0) {
          Text(this.sub)
            .fontSize(11)
            .fontColor($r('app.color.tv_text_faint'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.on })
        .selectedColor($r('app.color.tv_primary'))
        .onChange((v: boolean) => {
          this.onToggle(v);
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
  }
}

/** 单选行：二级页里的互斥选项（标题 + 说明 + 选中勾；无图标的纯列表选项） */
@Component
export struct SettingRadioRow {
  title: string = '';
  desc: string = '';
  @Prop checked: boolean = false;
  onTap: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(this.title)
          .fontSize(15)
          .fontColor(this.checked ? $r('app.color.tv_primary') : $r('app.color.tv_text'))
        if (this.desc.length > 0) {
          Text(this.desc)
            .fontSize(11)
            .fontColor($r('app.color.tv_text_faint'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.checked) {
        Image($r('app.media.ic_check'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.tv_primary'))
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
    .onClick(() => {
      this.onTap();
    })
    // 无障碍：读屏朗读「标题 + 选中态」（Radio 行无 sub，用 checked 表达状态）
    .accessibilityText(`${this.title}${this.checked ? '，已选中' : ''}`)
  }
}

/** 入口行：进入二级页（可选展示当前值） */
@Component
export struct SettingNavRow {
  icon: Resource = $r('app.media.ic_settings');
  title: string = '';
  sub: string = '';
  @Prop value: string = '';
  onTap: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Image(this.icon)
        .width(20)
        .height(20)
        .fillColor($r('app.color.tv_primary'))
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(15)
          .fontColor($r('app.color.tv_text'))
        if (this.sub.length > 0) {
          Text(this.sub)
            .fontSize(11)
            .fontColor($r('app.color.tv_text_faint'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.value.length > 0) {
        Text(this.value)
          .fontSize(12)
          .fontColor($r('app.color.tv_text_sub'))
          .maxLines(1)
      }
      Image($r('app.media.ic_chevron_down'))
        .width(14)
        .height(14)
        .rotate({ angle: -90 })
        .fillColor($r('app.color.tv_text_faint'))
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
    .onClick(() => {
      this.onTap();
    })
    // 无障碍：读屏朗读「标题 + 副标题」（三种行都有 title/sub）
    .accessibilityText(`${this.title}${this.sub.length > 0 ? `，${this.sub}` : ''}`)
  }
}

/** 动作行：执行动作（清空/重置等），无箭头避免与跳页入口混淆 */
@Component
export struct SettingActionRow {
  icon: Resource = $r('app.media.ic_settings');
  title: string = '';
  @Prop sub: string = ''; // @Prop：副标题需支持动态（如"清空缓存"行的实时缓存大小）；无装饰成员只在创建时取值一次
  @Prop danger: boolean = false;
  onTap: () => void = () => {};

  build() {
    Row({ space: 12 }) {
      Image(this.icon)
        .width(20)
        .height(20)
        .fillColor(this.danger ? $r('app.color.tv_red') : $r('app.color.tv_primary'))
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(15)
          .fontColor(this.danger ? $r('app.color.tv_red') : $r('app.color.tv_text'))
        if (this.sub.length > 0) {
          Text(this.sub)
            .fontSize(11)
            .fontColor($r('app.color.tv_text_faint'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: Theme.SCALE_ROW })
    .onClick(() => {
      this.onTap();
    })
    // 无障碍：读屏朗读「标题 + 副标题」（三种行都有 title/sub）
    .accessibilityText(`${this.title}${this.sub.length > 0 ? `，${this.sub}` : ''}`)
  }
}
