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
    /// The user has answered macOS's question. Until then a notification would
    /// be dropped, yet count as sent, so readings wait.
    private var hasAnswer = false
    private var waiting: [TrackerReading]?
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
        center?.requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            Task { @MainActor in self?.answered() }
        }
    }

    private func answered() {
        hasAnswer = true
        if let readings = waiting { update(readings) }
        waiting = nil
    }

    func update(_ readings: [TrackerReading]) {
        guard let center else { return }
        guard hasAnswer else {
            waiting = readings
            return
        }
        let before = alerts
        let due = alerts.evaluate(readings)
        if alerts != before { alerts.save(to: stateURL) }
        for alert in due {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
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
