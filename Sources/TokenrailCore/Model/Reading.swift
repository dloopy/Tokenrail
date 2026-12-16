import Foundation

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

    /// Share of budget used. May exceed 1 when over budget.
    public var fraction: Double {
        guard budget > 0 else { return spent > 0 ? 1 : 0 }
        return spent / budget
    }

    public var left: Double { max(0, budget - spent) }
    public var overBy: Double { max(0, spent - budget) }
    public var isOverBudget: Bool { spent > budget && budget > 0 }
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
                if settings.dataMode == .live, let model = sample.topModel {
                    reading.title = ModelNaming.displayName(for: model)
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

    public static func totals(_ readings: [TrackerReading]) -> ReadingTotals {
        let spent = readings.reduce(0) { $0 + $1.spent }
        let budget = readings.reduce(0) { $0 + $1.budget }
        let left = readings.reduce(0) { $0 + $1.left }
        return ReadingTotals(spent: spent, budget: budget, left: left)
    }
}
