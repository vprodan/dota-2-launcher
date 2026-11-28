// The notification when work ends while the window is hidden or behind other windows (the text and when: Help.swift,
// workEndNotification). Posted with UserNotifications when the user allowed it; otherwise (denied, not asked yet, or the
// system refuses this copy of the app) the Dock icon bounces once instead. The permission is asked for only when work
// first runs `notifyThreshold` seconds (askNotifyPermissionNow), never at launch. Clicking the notification shows the
// window. Nothing here runs in --preview, with --quiet or in the no-window modes (main.swift calls it only from the
// window's work).
//
// Found 2026-11-27 with a throw-away ad hoc signed probe app (codesign --sign -, as `make dist` signs): macOS accepts
// such an app and shows its permission alert when it runs from an ordinary folder (Applications, a checkout); run from
// /private/tmp it refuses it ("Notifications are not allowed for this application", usernoted: "Failed to find or
// validate client"), which is likely also what a translocated copy (opened from Downloads with the quarantine flag) gets.
// Delivery after "Allow" was not checked. Hence the Dock bounce whenever the settings do not say authorized.
import Cocoa
import UserNotifications

final class WorkAlert: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WorkAlert()
    private var asked = false
    /// Shows the window (set by the launcher).
    var showWindow: (() -> Void)?

    /// UserNotifications needs a real app bundle (it ends a process without one); the window mode always runs from it.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil || Bundle.main.bundleURL.pathExtension != "app" ? nil : UNUserNotificationCenter.current()
    }

    /// At launch in the window mode: a click on a notification from an earlier run also comes here.
    func attach() { center?.delegate = self }

    /// Called while work runs: asks once, when the work has run long enough.
    func askIfDue(workSeconds: TimeInterval) {
        guard askNotifyPermissionNow(workSeconds: workSeconds, asked: asked, windowMode: !previewMode) else { return }
        asked = true
        guard let center = center else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return } // asked in an earlier run: the answer stands
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                log("notifications: \(granted ? "allowed" : "not allowed")\(error.map { " (\($0.localizedDescription))" } ?? "")")
            }
        }
    }

    /// Posts `text`, or bounces the Dock icon when notifications are not allowed.
    func post(_ text: String) {
        log("work ended, window not in front: \(text)")
        guard let center = center else { bounce(); return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                DispatchQueue.main.async { self.bounce() }
                return
            }
            let content = UNMutableNotificationContent()
            content.body = text
            content.sound = .default
            // one notification at a time: a later end replaces the earlier one
            center.add(UNNotificationRequest(identifier: "work-ended", content: content, trigger: nil)) { error in
                if let error = error {
                    log("notifications: not posted (\(error.localizedDescription)); the Dock icon bounces instead")
                    DispatchQueue.main.async { self.bounce() }
                }
            }
        }
    }

    /// Bounces the Dock icon once (only while the app is not active; macOS ignores it otherwise).
    private func bounce() { NSApp.requestUserAttention(.informationalRequest) }

    // MARK: UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { self.showWindow?() }
        completionHandler()
    }

    /// The app is active but the window hidden or behind (the only case it is posted while active): show it as a banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if #available(macOS 11.0, *) { completionHandler([.banner, .sound]) } else { completionHandler([.alert, .sound]) }
    }
}
