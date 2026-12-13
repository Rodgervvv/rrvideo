#if os(macOS)
import SwiftUI

// MARK: - macOS 液态玻璃 / 原生观感
//
// macOS 26+ 提供系统 Liquid Glass（`glassEffect` / `GlassEffectContainer`），
// 与 iOS 26 是同一套材质。这里把它包成修饰器与容器，供壳层按版本选用；
// macOS 14–25 退回系统材质（`.ultraThinMaterial`）—— 观感接近，且完全由系统绘制。

extension View {
    /// 鼠标悬停可交互的玻璃胶囊/圆角底。macOS 26+ 走 Liquid Glass，低版本走系统材质。
    @ViewBuilder
    func macGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            } else if interactive {
                self.glassEffect(.regular.interactive(), in: Capsule())
            } else {
                self.glassEffect(.regular, in: Capsule())
            }
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        }
    }

    /// 圆角矩形玻璃底（检查器卡片、浮层）。
    @ViewBuilder
    func macGlassRounded(_ radius: CGFloat = 10, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular,
                             in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            self
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                )
        }
    }
}

/// macOS 26+ 的玻璃合并容器；低版本原样返回。
struct MacGlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
#endif
