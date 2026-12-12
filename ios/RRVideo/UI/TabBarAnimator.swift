import SwiftUI
#if os(iOS)
import UIKit


/// 给 SwiftUI TabView 的系统 Tab 栏补上原生感的显隐动画。
///
/// SwiftUI 的 `.toolbar(.hidden, for: .tabBar)` 是直接闪现/闪没；这里仍然保留系统
/// Liquid Glass TabBar，只在根页/二级页切换时动画控制它的隐藏与出现：
///   · 隐藏：TabBar 向下收起直到不可见；
///   · 出现：从底部向上弹回；
///   · 使用 UIKit spring（非线性），完成后再隐藏/显示，避免硬切。
private final class TabBarAnimatorController: UIViewController {
    private weak var hostTabBarController: UITabBarController?
    private var isConfigured = false
    private var isVisible = true

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        configure()
        DispatchQueue.main.async { [weak self] in self?.configure() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        configure()
    }

    private func configure() {
        guard !isConfigured,
              let host = Self.findTabBarController(from: view?.window?.rootViewController) else {
            return
        }
        // ★这里必须用刚找到的 host：`UIViewController.tabBarController` 查的是**祖先**
        //   UITabBarController，而 SwiftUI 把本控制器放在 TabView 内容层里，
        //   祖先链上并没有它 —— 写成 `self.hostTabBarController = tabBarController`
        //   会一直赋 nil，隐藏/显示动画实际从未执行（16:xx 的整页截图里二级页 Tab 栏仍在）。
        hostTabBarController = host
        isConfigured = true
        // 初始状态按当前页面刷新一次。
        setVisible(isVisible, animated: false)
    }

    static func findTabBarController(from root: UIViewController?) -> UITabBarController? {
        guard let root else { return nil }
        if let tabBarController = root as? UITabBarController {
            return tabBarController
        }
        for child in root.children {
            if let hit = findTabBarController(from: child) {
                return hit
            }
        }
        if let presented = root.presentedViewController {
            return findTabBarController(from: presented)
        }
        return nil
    }

    func setVisible(_ visible: Bool, animated: Bool = true) {
        isVisible = visible
        guard let tabBar = hostTabBarController?.tabBar else { return }

        if !animated {
            tabBar.isHidden = !visible
            tabBar.alpha = visible ? 1 : 0
            tabBar.transform = .identity
            return
        }

        if visible {
            if !tabBar.isHidden, tabBar.transform == .identity { return }
            tabBar.isHidden = false
            tabBar.alpha = 0
            tabBar.transform = CGAffineTransform(translationX: 0, y: tabBar.frame.height)
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0,
                options: [.curveEaseInOut, .allowUserInteraction]
            ) {
                tabBar.alpha = 1
                tabBar.transform = .identity
            }
        } else {
            if tabBar.isHidden { return }
            UIView.animate(
                withDuration: 0.36,
                delay: 0,
                usingSpringWithDamping: 0.90,
                initialSpringVelocity: 0,
                options: [.curveEaseOut, .allowUserInteraction]
            ) {
                tabBar.alpha = 0
                tabBar.transform = CGAffineTransform(translationX: 0, y: tabBar.frame.height)
            } completion: { _ in
                tabBar.isHidden = true
                tabBar.alpha = 1
                tabBar.transform = .identity
            }
        }
    }
}

struct TabBarAnimator: UIViewControllerRepresentable {
    var isVisible: Bool

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = TabBarAnimatorController()
        controller.setVisible(isVisible, animated: false)
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        (uiViewController as? TabBarAnimatorController)?.setVisible(isVisible, animated: true)
    }
}

extension View {
    /// 根页/二级页切换时，给系统 Tab 栏做下收/上弹动画。
    func animatedTabBarVisibility(isVisible: Bool) -> some View {
        background(TabBarAnimator(isVisible: isVisible).frame(width: 0, height: 0))
    }
}

#else
/// macOS 没有底部 Tab 栏（改成左侧栏），显隐动画不需要。
struct TabBarAnimator: View {
    var isVisible: Bool

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
    }
}

extension View {
    func animatedTabBarVisibility(isVisible: Bool) -> some View {
        background(TabBarAnimator(isVisible: isVisible).frame(width: 0, height: 0))
    }
}
#endif
