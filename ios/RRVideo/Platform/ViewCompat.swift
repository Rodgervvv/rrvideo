import SwiftUI

// MARK: - 三处「iOS 有、macOS 没有」的修饰器别名（iOS 侧转发到原生实现）
//
// 这些调用点在共用视图里只有三处，改成别名比给每个文件加 `#if os(iOS)` 干净：
//   · `statusBarHidden`    —— QR 扫描页全屏；
//   · `.toolbar(.hidden)`  —— 搜索 sheet 隐藏导航栏；
//   · `.tabViewStyle(.page)` —— 首页 Hero 轮播。
// iOS 上别名转发到原生修饰器，行为零变化；macOS 上退化为 no-op（见 MacSwiftUIShim）。

#if os(iOS)
extension View {
    /// `.statusBarHidden(_:)` 的跨平台名字。
    @ViewBuilder
    func statusBarHiddenMacSafe(_ hidden: Bool) -> some View {
        statusBarHidden(hidden)
    }

    /// `.fullScreenCover(...)` 的跨平台名字。
    @ViewBuilder
    func fullScreenCoverMacSafe<Cover: View>(isPresented: Binding<Bool>,
                                            onDismiss: (() -> Void)? = nil,
                                            @ViewBuilder content: @escaping () -> Cover) -> some View {
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }

    /// `.toolbar(.hidden, for:)` 的跨平台名字。
    @ViewBuilder
    func toolbarHiddenMacSafe(_ placement: ToolbarPlacement) -> some View {
        toolbar(.hidden, for: placement)
    }
}

/// 首页 Hero 的翻页样式：iOS 上就是 `.tabViewStyle(.page(indexDisplayMode: .never))`。
struct HeroPageStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.tabViewStyle(.page(indexDisplayMode: .never))
    }
}
#endif


#if os(macOS)
extension View {
    func statusBarHiddenMacSafe(_ hidden: Bool) -> some View { self }
    func toolbarHiddenMacSafe(_ placement: ToolbarPlacement) -> some View { self }
    /// macOS 没有 fullScreenCover；用 sheet 呈现（扫码页在 Mac 上是一个文件选择表单）。
    func fullScreenCoverMacSafe<Cover: View>(isPresented: Binding<Bool>,
                                            onDismiss: (() -> Void)? = nil,
                                            @ViewBuilder content: @escaping () -> Cover) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
    }
}

/// 首页 Hero 在 macOS 上不做翻页：Hero 区改为单张大图（点击进入详情），
/// 轮播的手势与分页控件在桌面端并不成立。
struct HeroPageStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
    }
}
#endif
