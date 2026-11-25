import UIKit

/// Keeps the browsing/detail UI portrait while allowing the full player to rotate.
final class OrientationManager {
    static let shared = OrientationManager()

    private(set) var mask: UIInterfaceOrientationMask = .portrait

    private init() {}

    func setPlayerFullscreen(_ enabled: Bool) {
        let target: UIInterfaceOrientationMask = enabled ? .allButUpsideDown : .portrait
        guard target != mask else { return }
        mask = target

        DispatchQueue.main.async {
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows {
                    window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                }
                scene.requestGeometryUpdate(
                    .iOS(interfaceOrientations: target),
                    errorHandler: { _ in }
                )
            }
        }
    }
}

final class RRVideoAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationManager.shared.mask
    }
}
