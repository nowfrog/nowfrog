import UIKit

/// The app is portrait; a video playing in Photos may turn to landscape. UIKit asks the app delegate which
/// orientations are allowed, and that answer wins over the Info.plist (which stays portrait).
@MainActor
enum AppOrientation {
    private(set) static var mask: UIInterfaceOrientationMask = .portrait

    /// Allows landscape (the screen follows the phone), or goes back to portrait at once.
    static func allowLandscape(_ on: Bool) {
        let next: UIInterfaceOrientationMask = on ? .allButUpsideDown : .portrait
        guard next != mask else { return }
        mask = next
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var top = window.rootViewController
                while let c = top {
                    c.setNeedsUpdateOfSupportedInterfaceOrientations()
                    top = c.presentedViewController
                }
            }
            if !on { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in } }
        }
    }
}

final class NowfrogAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppOrientation.mask
    }
}
