import AppKit
import TokenrailCore
import UserNotifications

/// Turns `LimitAlerts` decisions into a line from the menu bar or a macOS
/// notification. Everything stays on this Mac. Does nothing when run outside an app bundle (`swift run`),
/// where the notification centre isn't available.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let stateURL: URL
    private var alerts: LimitAlerts
    private let center: UNUserNotificationCenter?
    /// The user has answered macOS's question. Until then a notification would
    /// be dropped, so it waits.
    private var hasAnswer = false
    private var waiting: [LimitAlerts.Alert] = []
    /// Clicking a notification opens the panel.
    var onOpen: (() -> Void)?
    /// Shows a line under the menu bar. `false` if it can't be seen there.
    var onDrop: ((String) -> Bool)?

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
        waiting.forEach(notify)
        waiting = []
    }

    func update(_ readings: [TrackerReading], style: AlertStyle) {
        guard center != nil, style != .off else { return }
        let before = alerts
        let due = alerts.evaluate(readings)
        if alerts != before { alerts.save(to: stateURL) }
        for alert in due {
            // A reset can wait until you look. Running out can't.
            if style == .drop, alert.kind != .reset, onDrop?(alert.line) == true { continue }
            notify(alert)
        }
    }

    private func notify(_ alert: LimitAlerts.Alert) {
        guard hasAnswer else { return waiting.append(alert) }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        center?.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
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
