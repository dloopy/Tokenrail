import Foundation

/// Every limit at a glance: a row per source, a column for its short window and
/// one for its long window. What belongs in neither gets a line of its own.
public struct LimitTable: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        /// The limit it's about. `nil` for money, and when there's nothing.
        public var quota: QuotaUsage?
        /// "63%", "€0.58" or "—".
        public var value: String
        /// Which limit, where there's no column to say so.
        public var label: String?
        /// "↻ 21:40", "out 21:40": when it's back or, if sooner, when it ends.
        /// The same with less detail after it, for when there's no room.
        public var notes: [String] = []
        /// 0 … 1. `nil` when nobody has measured it.
        public var fill: Double?
        /// Used up, or it won't last.
        public var isWarning = false
        /// For VoiceOver and the tooltip.
        public var spoken: String
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public var reading: TrackerReading
        /// One per column. Empty when the source has nothing in any of them.
        public var cells: [Cell?]
        /// Across all the columns: a limit with another window than the rest
        /// have, the tightest of its quotas per model, or its spend.
        public var lines: [Cell]
        public var id: String { reading.id }
    }

    /// "5-hour", "Weekly". Empty when nobody has windows.
    public var columns: [String]
    public var rows: [Row]

    /// A table of one level would only repeat what's under it.
    public var isNeeded: Bool { rows.count > 1 || (rows.first.map { $0.cells.compactMap(\.self).count + $0.lines.count } ?? 0) > 1 }

    public init(_ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod, now: Date = Date(), clock: WallClock = .current) {
        let windows = readings.flatMap(\.quotas).filter { $0.windowMinutes != nil }
        let columns = [windows.filter { $0.windowMinutes! <= 1_440 }, windows.filter { $0.windowMinutes! > 1_440 }].compactMap(Self.commonLabel)
        self.columns = columns
        rows = readings.map { reading in
            guard reading.hasWindows else {
                return Row(reading: reading, cells: [], lines: [.summary(reading, currency: currency, period: period, now: now, clock: clock)])
            }
            let limits = reading.orderedLimits
            let cells = columns.map { column in
                limits.first { $0.shortName == column }.map { Cell.limit($0, of: reading, now: now, clock: clock) }
            }
            let others = limits.filter { !columns.contains($0.shortName) }.map { Cell.limit($0, of: reading, label: $0.shortName, now: now, clock: clock) }
            return Row(reading: reading, cells: cells.contains { $0 != nil } ? cells : [], lines: others)
        }
    }

    /// The limits of a source to list under the table, besides the one `shown`
    /// in full. The table has all of them, but for quotas per model.
    public func rest(of reading: TrackerReading, besides shown: QuotaUsage?) -> [QuotaUsage] {
        if isNeeded, reading.hasWindows { return [] }
        return reading.orderedLimits.filter { $0.name != shown?.name }
    }

    /// What most of them are called. Of two, the shortest.
    private static func commonLabel(_ quotas: [QuotaUsage]) -> String? {
        Dictionary(grouping: quotas, by: \.shortName).max { a, b in
            a.value.count != b.value.count ? a.value.count < b.value.count
                : (a.value[0].windowMinutes ?? 0, a.key) > (b.value[0].windowMinutes ?? 0, b.key)
        }?.key
    }
}

extension LimitTable.Cell {
    fileprivate static func limit(_ quota: QuotaUsage, of reading: TrackerReading, label: String? = nil, now: Date, clock: WallClock) -> Self {
        var notes = quota.resetsAt.map { ["↻ \(clock.short($0, now: now))", "↻ \(clock.tight($0, now: now))"] } ?? []
        var isWarning = false
        let isOver = quota.hasJustReset(now: now)
        switch (quota.certainty, quota.forecast(now: now)) {
        case _ where isOver: notes = ["just reset"]
        case (.assumed, _): notes = ["likely reset"]
        case (.unknown, _): notes = ["not read"]
        case (_, .usedUp): isWarning = true
        case (_, .runsOut(let date)):
            isWarning = true
            notes = date.timeIntervalSince(now) < 60 ? ["almost out"] : ["out \(clock.short(date, now: now))", "out \(clock.tight(date, now: now))"]
        default: break
        }
        let level = quota.isKnown && !isOver ? "\(quota.percentText) used" : "level unknown"
        return Self(
            quota: quota, value: isOver ? "—" : quota.percentText, label: label, notes: notes.reduce(into: []) { if $0.last != $1 { $0.append($1) } },
            fill: isOver ? nil : quota.measuredLevel, isWarning: isWarning,
            spoken: "\(reading.title), \(QuotaUsage.phrase(quota.name)): \(level)" + (quota.statusText(now: now).map { ". \($0)" } ?? "")
        )
    }

    /// For a source without windows: its tightest quota, or its spend.
    fileprivate static func summary(_ reading: TrackerReading, currency: CurrencyCode, period: UsagePeriod, now: Date, clock: WallClock) -> Self {
        let spoken = reading.spokenSummary(currency: currency)
        guard reading.hasLevel else { return Self(value: reading.state.isLoading ? "…" : "—", notes: [reading.state.isLoading ? "reading" : "couldn’t be read"], spoken: spoken) }
        if reading.isQuota {
            guard let quota = reading.quotas.mostUrgent(now: now) ?? reading.quotas.first else { return Self(value: "—", notes: ["not read"], spoken: spoken) }
            return limit(quota, of: reading, label: quota.shortName, now: now, clock: clock)
        }
        let share = Format.percent(reading.budgetFraction), measure = reading.budgetBasis == .fixed ? "budget" : "a typical \(period.noun)"
        return Self(
            value: Format.money(reading.spent, currency: currency), notes: reading.budget > 0 ? ["\(share) of \(measure)", share] : [],
            fill: min(max(reading.budgetFraction, 0), 1), isWarning: reading.isOverBudget, spoken: spoken
        )
    }
}

extension TrackerReading {
    public var hasWindows: Bool { quotas.contains { $0.windowMinutes != nil } }

    /// The limit to show in full: the one you picked or else the one most likely
    /// to stop you, as in the menu bar. Quotas per model have no window to show.
    public func shownQuota(preferring name: String? = nil, now: Date = Date()) -> QuotaUsage? {
        guard hasWindows else { return nil }
        return quotas.first { $0.name == name } ?? quotas.mostUrgent(now: now) ?? orderedLimits.first
    }

    /// Every limit in a place of its own: the shortest window first. Quotas per
    /// model have none, and there can be many, so the fullest of those first.
    public var orderedLimits: [QuotaUsage] {
        quotas.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.windowMinutes != y.windowMinutes { return x.windowMinutes ?? .max < y.windowMinutes ?? .max }
            let isModel = x.windowMinutes == nil
            let p = isModel && x.isKnown ? x.used : -1, q = isModel && y.isKnown ? y.used : -1
            return p == q ? a.offset < b.offset : p > q
        }.map(\.element)
    }
}
