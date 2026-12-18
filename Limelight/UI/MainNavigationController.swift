import UIKit

/// The root navigation controller. It lets the top view controller, such as the stream,
/// decide the status bar, home indicator, system edge gestures, pointer lock and orientations.
@objc(MainNavigationController)
final class MainNavigationController: UINavigationController {
    override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }

    override var childForStatusBarHidden: UIViewController? { topViewController }

    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { topViewController }

    override var childViewControllerForPointerLock: UIViewController? { topViewController }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        topViewController?.supportedInterfaceOrientations ?? super.supportedInterfaceOrientations
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        topViewController?.preferredInterfaceOrientationForPresentation ?? super.preferredInterfaceOrientationForPresentation
    }

    @available(iOS 26, *)
    override var childForInterfaceOrientationLock: UIViewController? { topViewController }

    /// Asks UIKit to read the forwarded preferences again after the top view controller changes.
    @objc func topViewControllerPreferencesDidChange() {
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfPrefersPointerLocked()
        if #available(iOS 26, *) {
            setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        }
    }
}
