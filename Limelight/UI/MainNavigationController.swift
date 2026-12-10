import UIKit

/// The root navigation controller. It lets the top view controller, such as the stream,
/// decide the home indicator, system edge gestures, pointer lock and orientation lock.
@objc(MainNavigationController)
final class MainNavigationController: UINavigationController {
    override var childForHomeIndicatorAutoHidden: UIViewController? { topViewController }

    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { topViewController }

    override var childViewControllerForPointerLock: UIViewController? { topViewController }

    @available(iOS 26, *)
    override var childForInterfaceOrientationLock: UIViewController? { topViewController }

    /// Asks UIKit to read the forwarded preferences again after the top view controller changes.
    @objc func topViewControllerPreferencesDidChange() {
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfPrefersPointerLocked()
        if #available(iOS 26, *) {
            setNeedsUpdateOfPrefersInterfaceOrientationLocked()
        }
    }
}
