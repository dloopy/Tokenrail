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
    /// - Parameter observedAt: when `used` was measured. The rate is taken up
    ///   to then, so an old snapshot doesn't look like a slow pace.
    public static func make(
        used: Double, windowMinutes: Int?, resetsAt: Date?, observedAt: Date?, now: Date
    ) -> PaceForecast? {
        guard let resetsAt, resetsAt > now, used.isFinite else { return nil }
        if used >= 1 { return .usedUp }
        guard let windowMinutes, windowMinutes > 0 else { return nil }
        let window = Double(windowMinutes) * 60
        let start = resetsAt.addingTimeInterval(-window)
        let elapsed = min(observedAt ?? now, now).timeIntervalSince(start)
        guard elapsed / window >= minimumElapsed else { return nil }
        let projected = max(0, used) / (elapsed / window)
        if projected <= 1 { return .lasts(projected: projected) }
        return .runsOut(at: max(now, start.addingTimeInterval(elapsed / used)))
    }
}

extension QuotaLine {
    public func forecast(now: Date = Date()) -> PaceForecast? {
        PaceForecast.make(used: used, windowMinutes: windowMinutes, resetsAt: resetsAt, observedAt: observedAt, now: now)
    }

    /// "Weekly", "5-hour", or the model name for per-model quotas.
    public var shortName: String {
        name.hasSuffix(" limit") ? String(name.dropLast(" limit".count)) : name
    }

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

extension Sequence where Element == QuotaLine {
    /// The limit most likely to stop you.
    public func mostUrgent(now: Date = Date()) -> QuotaLine? {
        self.max { $0.urgency(now: now) < $1.urgency(now: now) }
    }
}

/// What the menu bar shows next to its ring.
public struct MenuBarSummary: Equatable, Sendable {
    public var text: String
    /// Ring fill, 0 … 1.
    public var fraction: Double
    /// Spoken by VoiceOver and shown as the tooltip.
    public var detail: String

    /// The limit most likely to stop you or, without plan limits, what you
    /// spent in the period. `nil` until something has loaded.
    public static func make(_ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod, now: Date = Date()) -> MenuBarSummary? {
        let ready = readings.filter { $0.state == .ready }
        if let quota = ready.flatMap(\.quotas).mostUrgent(now: now),
           let owner = ready.first(where: { $0.quotas.contains(quota) }) {
            var text = Format.percent(quota.used)
            if case .runsOut(let date) = quota.forecast(now: now) { text += " · \(Format.countdown(to: date, now: now))" }
            let pace = quota.paceText(now: now).map { ". \($0)" } ?? ""
            return MenuBarSummary(text: text, fraction: quota.used, detail: "\(owner.title) \(quota.name): \(Format.percent(quota.used)) used\(pace)")
        }
        let priced = ready.filter(\.hasCost)
        guard !priced.isEmpty else { return nil }
        let totals = ReadingBuilder.totals(priced)
        let money = Format.money(totals.spent, currency: currency)
        return MenuBarSummary(text: money, fraction: min(totals.fraction, 1), detail: "\(money) spent, \(period.title.lowercased())")
    }
}
