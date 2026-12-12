import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 顶部滚动边缘的渐进模糊。
///
/// 目标是 Photos 那种「无边界」顶栏：不是画一个毛玻璃矩形，而是
/// 在 ScrollView 顶部叠一层模糊，用渐变 mask 让它从顶部最强、向下自然消失。
/// iOS 26+ 优先使用系统 `.scrollEdgeEffectStyle(.soft, for: .top)`；
/// iOS 17–25 用这个 UIKit 兜底。
///
/// macOS：用 `NSVisualEffectView`（材质 .underWindowBackground）实现同一观感；
/// 没有刘海/状态栏，默认高度也更矮。
struct ScrollEdgeBlur: View {
    var maxHeight: CGFloat = 120
    /// `true` = 顶部最强、向下淡出；`false` = 底部最强、向上淡出。
    var edge: Edge = .top
    #if os(iOS)
    var style: UIBlurEffect.Style = .systemThinMaterialDark
    #else
    var style: NSVisualEffectView.Material = .underWindowBackground
    #endif

    var body: some View {
        ScrollEdgeBlurRepresentable(style: style, edge: edge)
            .frame(maxWidth: .infinity)
            .frame(height: maxHeight)
            .allowsHitTesting(false)
    }
}

#if os(iOS)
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
        configureMask()
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureMask() {
        maskLayer.colors = [
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(0.82).cgColor,
            UIColor.black.withAlphaComponent(0.48).cgColor,
            UIColor.black.withAlphaComponent(0.18).cgColor,
            UIColor.clear.cgColor
        ]
        maskLayer.locations = [0, 0.24, 0.52, 0.78, 1]
        layer.mask = maskLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = bounds
        maskLayer.startPoint = edge == .bottom ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0.5, y: 0)
        maskLayer.endPoint = edge == .bottom ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0.5, y: 1)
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
#else
/// macOS 版：`NSVisualEffectView` + 同一套渐变 mask。
private final class ScrollEdgeBlurView: NSView {
    private let effectView = NSVisualEffectView()
    private let maskLayer = CAGradientLayer()
    private var edge: Edge

    init(style: NSVisualEffectView.Material, edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        effectView.material = style
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        addSubview(effectView)
        let colors: [CGColor] = [
            NSColor.black.cgColor,
            NSColor.black.withAlphaComponent(0.82).cgColor,
            NSColor.black.withAlphaComponent(0.48).cgColor,
            NSColor.black.withAlphaComponent(0.18).cgColor,
            NSColor.clear.cgColor
        ]
        maskLayer.colors = colors
        maskLayer.locations = [0, 0.24, 0.52, 0.78, 1]
        layer?.mask = maskLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = bounds
        maskLayer.startPoint = edge == .bottom ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0.5, y: 0)
        maskLayer.endPoint = edge == .bottom ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0.5, y: 1)
        CATransaction.commit()
    }
}

private struct ScrollEdgeBlurRepresentable: NSViewRepresentable {
    var style: NSVisualEffectView.Material
    var edge: Edge

    func makeNSView(context: Context) -> NSView {
        ScrollEdgeBlurView(style: style, edge: edge)
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
#endif

extension View {
    /// 统一给页面加顶部滚动边缘效果：
    /// iOS 26+ 交给系统 `.soft`（现在所有带返回键的页面都使用系统导航栏，系统认识它）；
    /// iOS 17–25 用 `ScrollEdgeBlur` 渐进模糊兜底；macOS 走 NSVisualEffectView 分支。
    @ViewBuilder
    func immersiveScrollEdge(top: CGFloat = 118) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            overlay(alignment: .top) {
                ScrollEdgeBlur(maxHeight: top)
                    .ignoresSafeArea(edges: .top)
            }
        }
        #else
        // macOS 不需要 iOS 的「导航栏滚动边缘模糊」：窗口有自己的标题栏，
        // 再加一层 NSVisualEffectView 只会在页面顶部压出一条不透明的黑带（实机确认）。
        self
        #endif
    }
}
