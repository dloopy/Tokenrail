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

/// One model's plan quota, for quota-metered trackers.
public struct QuotaLine: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public var name: String
    /// 0 … 1 of the allowance used.
    public var used: Double
    public var resetsAt: Date?

    public init(name: String, used: Double, resetsAt: Date?) {
        self.name = name
        self.used = used
        self.resetsAt = resetsAt
    }
}

/// Everything the UI needs to draw one ring and its detail card, already in
/// the display currency.
public struct TrackerReading: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case ready
        case loading(progress: Double?)
        case failed(String)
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
    /// Plan limits or quotas. Non-empty means the ring shows the tightest
    /// one, since that's what actually stops you; money stays in the card.
    public var quotas: [QuotaLine] = []
    /// `false` when the source reports no money at all (Antigravity).
    public var hasCost: Bool = true
    /// What `budget` is: a number you set, or your typical day.
    public var budgetBasis: BudgetBasis = .fixed

    public enum BudgetBasis: Equatable, Sendable {
        case fixed
        /// Average active day over the last 30 days, scaled to the period.
        case typicalDay
    }

    public var isQuota: Bool { !quotas.isEmpty }

    /// The quota closest to running out: it decides the ring.
    public var bindingQuota: QuotaLine? { quotas.max { $0.used < $1.used } }

    /// Spend relative to the budget. May exceed 1.
    public var budgetFraction: Double {
        guard budget > 0 else { return spent > 0 ? 1 : 0 }
        return spent / budget
    }

    /// What the ring shows: the tightest quota, otherwise spend vs budget.
    public var fraction: Double { bindingQuota?.used ?? budgetFraction }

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
            switch outcomes[tracker.id] {
            case .sample(let sample):
                reading.spent = currency.fromUSD(sample.costUSD)
                reading.tokens = sample.tokens
                reading.hasTokenCounts = sample.hasTokenCounts
                reading.series = sample.series.map { currency.fromUSD($0) }
                reading.sourceLabel = sample.sourceLabel
                reading.isEstimate = sample.isEstimate
                reading.state = .ready
                if settings.dataMode == .live, let name = tracker.connector.sourceName {
                    // One ring covers every model the source reports; the
                    // card lists them.
                    reading.title = name
                }
                reading.quotas = sample.quotas.map { QuotaLine(name: $0.label, used: $0.usedFraction, resetsAt: $0.resetsAt) }
                if !sample.hasCost {
                    reading.hasCost = false
                    reading.budget = 0
                    reading.spent = 0
                } else if settings.dataMode == .live {
                    reading.models = modelLines(sample.models, total: sample.costUSD, currency: currency)
                    if tracker.autoBudget, let typical = sample.typicalDailyUSD {
                        reading.budget = currency.fromUSD(typical) * days
                        reading.budgetBasis = .typicalDay
                    }
                }
            case .failure(let error):
                reading.state = .failed(error.message)
                reading.sourceLabel = error.message
            case .loading(let progress):
                reading.state = .loading(progress: progress)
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

    /// Money totals. Sources without money figures are left out.
    public static func totals(_ readings: [TrackerReading]) -> ReadingTotals {
        let readings = readings.filter(\.hasCost)
        let spent = readings.reduce(0) { $0 + $1.spent }
        let budget = readings.reduce(0) { $0 + $1.budget }
        let left = readings.reduce(0) { $0 + $1.left }
        return ReadingTotals(spent: spent, budget: budget, left: left)
    }
}
