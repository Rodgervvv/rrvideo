#if os(macOS)
import SwiftUI

// MARK: - iOS-only SwiftUI 名字在 macOS 上的等价物
//
// 共用源码里有 17 个文件用了 `navigationBarTitleDisplayMode(.inline)`，
// 9 个文件用 `.topBarTrailing`、6 个用 `.toolbarBackground(..., .navigationBar)`、
// 6 个用 `keyboardType` / `textInputAutocapitalization`。
// 这些在 macOS SDK 里**根本不存在**（不是 deprecated，是缺符号），
// `#if os(iOS)` 包住每个调用点会把 30+ 个文件改得面目全非。
//
// 这里用同名 shim 把它们抹平成 no-op（或映射到 macOS 的等价放置位）：
//   · iOS 构建完全不导入此文件 → iOS 行为逐字节不变；
//   · macOS 构建里这些修饰器语义上要么无意义（inline 标题、软键盘策略），
//     要么有原生等价物（topBarTrailing → .primaryAction）。
//
// ★不要在这里改动任何会影响 iOS 的符号：本文件整体包在 `#if os(macOS)` 内。

/// `navigationBarTitleDisplayMode` 在 Mac 上没有对应概念：标题大小由系统工具栏决定。
enum NavigationBarTitleDisplayMode {
    case automatic
    case inline
    case large
}

extension View {
    func navigationBarTitleDisplayMode(_ value: NavigationBarTitleDisplayMode) -> some View {
        self
    }

    /// 软键盘类型在 Mac 上无意义（硬件键盘）。
    func keyboardType(_ type: UIKeyboardType) -> some View {
        self
    }

    /// 自动大写策略同理：Mac 上由系统输入法自己管。
    func textInputAutocapitalization(_ style: TextInputAutocapitalization?) -> some View {
        self
    }

    /// `.insetGrouped` 列表样式在 macOS 不存在；`.inset` 是最接近的分组观感。
    func macInsetGroupedListStyle() -> some View {
        listStyle(.inset)
    }

    /// `.tabViewStyle(.page(indexDisplayMode: .never))` 在 macOS 不可用。
    func macPageTabViewStyle() -> some View { self }
}

/// 仅为了接住 `keyboardType(.URL)` 这类实参而存在的空枚举。
enum UIKeyboardType {
    case `default`
    case asciiCapable
    case URL
    case emailAddress
    case numberPad
}

enum TextInputAutocapitalization {
    case never
    case words
    case sentences
}

extension ToolbarPlacement {
    /// iOS 的 `.navigationBar` 放置位；macOS 工具栏没有分栏概念，等价 `.automatic`。
    static var navigationBar: ToolbarPlacement { .automatic }
}

extension ToolbarItemPlacement {
    /// iOS 的右上角 → macOS 的主操作位。
    static var topBarTrailing: ToolbarItemPlacement { .primaryAction }
    /// iOS 的左上角 → macOS 的导航位（返回键旁边）。
    static var topBarLeading: ToolbarItemPlacement { .navigation }
}

extension ListStyle where Self == PlainListStyle {
    /// iOS 的 `.insetGrouped`：macOS 没有同名样式，`.plain` + 分节是最接近的观感。
    static var insetGrouped: PlainListStyle { .plain }
}
#endif
