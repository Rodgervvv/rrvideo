// 骨架屏：呼吸色块占位（详情/首页/搜索加载态）
@Component
export struct SkeletonBlock {
  @Prop w: Length = '100%';
  @Prop h: Length = 14;
  @Prop radius: number = 8;
  @State on: boolean = false;

  build() {
    Row()
      .width(this.w)
      .height(this.h)
      .borderRadius(this.radius)
      .backgroundColor($r('app.color.skeleton'))
      .opacity(this.on ? 1 : 0.45)
      .animation({ duration: 800, curve: Curve.EaseInOut, iterations: -1, playMode: PlayMode.Alternate })
      .onAppear(() => {
        this.on = true;
      })
  }
}

// 首页网格骨架：与真实列表（Grid + GridLayout.columns）同构，保证加载态与加载后的
// 列数/间距/左右边距完全一致 —— 此前用 Flex wrap + 固定右 margin，左边贴边、
// 右边多出一条空隙（用户反馈的骨架屏左右不对称就是它）。
@Component
export struct SkeletonGrid {
  build() {
    Column() {
      // ★不再渲染"分类 chips 占位"：分类行现在由头部（HeaderStack）真实渲染，
      //   骨架里再画一行就是重叠的假色块（用户反馈"下方占位出现数个类型的底色"）。
      //   下方只保留海报网格占位。

      // 海报网格占位（4 行 12 张）：Grid 等分列，与真实列表同构
      Grid() {
        ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], (i: number) => {
          GridItem() {
            Column({ space: 8 }) {
              SkeletonBlock({ h: 158, radius: 12 })
              SkeletonBlock({ w: '82%', h: 14 })
              SkeletonBlock({ w: '46%', h: 14 })
            }
          }
        }, (i: number) => `${i}`)
      }
      .columnsTemplate('1fr 1fr 1fr')
      .columnsGap(10)
      .rowsGap(14)
      .width('100%')
      .height(760)
      .padding({ left: 14, right: 14 })
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .padding({ top: 8, bottom: 20 })
  }
}

// 详情页骨架：头部 + 简介 + 选集行
@Component
export struct SkeletonDetail {
  build() {
    Column({ space: 20 }) {
      Row({ space: 14 }) {
        SkeletonBlock({ w: 112, h: 152, radius: 12 })
        Column({ space: 10 }) {
          SkeletonBlock({ w: '72%', h: 20 })
          SkeletonBlock({ w: '52%', h: 13 })
          SkeletonBlock({ w: '40%', h: 13 })
          SkeletonBlock({ w: '88%', h: 13 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 14, right: 14 })

      Column({ space: 8 }) {
        SkeletonBlock({ w: 60, h: 16 })
        SkeletonBlock({ w: '100%', h: 13 })
        SkeletonBlock({ w: '96%', h: 13 })
        SkeletonBlock({ w: '60%', h: 13 })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ left: 14, right: 14 })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 20 })
  }
}

// 搜索结果骨架：横向海报行 × 2
@Component
export struct SkeletonSearchRows {
  build() {
    Column({ space: 16 }) {
      ForEach([0, 1], (r: number) => {
        Column({ space: 10 }) {
          SkeletonBlock({ w: '40%', h: 16 })
          Row({ space: 10 }) {
            ForEach([0, 1, 2], (c: number) => {
              Column({ space: 6 }) {
                SkeletonBlock({ w: 106, h: 142, radius: 12 })
                SkeletonBlock({ w: 106, h: 12 })
              }
            }, (c: number) => `${r}_${c}`)
          }
          .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(12)
        .backgroundColor($r('app.color.tv_bg_card'))
        .borderRadius(12)
      }, (r: number) => `row${r}`)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 8 })
  }
}
