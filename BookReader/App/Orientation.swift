import UIKit

/// Which ways the app may turn, decided per window rather than per device:
/// - iPad and the iPhone Duo's open inner screen have room for two panes, so they turn every way, everywhere.
/// - A regular iPhone and the Duo's outer screen stay portrait, except in the reader (sideways spreads).
/// Folding or unfolding the Duo changes the window, so `refresh()` runs again from the shell.
@MainActor
enum OrientationLock {
    /// True while the reader is open: narrow screens may turn sideways for spreads.
    private(set) static var readerOpen = false

    private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// A window is wide when its shorter side fits two panes: the Duo's inner screen is 626 pt,
    /// an iPad at least 744. The Duo's outer screen (466) and every other iPhone (440 or less) are narrow.
    static func isWide(_ window: UIWindow?) -> Bool {
        if isPad { return true }
        guard let scene = window?.windowScene else { return false }
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        return min(size.width, size.height) >= 600
    }

    static func mask(for window: UIWindow?) -> UIInterfaceOrientationMask {
        if isPad { return .all }
        if readerOpen || isWide(window) { return .allButUpsideDown }
        return .portrait
    }

    static func allowLandscape(_ allowed: Bool) {
        readerOpen = allowed
        refresh()
    }

    /// Asks every window for its orientations again. A narrow window left sideways outside the reader
    /// (for example after closing the Duo while the library was in landscape) turns back to portrait.
    static func refresh() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            guard !isPad, !readerOpen, !isWide(scene.windows.first) else { continue }
            if scene.effectiveGeometry.interfaceOrientation.isLandscape {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask(for: window) }
    }
}
