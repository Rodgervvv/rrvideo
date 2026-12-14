import SwiftUI
import UIKit

/// 顶部滚动边缘的渐进模糊。
///
/// 目标是 Photos 那种「无边界」顶栏：不是画一个毛玻璃矩形，而是
/// 在 ScrollView 顶部叠一层模糊，用渐变 mask 让它从顶部最强、向下自然消失。
/// iOS 26+ 优先使用系统 `.scrollEdgeEffectStyle(.soft, for: .top)`；
/// iOS 17–25 用这个 UIKit 兜底。
struct ScrollEdgeBlur: View {
    var maxHeight: CGFloat = 120
    /// `true` = 顶部最强、向下淡出；`false` = 底部最强、向上淡出。
    var edge: Edge = .top
    var style: UIBlurEffect.Style = .systemThinMaterialDark

    var body: some View {
        ScrollEdgeBlurRepresentable(style: style, edge: edge)
            .frame(maxWidth: .infinity)
            .frame(height: maxHeight)
            .allowsHitTesting(false)
    }
}

private final class ScrollEdgeBlurView: UIView {
    private let effectView = UIVisualEffectView()
    private let maskLayer = CAGradientLayer()
    private var edge: Edge

    init(style: UIBlurEffect.Style, edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        effectView.effect = UIBlurEffect(style: style)
        effectView.isUserInteractionEnabled = false
        addSubview(effectView)

        maskLayer.colors = [
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(0.82).cgColor,
            UIColor.black.withAlphaComponent(0.48).cgColor,
            UIColor.black.withAlphaComponent(0.18).cgColor,
            UIColor.clear.cgColor
        ]
        maskLayer.locations = [0, 0.24, 0.52, 0.78, 1]
        maskLayer.startPoint = CGPoint(x: 0.5, y: 0)
        maskLayer.endPoint = CGPoint(x: 0.5, y: 1)
        layer.mask = maskLayer
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = bounds
        if edge == .bottom {
            maskLayer.startPoint = CGPoint(x: 0.5, y: 1)
            maskLayer.endPoint = CGPoint(x: 0.5, y: 0)
        } else {
            maskLayer.startPoint = CGPoint(x: 0.5, y: 0)
            maskLayer.endPoint = CGPoint(x: 0.5, y: 1)
        }
        CATransaction.commit()
    }
}

private struct ScrollEdgeBlurRepresentable: UIViewRepresentable {
    var style: UIBlurEffect.Style
    var edge: Edge

    func makeUIView(context: Context) -> UIView {
        ScrollEdgeBlurView(style: style, edge: edge)
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

extension View {
    /// 统一给页面加顶部滚动边缘效果：
    /// iOS 26+ 交给系统 `.soft`（现在所有带返回键的页面都使用系统导航栏，系统认识它）；
    /// iOS 17–25 用 `ScrollEdgeBlur` 渐进模糊兜底。
    @ViewBuilder
    func immersiveScrollEdge(top: CGFloat = 118) -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            overlay(alignment: .top) {
                ScrollEdgeBlur(maxHeight: top)
                    .ignoresSafeArea(edges: .top)
            }
        }
    }
}
