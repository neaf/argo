import AppKit
import ArgoCore

/// One live Argo per user: a second launch tells the first one to show its panel and exits, so
/// two processes never poll and write the same list (docs/AppKit panel and menu bar.md "One
/// running Argo"). AppDelegate calls it only when `LaunchMode.checksSingleInstance` is true.
@MainActor
enum SingleInstance {
    /// False when another Argo was launched first: it has been asked to show itself and this
    /// process should exit. True otherwise; `onShow` then runs whenever a later launch asks.
    static func claim(onShow: @escaping @MainActor () -> Void) -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier else { return true }
        let show = Notification.Name(bundleId + ".show")
        func instance(_ app: NSRunningApplication) -> InstanceRule.Instance {
            InstanceRule.Instance(pid: app.processIdentifier, launched: app.launchDate)
        }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).map(instance)
        if InstanceRule.yields(instance(.current), to: others) != nil {
            // Delivered even while the first Argo is inactive, when AppKit holds back distributed
            // notifications.
            DistributedNotificationCenter.default().postNotificationName(show, object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
            return false
        }
        DistributedNotificationCenter.default().addObserver(forName: show, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onShow() }
        }
        return true
    }
}
