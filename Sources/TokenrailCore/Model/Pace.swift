import Foundation

/// Where a plan limit is heading if you keep using it at the average rate
/// since its window opened. "45% used" alone can't tell you whether to slow
/// down; this can.
public enum PaceForecast: Equatable, Sendable {
    /// Lasts until the reset, ending near `projected` (0 … 1).
    case lasts(projected: Double)
    /// Runs out before the reset, at about this time.
    case runsOut(at: Date)
    case usedUp

    /// Too little of the window has passed below this for a rate to mean much.
    static let minimumElapsed = 0.1

    /// `nil` when there's nothing sound to say: no known window or reset, or
    /// the window has only just opened.
    /// - Parameter measuredAt: when `used` was measured, if the limit has been
    ///   used since. The rate is taken up to then, so an old reading doesn't
    ///   look like a slow pace. The rest is always projected from now on: what
    ///   happened in between is unknown, and may be nothing.
    public static func make(
        used: Double, windowMinutes: Int?, resetsAt: Date?, measuredAt: Date?, now: Date
    ) -> PaceForecast? {
        guard let resetsAt, resetsAt > now, used.isFinite else { return nil }
        if used >= 1 { return .usedUp }
        guard let windowMinutes, windowMinutes > 0 else { return nil }
        let window = Double(windowMinutes) * 60
        let start = resetsAt.addingTimeInterval(-window)
        let elapsed = min(measuredAt ?? now, now).timeIntervalSince(start)
        guard elapsed / window >= minimumElapsed else { return nil }
        let rate = max(0, used) / elapsed
        let projected = used + rate * resetsAt.timeIntervalSince(now)
        if projected <= 1 { return .lasts(projected: projected) }
        return .runsOut(at: now.addingTimeInterval((1 - used) / rate))
    }
}

extension QuotaUsage {
    public func forecast(now: Date = Date()) -> PaceForecast? {
        guard isKnown else { return nil }
        let forecast = PaceForecast.make(
            used: used, windowMinutes: windowMinutes, resetsAt: resetsAt,
            measuredAt: certainty == .atLeast ? observedAt : nil, now: now
        )
        // A minimum can prove that a limit runs out, never that it lasts.
        if certainty == .atLeast, case .lasts = forecast { return nil }
        return forecast
    }

    /// "Weekly", "5-hour", or the model name for per-model quotas.
    public var shortName: String {
        name.hasSuffix(" limit") ? String(name.dropLast(" limit".count)) : name
    }

    /// "5-hour" or "weekly", next to its number. `nil` for per-model quotas.
    public var windowLabel: String? { name.hasSuffix(" limit") ? shortName.lowercased() : nil }

    /// `true` when it won't last until the reset.
    public func isAtRisk(now: Date = Date()) -> Bool {
        switch forecast(now: now) {
        case .runsOut, .usedUp: true
        case .lasts, nil: false
        }
    }

    /// "On pace for 61% by reset", "Runs out in 3h, resets in 9h".
    /// - Parameter withReset: leave out the reset time where it's already shown.
    public func paceText(now: Date = Date(), withReset: Bool = true) -> String? {
        guard let forecast = forecast(now: now), let resetsAt else { return nil }
        let reset = withReset ? ", resets in \(Format.countdown(to: resetsAt, now: now))" : ""
        switch forecast {
        case .lasts(let projected): return "On pace for \(Format.percent(projected)) by reset"
        case .usedUp: return "Used up\(reset)"
        case .runsOut(let date):
            let left = Format.countdown(to: date, now: now)
            return left == "now" ? "About to run out\(reset)" : "Runs out in \(left)\(reset)"
        }
    }

    /// One line under a limit: where it's heading, or else when it resets, or
    /// why there's no number.
    public func statusText(now: Date = Date()) -> String? {
        if hasJustReset(now: now) { return "Just reset" }
        if let pace = paceText(now: now) { return pace }
        let seen = observedAt.map { Format.age(of: $0, now: now) }
        let reset = resetsAt.map { "resets in \(Format.countdown(to: $0, now: now))" }
        switch certainty {
        case .current: return reset.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        case .atLeast: return ["At least this much" + (seen.map { ", read \($0)" } ?? ""), reset].compactMap(\.self).joined(separator: " · ")
        case .assumed: return "Should have reset" + (seen.map { ", last read \($0)" } ?? "")
        case .unknown: return "Used since the last reading" + (seen.map { ", \($0)" } ?? "")
        }
    }

    /// Sort key for "which limit should I worry about": used up, then running
    /// out (soonest first), then the highest level.
    func urgency(now: Date) -> (Int, Double) {
        switch forecast(now: now) {
        case .usedUp: (2, 0)
        case .runsOut(let date): (1, -date.timeIntervalSince(now))
        case .lasts, nil: (0, used)
        }
    }
}

extension Sequence where Element == QuotaUsage {
    /// The limit most likely to stop you, among those with a known level. One
    /// that has just reset, and hasn't been read since, only if there's no other.
    public func mostUrgent(now: Date = Date()) -> QuotaUsage? {
        let known = filter(\.isKnown), running = known.filter { $0.resetsAt.map { $0 > now } ?? true }
        return (running.isEmpty ? known : running).max { $0.urgency(now: now) < $1.urgency(now: now) }
    }
}

/// What the menu bar shows next to its ring.
public struct MenuBarSummary: Equatable, Sendable {
    public var text: String
    /// Ring fill, 0 … 1.
    public var fraction: Double
    /// The level was read, not assumed or missing.
    public var isMeasured = true
    /// Spoken by VoiceOver and shown as the tooltip.
    public var detail: String

    /// The limit most likely to stop you or, without plan limits, what you
    /// spent in the period. `nil` until something has loaded. Limits nobody has
    /// read stay a "—": money in their place would look like a level.
    public static func make(
        _ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod, now: Date = Date(), clock: WallClock = .current
    ) -> MenuBarSummary? {
        let limited = readings.filter(\.hasLevel)
        if let quota = limited.flatMap(\.quotas).mostUrgent(now: now),
           let owner = limited.first(where: { $0.quotas.contains(quota) }) {
            var text = quota.percentText
            if case .runsOut(let date) = quota.forecast(now: now) {
                text += date.timeIntervalSince(now) < 60 ? " · almost out" : " · out \(clock.short(date, now: now))"
            }
            let pace = quota.paceText(now: now).map { ". \($0)" } ?? ""
            return MenuBarSummary(text: text, fraction: quota.used, isMeasured: quota.certainty == .current || quota.certainty == .atLeast, detail: "\(owner.title) \(quota.name): \(quota.percentText) used\(pace)")
        }
        if let unread = readings.first(where: { $0.state == .ready && !$0.quotas.isEmpty }) {
            return MenuBarSummary(text: "—", fraction: 0, isMeasured: false, detail: "\(unread.title): no reading of your limits since you last used it")
        }
        let priced = readings.filter { $0.state == .ready && $0.hasCost }
        guard !priced.isEmpty else { return nil }
        let totals = ReadingBuilder.totals(priced)
        let money = Format.money(totals.spent, currency: currency)
        return MenuBarSummary(text: money, fraction: min(totals.fraction, 1), detail: "\(money) spent, \(period.title.lowercased())")
    }
}
