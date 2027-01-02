import Foundation

/// One model's slice of a tracker, in the display currency.
public struct ModelLine: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var spent: Double
    /// Share of the tracker's spend, 0 … 1.
    public var share: Double
    public var tokens: Int64

    public init(id: String, name: String, spent: Double, share: Double, tokens: Int64) {
        self.id = id
        self.name = name
        self.spent = spent
        self.share = share
        self.tokens = tokens
    }
}

/// One project's spend across every local source, in the display currency.
public struct ProjectLine: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public var name: String
    public var spent: Double
    /// Share of all spend that has a project, 0 … 1.
    public var share: Double
    /// Stands for all the smaller ones.
    public var isRest = false
}

/// Everything the UI needs to draw one ring and its detail card, already in
/// the display currency.
public struct TrackerReading: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case ready
        case loading(progress: Double?)
        case failed(String)

        public var isLoading: Bool { if case .loading = self { true } else { false } }
    }

    public var id: String
    public var title: String
    public var provider: Provider
    public var accent: Accent
    public var spent: Double
    public var budget: Double
    public var tokens: TokenCounts
    public var hasTokenCounts: Bool
    public var series: [Double]
    public var sourceLabel: String
    public var isEstimate: Bool
    public var state: State
    /// Per-model split, largest first. Empty when the source can't attribute.
    public var models: [ModelLine] = []
    /// Spend per project folder. Shares are filled in by `ReadingBuilder.projects`.
    public var projects: [ProjectLine] = []
    /// The same by quarter of an hour, since the longest limit's window began.
    public var activity: [ActivitySlice] = []
    /// Recent use may still be missing: the logs haven't been read since launch.
    public var isCatchingUp = false
    /// Plan limits or quotas. The ring shows the tightest known one, since
    /// that's what actually stops you; money stays in the card.
    public var quotas: [QuotaUsage] = []
    /// `false` when the source reports no money at all (Antigravity).
    public var hasCost: Bool = true
    /// What `budget` is: a number you set, or your typical day.
    public var budgetBasis: BudgetBasis = .fixed

    public enum BudgetBasis: Equatable, Sendable {
        case fixed
        /// Average active day over the last 30 days, scaled to the period.
        case typicalDay
    }

    /// The known quota closest to running out: it decides the ring.
    public var bindingQuota: QuotaUsage? { quotas.filter(\.isKnown).max { $0.used < $1.used } }

    /// There's something to show on the ring: everything has loaded, or at
    /// least a limit has.
    public var hasLevel: Bool {
        switch state {
        case .ready: true
        case .loading: bindingQuota != nil
        case .failed: false
        }
    }

    /// The ring shows a quota rather than money. It stays that way while the
    /// level is unknown, so a ring never changes what it measures.
    public var isQuota: Bool { !quotas.isEmpty || !hasCost }

    /// Spend relative to the budget. May exceed 1.
    public var budgetFraction: Double {
        guard budget > 0 else { return spent > 0 ? 1 : 0 }
        return spent / budget
    }

    /// What the ring shows: the tightest quota, otherwise spend vs budget.
    public var fraction: Double { isQuota ? bindingQuota?.used ?? 0 : budgetFraction }

    public var left: Double { hasCost ? max(0, budget - spent) : 0 }
    public var overBy: Double { hasCost ? max(0, spent - budget) : 0 }
    /// Drives the red "over" treatment. Only a budget you set can be blown;
    /// beating your typical day is just a busy day.
    public var isOverBudget: Bool { !isQuota && budgetBasis == .fixed && hasCost && spent > budget && budget > 0 }
}

public struct ReadingTotals: Equatable, Sendable {
    public var spent: Double
    public var budget: Double
    public var left: Double
    public var fraction: Double { budget > 0 ? spent / budget : 0 }
}

public enum ReadingBuilder {
    public static func build(
        settings: Preferences,
        outcomes: [String: TrackerOutcome]
    ) -> [TrackerReading] {
        let days = Double(settings.period.dayCount)
        let currency = settings.currency
        return settings.visibleTrackers.map { tracker in
            let budget = tracker.dailyBudget * days
            var reading = TrackerReading(
                id: tracker.id, title: tracker.name, provider: tracker.provider, accent: tracker.accent,
                spent: 0, budget: budget, tokens: .zero, hasTokenCounts: true, series: [],
                sourceLabel: "", isEstimate: true, state: .loading(progress: nil)
            )
            if settings.dataMode == .live, let name = tracker.connector.sourceName {
                // One ring covers every model the source reports; the card
                // lists them.
                reading.title = name
            }
            switch outcomes[tracker.id] {
            case .sample(let sample):
                reading.spent = currency.fromUSD(sample.costUSD)
                reading.tokens = sample.tokens
                reading.hasTokenCounts = sample.hasTokenCounts
                reading.series = sample.series.map { currency.fromUSD($0) }
                reading.sourceLabel = sample.sourceLabel
                reading.isEstimate = sample.isEstimate
                reading.state = .ready
                reading.quotas = sample.quotas
                reading.isCatchingUp = sample.isCatchingUp
                if !sample.hasCost {
                    reading.hasCost = false
                    reading.budget = 0
                    reading.spent = 0
                } else if settings.dataMode == .live {
                    reading.models = modelLines(sample.models, total: sample.costUSD, currency: currency)
                    reading.projects = sample.projects.map { ProjectLine(name: $0.name, spent: currency.fromUSD($0.costUSD), share: 0) }
                    reading.activity = sample.activity.map { ActivitySlice(quarter: $0.quarter, project: $0.project, spent: currency.fromUSD($0.spent)) }
                    if tracker.autoBudget, let typical = sample.typicalDailyUSD {
                        reading.budget = currency.fromUSD(typical) * days
                        reading.budgetBasis = .typicalDay
                    }
                }
            case .failure(let error):
                reading.state = .failed(error.message)
                reading.sourceLabel = error.message
            case .loading(let progress, let quotas):
                reading.state = .loading(progress: progress)
                reading.quotas = quotas
            case nil:
                break
            }
            return reading
        }
    }

    /// Merges model ids that share a display name (e.g. dated snapshots of
    /// one model), largest first.
    static func modelLines(_ models: [ModelUsage], total: Double, currency: CurrencySettings) -> [ModelLine] {
        var merged: [String: ModelLine] = [:]
        for usage in models {
            let name = ModelNaming.displayName(for: usage.model)
            var line = merged[name] ?? ModelLine(id: name, name: name, spent: 0, share: 0, tokens: 0)
            line.spent += currency.fromUSD(usage.costUSD)
            line.share += total > 0 ? usage.costUSD / total : 0
            line.tokens += usage.tokens.total
            merged[name] = line
        }
        return merged.values.sorted { $0.spent != $1.spent ? $0.spent > $1.spent : $0.name < $1.name }
    }

    /// Spend per project across all readings, largest first. The tail beyond
    /// `limit` lines is folded into "N more".
    public static func projects(_ readings: [TrackerReading], limit: Int = .max) -> [ProjectLine] {
        var spent: [String: Double] = [:]
        for project in readings.flatMap(\.projects) { spent[project.name, default: 0] += project.spent }
        return lines(spent, limit: limit)
    }

    /// Spend per project in a stretch of time, to the quarter of an hour. Every
    /// quarter belongs to just one of two neighbouring stretches, and the
    /// current one to the stretch that isn't over.
    public static func projects(of reading: TrackerReading, in span: DateInterval, now: Date = Date(), limit: Int = .max) -> [ProjectLine] {
        let first = UsageBucket.quarter(at: span.start.timeIntervalSince1970)
        let end = span.end > now ? UsageBucket.quarter(at: now.timeIntervalSince1970) + 1 : UsageBucket.quarter(at: span.end.timeIntervalSince1970)
        let quarters = first..<max(first, end)
        var spent: [String: Double] = [:]
        for slice in reading.activity where quarters.contains(slice.quarter) { spent[slice.project, default: 0] += slice.spent }
        return lines(spent, limit: limit)
    }

    private static func lines(_ spent: [String: Double], limit: Int) -> [ProjectLine] {
        let total = spent.values.reduce(0, +)
        guard total > 0 else { return [] }
        let lines = spent.filter { $0.value > 0 }
            .map { ProjectLine(name: $0.key, spent: $0.value, share: $0.value / total) }
            .sorted { $0.spent != $1.spent ? $0.spent > $1.spent : $0.name < $1.name }
        guard lines.count > limit else { return lines }
        let rest = lines[limit...]
        return lines[..<limit] + [ProjectLine(
            name: "\(rest.count) more", spent: rest.reduce(0) { $0 + $1.spent }, share: rest.reduce(0) { $0 + $1.share }, isRest: true
        )]
    }

    /// Money totals. Sources without money figures, or without any figures
    /// yet, are left out.
    public static func totals(_ readings: [TrackerReading]) -> ReadingTotals {
        let readings = readings.filter { $0.hasCost && $0.state == .ready }
        let spent = readings.reduce(0) { $0 + $1.spent }
        let budget = readings.reduce(0) { $0 + $1.budget }
        let left = readings.reduce(0) { $0 + $1.left }
        return ReadingTotals(spent: spent, budget: budget, left: left)
    }
}

extension TrackerReading {
    /// What VoiceOver says for it.
    public func spokenSummary(currency code: CurrencyCode) -> String {
        switch state {
        case .ready where isQuota, .loading where hasLevel:
            let limits = quotas.map { quota in
                switch quota.certainty {
                case .current: "\(quota.name) \(Format.percent(quota.used)) used"
                case .atLeast: "\(quota.name) at least \(Format.percent(quota.used)) used"
                case .assumed: "\(quota.name) should have reset"
                case .unknown: "\(quota.name) unknown"
                }
            }
            let money = hasCost && state == .ready ? ["\(Format.money(spent, currency: code)) at API prices"] : []
            return ([title] + limits + money).joined(separator: ", ")
        case .ready:
            let money = "\(title), \(Format.money(spent, currency: code)) spent"
            guard budget > 0 else { return money }
            return budgetBasis == .typicalDay ? "\(money), \(Format.percent(fraction)) of what’s typical"
                : "\(money), \(Format.percent(fraction)) of budget used, \(Format.money(left, currency: code)) left"
        case .loading:
            return "\(title), loading"
        case .failed(let why):
            return "\(title), unavailable: \(why)"
        }
    }
}
