import Foundation

/// Usage for one tracker over one period, as produced by a `UsageSource`.
public struct UsageSample: Equatable, Sendable {
    public var tokens: TokenCounts
    public var costUSD: Double
    /// Raw model id that accounts for most of the cost, if known.
    public var topModel: String?
    /// Cost per sparkline bucket, USD.
    public var series: [Double]
    /// `true` when the cost is computed from token counts × rates rather than
    /// billed amounts.
    public var isEstimate: Bool
    /// Short provenance line, e.g. "Claude Code logs · API-equivalent".
    public var sourceLabel: String
    /// Whether `tokens` is meaningful (cost-only APIs may not report tokens).
    public var hasTokenCounts: Bool

    public init(
        tokens: TokenCounts, costUSD: Double, topModel: String? = nil, series: [Double] = [],
        isEstimate: Bool, sourceLabel: String, hasTokenCounts: Bool = true
    ) {
        self.tokens = tokens
        self.costUSD = costUSD.isFinite ? max(0, costUSD) : 0
        self.topModel = topModel
        self.series = series
        self.isEstimate = isEstimate
        self.sourceLabel = sourceLabel
        self.hasTokenCounts = hasTokenCounts
    }
}

public enum UsageError: Error, Equatable, Sendable {
    case missingKey
    case unauthorized
    case rateLimited
    case notAvailable(String)
    case network(String)
    case badResponse
    case noConnector
    case logsMissing(String)

    /// Safe for display: never includes keys or raw response bodies.
    public var message: String {
        switch self {
        case .missingKey: "Add an Admin key in Settings"
        case .unauthorized: "Key was rejected"
        case .rateLimited: "Rate limited, retrying soon"
        case .notAvailable(let why): why
        case .network(let why): why
        case .badResponse: "Unexpected response"
        case .noConnector: "No live source"
        case .logsMissing(let path): "No logs at \(path)"
        }
    }
}

public enum TrackerOutcome: Equatable, Sendable {
    case sample(UsageSample)
    case failure(UsageError)
    case loading(progress: Double?)
}

/// Anything that can turn trackers + a period into usage numbers.
public protocol UsageSource: Sendable {
    func outcomes(
        for trackers: [Tracker],
        period: UsagePeriod,
        settings: Preferences,
        now: Date,
        calendar: Calendar
    ) async -> [String: TrackerOutcome]
}
