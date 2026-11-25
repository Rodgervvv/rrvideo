import SwiftUI
import UIKit

/// Restores the system-style left-edge back gesture on pages that hide the navigation bar.
///
/// ★只在**二级页**挂这个修饰器：一级 tab 的根页没有「上一页」，挂上去只会让左滑落空
///   并误震一下（用户 2026-11-26 明确要求去掉）。`SearchView` 因此按 `isRoot` 条件挂载。
private struct EdgeSwipeBackModifier: ViewModifier {
    var haptic: Bool
    var action: () -> Void

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            Color.clear
                .frame(width: 26)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16, coordinateSpace: .global)
                        .onEnded { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard dx > 72, dx > abs(dy) * 1.35 else { return }
                            if haptic {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                            action()
                        }
                )
        }
    }
}

extension View {
    /// - Parameter haptic: 是否给一次轻微震动（设置项「左滑返回震动」）。
    func edgeSwipeBack(haptic: Bool = true, _ action: @escaping () -> Void) -> some View {
        modifier(EdgeSwipeBackModifier(haptic: haptic, action: action))
    }
}
