import SwiftUI
import UIKit

/// Controls dynamic portrait/landscape orientation locking for the phone fullscreen handlebar dashboard.
@MainActor
final class OrientationController {
    static let shared = OrientationController()

    private(set) var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown

    private init() {}

    func lockLandscape() {
        orientationLock = .landscape
        applyGeometryUpdate(.landscape)
    }

    func unlockAll() {
        orientationLock = .allButUpsideDown
        applyGeometryUpdate(.portrait)
    }

    private func applyGeometryUpdate(_ mask: UIInterfaceOrientationMask) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
            windowScene.requestGeometryUpdate(prefs) { _ in }
        }
    }
}

/// AppDelegate bridge supplying `OrientationController.shared.orientationLock` to UIKit.
final class AppOrientationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            OrientationController.shared.orientationLock
        }
    }
}
