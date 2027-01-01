import Foundation

/// Decides when a plan limit deserves a notification. Deliberately quiet:
/// at most two per limit window, one when it's heading to run out and one when
/// it's nearly gone, and none for a limit that will last until its reset.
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
        /// Whose limit, and which.
        public var sourceID: String
        public var limit: String
        public var title: String
        public var body: String
        /// All of it in one short sentence, for the drop.
        public var line: String
        /// What to do about it: who else could take over.
        public var alternative: Alternative?
    }

    public struct Alternative: Equatable, Sendable {
        public var sourceID: String
        /// "Codex has room · 30% used".
        public var text: String

        public init(sourceID: String, text: String) {
            self.sourceID = sourceID
            self.text = text
        }

        /// The source with the most room, by its tightest limit. One that was
        /// read comes before one that should have reset.
        static func best(_ readings: [TrackerReading], besides id: String, now: Date) -> Alternative? {
            let free = Headline.withRoom(readings, besides: id, now: now)
            if let source = free.read.min(by: { $0.fraction < $1.fraction }), let level = source.bindingQuota?.percentText {
                return Alternative(sourceID: source.id, text: "\(source.title) has room · \(level) used")
            }
            return free.assumed.first.map { Alternative(sourceID: $0.id, text: "\($0.title) should have room") }
        }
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
               let body = Self.resetBody(others, now: now, clock: clock) {
                // Its time has come. Whether it did, the next reading tells.
                let limit = QuotaUsage.phrase(entry.limit)
                alerts.append(Alert(
                    id: "\(key)|reset", kind: .reset, sourceID: String(key.dropLast(entry.limit.count + 1)), limit: entry.limit,
                    title: "\(entry.source): \(limit) should have reset",
                    body: body, line: "\(entry.source)’s \(limit) should have reset."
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
                    alerts.append(Self.warning(kind, reading, quota, among: readings, now: now, clock: clock))
                }
                entries[key] = entry
            }
        }
        return alerts
    }

    /// Clock times, as a notification may be read long after it came.
    private static func warning(_ kind: Kind, _ reading: TrackerReading, _ quota: QuotaUsage, among readings: [TrackerReading], now: Date, clock: WallClock) -> Alert {
        let limit = QuotaUsage.phrase(quota.name)
        let level = quota.certainty == .atLeast ? "\(Format.percent(quota.used)) or more" : quota.percentText
        let reset = quota.resetsAt.map { clock.moment($0, now: now) } ?? ""
        let body: String, line: String
        switch quota.forecast(now: now) {
        case .usedUp:
            body = "Resets \(reset)."
            line = Headline.warning(reading.title, quota, now: now, clock: clock) ?? ""
        case .runsOut(let date):
            let out = "runs out around \(clock.time(date, now: now))"
            body = "\(out.prefix(1).uppercased() + out.dropFirst()), resets \(reset)."
            line = kind == .nearlyOut ? "\(reading.title) is at \(level) and \(out)." : "\(reading.title) \(out)."
        case .lasts, nil:
            body = "Resets \(reset)."
            line = "\(reading.title) is at \(level) of its \(limit)."
        }
        return Alert(
            id: "\(reading.id)|\(quota.name)|\(kind.rawValue)", kind: kind, sourceID: reading.id, limit: quota.name,
            title: "\(reading.title): \(level) of your \(limit) used", body: body, line: line,
            alternative: .best(readings, besides: reading.id, now: now)
        )
    }

    /// A warning that had to wait, with today's numbers. `nil` once it's no
    /// longer true.
    public static func updated(_ alert: Alert, _ readings: [TrackerReading], now: Date = Date(), clock: WallClock = .current) -> Alert? {
        guard let reading = readings.first(where: { $0.id == alert.sourceID && $0.state == .ready }),
              let quota = reading.quotas.first(where: { $0.name == alert.limit }),
              quota.resetsAt.map({ $0 > now }) == true, let kind = due(quota, now: now)
        else { return nil }
        return warning(kind, reading, quota, among: readings, now: now, clock: clock)
    }

    /// What a reset changes for you, given the source's other limits. `nil`
    /// when one of them still stops you: then it's no news.
    private static func resetBody(_ others: [QuotaUsage], now: Date, clock: WallClock) -> String? {
        guard let tightest = others.max(by: { $0.used < $1.used }), tightest.used >= nearlyOutLevel else {
            return "It should start again from zero."
        }
        guard tightest.used < 1 else { return nil }
        let reset = tightest.resetsAt.map { ", resets \(clock.moment($0, now: now))" } ?? ""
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
