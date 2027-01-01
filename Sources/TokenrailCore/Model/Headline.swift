import Foundation

/// The sentence at the top of the panel: can you keep going? It never claims
/// more than the readings do.
public struct Headline: Equatable, Sendable {
    public var text: String
    /// One line of context. May be empty.
    public var detail: String
    /// The source it's about: the panel opens on it.
    public var sourceID: String?
    /// A limit won't last until its reset.
    public var isWarning: Bool

    init(_ text: String, _ detail: String = "", about source: TrackerReading? = nil, isWarning: Bool = false) {
        self.text = text
        self.detail = detail
        sourceID = source?.id
        self.isWarning = isWarning
    }

    /// Below this, a limit still leaves room for real work.
    static let roomLevel = 0.8
    /// A reset is news for this long. An unused tool would repeat it forever.
    static let freshAge: TimeInterval = 2 * 3_600

    public static func make(
        _ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod, now: Date = Date(), clock: WallClock = .current
    ) -> Headline {
        // A source that's still loading may already know its limits.
        let limited = readings.filter { $0.hasLevel && !$0.quotas.isEmpty }
        let known = limited.filter { $0.bindingQuota != nil }
        guard !limited.isEmpty else { return money(readings, currency: currency, period: period) }
        guard let tightest = known.flatMap(\.quotas).mostUrgent(now: now),
              let owner = known.first(where: { $0.quotas.contains(tightest) })
        else { return unread(limited) }

        let limit = QuotaUsage.phrase(tightest.name)
        let warning = warning(owner.title, tightest, now: now, clock: clock) ?? ""
        switch tightest.forecast(now: now) {
        case .usedUp:
            return Headline(
                warning, join("That’s your \(limit).", room(readings, besides: owner, now: now)),
                about: owner, isWarning: true
            )
        case .runsOut(let date):
            let gap = tightest.resetsAt.map { "That’s \(Format.countdown(to: $0, now: date)) before your \(limit) resets." } ?? ""
            return Headline(
                warning, join(gap, room(readings, besides: owner, now: now)),
                about: owner, isWarning: true
            )
        case .lasts, nil:
            break
        }

        if let (source, reset, ended) = justReset(known, now: now) {
            return Headline(
                "\(source.title) should be fresh again.",
                "Its \(QuotaUsage.phrase(reset.name)) was due to reset \(clock.moment(ended, now: now)). The next reading will confirm it.",
                about: source
            )
        }

        let minimums = known.flatMap { source in source.quotas.filter { $0.certainty == .atLeast }.map { (source, $0) } }
        if let (source, quota) = minimums.max(by: { $0.1.used < $1.1.used }) {
            let read = quota.observedAt.map { "Its \(QuotaUsage.phrase(quota.name)) was last read \(Format.age(of: $0, now: now)), and you’ve used it since." }
            return Headline("\(source.title) is at \(Format.percent(quota.used)) or more.", read ?? "", about: source)
        }

        // Also a tool on a plan that hasn't told its limits at all. Billed
        // sources have none.
        let unknown = readings.filter { source in
            if source.quotas.contains(where: { !$0.isKnown }) { return true }
            if case .failed = source.state { return true }
            return source.quotas.isEmpty && source.isEstimate
        }
        let reset = tightest.resetsAt.map { ", resets \(clock.moment($0, now: now))" } ?? ""
        let detail = join(
            "The tightest is \(owner.title)’s \(limit): \(tightest.percentText)\(reset).",
            unknown.isEmpty ? "" : "No reading from \(list(unknown.map(\.title)))."
        )
        let levels = known.flatMap(\.quotas).filter(\.isKnown)
        let allLast = levels.allSatisfy { quota in
            if case .lasts = quota.forecast(now: now) { return true }
            return quota.certainty == .assumed
        }
        let text = if allLast {
            unknown.isEmpty ? "Nothing runs out before it resets." : "Nothing known runs out before it resets."
        } else if tightest.used < roomLevel {
            "You have room for now."
        } else {
            "It’s too early to tell how long this lasts."
        }
        return Headline(text, detail, about: owner)
    }

    /// What stops you, and when. `nil` for a limit that isn't forecast to.
    static func warning(_ title: String, _ quota: QuotaUsage, now: Date, clock: WallClock) -> String? {
        switch quota.forecast(now: now) {
        case .usedUp: "\(title) is used up\(quota.resetsAt.map { " until \(clock.time($0, now: now))" } ?? "")."
        case .runsOut(let date): "\(title) runs out around \(clock.time(date, now: now))."
        case .lasts, nil: nil
        }
    }

    private static func unread(_ sources: [TrackerReading]) -> Headline {
        Headline(
            "No reading from \(list(sources.map(\.title))) yet.",
            "You’ve used \(sources.count == 1 ? "it" : "them") since the last one. The numbers come back with the next.",
            about: sources.first
        )
    }

    private static func justReset(_ sources: [TrackerReading], now: Date) -> (TrackerReading, QuotaUsage, Date)? {
        sources.flatMap { source in
            source.quotas.compactMap { quota in quota.endedAt.map { (source, quota, $0) } }
        }
        .filter { $0.1.certainty == .assumed && (0...freshAge).contains(now.timeIntervalSince($0.2)) }
        .max { $0.2 < $1.2 }
    }

    /// "Codex has room.": every one of its limits is known and comfortable.
    private static func room(_ readings: [TrackerReading], besides source: TrackerReading, now: Date) -> String {
        let free = readings.filter { other in
            other.id != source.id && other.hasLevel && !other.quotas.isEmpty && other.quotas.allSatisfy {
                $0.isKnown && $0.certainty != .atLeast && $0.used < roomLevel && !$0.isAtRisk(now: now)
            }
        }
        guard !free.isEmpty else { return "" }
        return "\(list(free.map(\.title))) \(free.count == 1 ? "has" : "have") room."
    }

    private static func money(_ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod) -> Headline {
        let priced = readings.filter { $0.state == .ready && $0.hasCost }
        guard !priced.isEmpty else {
            if readings.contains(where: { if case .loading = $0.state { true } else { false } }) { return Headline("Reading your usage…") }
            let reasons = readings.compactMap { reading in
                if case .failed(let why) = reading.state { "\(reading.title): \(why)" } else { nil }
            }
            return Headline("No numbers right now.", reasons.first ?? "")
        }
        let totals = ReadingBuilder.totals(priced)
        let when = period == .today ? "today" : "in the \(period.title.lowercased())"
        let typical = priced.allSatisfy { $0.budgetBasis == .typicalDay }
        let against = typical ? "a typical \(period.noun)" : "your budget"
        return Headline(
            "\(Format.money(totals.spent, currency: currency)) spent \(when).",
            totals.budget > 0 ? "That’s \(Format.percent(totals.fraction)) of \(against)." : ""
        )
    }

    /// "Codex", "Codex and Antigravity", "A, B and C".
    private static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func join(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: " ") }
}
