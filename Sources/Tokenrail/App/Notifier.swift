import AppKit
import TokenrailCore
import UserNotifications

/// Turns `LimitAlerts` decisions into macOS notifications. Everything stays
/// on this Mac. Does nothing when run outside an app bundle (`swift run`),
/// where the notification centre isn't available.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let stateURL: URL
    private var alerts: LimitAlerts
    private let center: UNUserNotificationCenter?
    /// Clicking a notification shows the rail.
    var onOpen: (() -> Void)?

    init(stateURL: URL = SecureFile.supportDirectory().appending(path: "limit-alerts.json")) {
        self.stateURL = stateURL
        alerts = LimitAlerts.load(from: stateURL)
        center = Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
        super.init()
        center?.delegate = self
    }

    /// Asks once; macOS remembers the answer.
    func requestPermission() {
        center?.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func update(_ readings: [TrackerReading]) {
        let before = alerts
        let due = alerts.evaluate(readings)
        if alerts != before { alerts.save(to: stateURL) }
        for alert in due {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            center?.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .sound] }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run { onOpen?() }
    }
}
