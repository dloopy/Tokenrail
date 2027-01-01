import Foundation

/// Decides when a plan limit deserves a notification. Deliberately quiet:
/// each kind fires at most once per limit window, and never for a limit that
/// will last until its reset anyway.
public struct LimitAlerts: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// At this pace it runs out before it resets.
        case runningOut
        /// Nearly gone, or gone.
        case nearlyOut
        /// A limit you had almost used up has started over.
        case reset
    }

    public struct Alert: Equatable, Sendable {
        public var id: String
        public var kind: Kind
        public var title: String
        public var body: String
        /// All of it in one short sentence, for the drop.
        public var line: String
    }

    struct Entry: Codable, Equatable, Sendable {
        var source: String
        var limit: String
        var resetsAt: Date
        var peak: Double
        var fired: Set<Kind> = []
    }

    var entries: [String: Entry] = [:]

    public init() {}

    static let paceFloor = 0.5
    static let nearlyOutLevel = 0.9
    static let resetWorthTelling = 0.8
    /// Don't announce a reset that happened long before the Mac woke up.
    static let resetNewsAge: TimeInterval = 12 * 3_600

    /// Updates the state from fresh readings and returns what to notify.
    public mutating func evaluate(_ readings: [TrackerReading], now: Date = Date(), clock: WallClock = .current) -> [Alert] {
        var alerts: [Alert] = []

        for (key, entry) in entries.sorted(by: { $0.key < $1.key }) where entry.resetsAt <= now {
            entries[key] = nil
            let others = readings.first { key == "\($0.id)|\(entry.limit)" }?.quotas.filter { $0.isKnown && $0.name != entry.limit } ?? []
            if entry.peak >= Self.resetWorthTelling, now.timeIntervalSince(entry.resetsAt) < Self.resetNewsAge,
               let body = Self.resetBody(others, now: now) {
                alerts.append(Alert(
                    id: "\(key)|reset", kind: .reset,
                    title: "\(entry.source): \(QuotaUsage.phrase(entry.limit)) reset",
                    body: body, line: "\(entry.source)’s \(QuotaUsage.phrase(entry.limit)) has reset."
                ))
            }
        }

        for reading in readings where reading.state == .ready {
            for quota in reading.quotas where quota.isKnown {
                guard let resetsAt = quota.resetsAt, resetsAt > now else { continue }
                let key = "\(reading.id)|\(quota.name)"
                var entry = entries[key] ?? Entry(source: reading.title, limit: quota.name, resetsAt: resetsAt, peak: 0)
                // Reported reset times wobble by seconds; a real new window moves a lot.
                let tolerance = Double(quota.windowMinutes ?? 60) * 60 / 2
                if abs(entry.resetsAt.timeIntervalSince(resetsAt)) > tolerance {
                    entry = Entry(source: reading.title, limit: quota.name, resetsAt: resetsAt, peak: 0)
                }
                entry.resetsAt = resetsAt
                entry.peak = max(entry.peak, quota.used)

                if let kind = Self.due(quota, now: now), !entry.fired.contains(kind), !entry.fired.contains(.nearlyOut) {
                    entry.fired.insert(kind)
                    alerts.append(Alert(
                        id: "\(key)|\(kind.rawValue)", kind: kind,
                        title: "\(reading.title): \(quota.percentText) of your \(QuotaUsage.phrase(quota.name)) used",
                        body: quota.paceText(now: now) ?? "Resets in \(Format.countdown(to: resetsAt, now: now))",
                        line: Headline.warning(reading.title, quota, now: now, clock: clock)
                            ?? "\(reading.title) is at \(quota.percentText) of its \(QuotaUsage.phrase(quota.name))."
                    ))
                }
                entries[key] = entry
            }
        }
        return alerts
    }

    /// What a reset changes for you, given the source's other limits. `nil`
    /// when one of them still stops you: then it's no news.
    private static func resetBody(_ others: [QuotaUsage], now: Date) -> String? {
        guard let tightest = others.max(by: { $0.used < $1.used }), tightest.used >= nearlyOutLevel else {
            return "This limit starts again from zero."
        }
        guard tightest.used < 1 else { return nil }
        let reset = tightest.resetsAt.map { ", resets in \(Format.countdown(to: $0, now: now))" } ?? ""
        return "Your \(QuotaUsage.phrase(tightest.name)) is at \(tightest.percentText)\(reset)."
    }

    static func due(_ quota: QuotaUsage, now: Date) -> Kind? {
        guard quota.isKnown else { return nil }
        let forecast = quota.forecast(now: now)
        if case .lasts = forecast { return nil }
        // Only a minimum is known, and at that level it might still last.
        if forecast == nil, quota.certainty == .atLeast { return nil }
        if quota.used >= nearlyOutLevel { return .nearlyOut }
        guard case .runsOut(let date) = forecast, quota.used >= paceFloor,
              let resetsAt = quota.resetsAt, let window = quota.windowMinutes,
              // A gap of a few minutes before the reset isn't worth a ping.
              resetsAt.timeIntervalSince(date) >= Double(window) * 60 * 0.05
        else { return nil }
        return .runningOut
    }

    // MARK: Persistence, so a relaunch doesn't repeat an alert

    public static func load(from url: URL) -> LimitAlerts {
        guard let data = try? Data(contentsOf: url) else { return LimitAlerts() }
        return (try? JSONDecoder().decode(LimitAlerts.self, from: data)) ?? LimitAlerts()
    }

    public func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? SecureFile.write(data, to: url)
    }
}
