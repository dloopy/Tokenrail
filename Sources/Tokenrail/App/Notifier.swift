import AppKit
import TokenrailCore
import UserNotifications

/// Turns `LimitAlerts` decisions into a line from the menu bar or a macOS
/// notification. Everything stays on this Mac. Does nothing when run outside an
/// app bundle (`swift run`), where the notification centre isn't available.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let stateURL: URL
    private var alerts: LimitAlerts
    private let center: UNUserNotificationCenter?
    /// The user has answered macOS's question. Until then a notification would
    /// be dropped, so it waits.
    private var hasAnswer = false
    private var waiting: [LimitAlerts.Alert] = []
    /// Could be shown neither way: the menu bar was hidden and notifications
    /// are off. They get another chance with every reading, while still true.
    private var unseen: [LimitAlerts.Alert] = []
    /// Clicking a notification opens the panel.
    var onOpen: (() -> Void)?
    /// Shows a line under the menu bar, or calls back if it can't be seen there.
    var onDrop: ((LimitAlerts.Alert, @escaping () -> Void) -> Void)?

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
        waiting.forEach { notify($0, orKeep: $0.kind != .reset) }
        waiting = []
    }

    func update(_ readings: [TrackerReading], style: AlertStyle) {
        guard center != nil, style != .off else { return unseen = [] }
        let before = alerts
        let due = alerts.evaluate(readings)
        if alerts != before { alerts.save(to: stateURL) }
        let again = unseen.filter { old in !due.contains { $0.sourceID == old.sourceID && $0.limit == old.limit } }
            .compactMap { LimitAlerts.updated($0, readings) }
        unseen = []
        for alert in due + again {
            // A reset can wait until you look. Running out can't.
            if style == .drop, alert.kind != .reset, let onDrop {
                onDrop(alert) { [weak self] in self?.notify(alert, orKeep: true) }
            } else {
                notify(alert)
            }
        }
    }

    private func notify(_ alert: LimitAlerts.Alert, orKeep: Bool = false) {
        guard hasAnswer else { return waiting.append(alert) }
        center?.getNotificationSettings { [weak self] settings in
            let isAllowed = settings.authorizationStatus != .denied && settings.authorizationStatus != .notDetermined
            Task { @MainActor in
                if isAllowed { self?.post(alert) } else if orKeep { self?.unseen.append(alert) }
            }
        }
    }

    private func post(_ alert: LimitAlerts.Alert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = [alert.body, alert.alternative.map { $0.text + "." }].compactMap(\.self).joined(separator: " ")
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
