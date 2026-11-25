import SwiftUI
import UIKit

/// Restores the system-style left-edge back gesture on pages that hide the navigation bar.
private struct EdgeSwipeBackModifier: ViewModifier {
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
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            action()
                        }
                )
        }
    }
}

extension View {
    func edgeSwipeBack(_ action: @escaping () -> Void) -> some View {
        modifier(EdgeSwipeBackModifier(action: action))
    }
}
