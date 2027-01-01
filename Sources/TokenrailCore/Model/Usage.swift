import Foundation

/// Spend attributed to one model within a tracker.
public struct ModelUsage: Equatable, Sendable {
    /// Raw model id as the source reports it, e.g. "claude-opus-5-5".
    public var model: String
    public var costUSD: Double
    public var tokens: TokenCounts

    public init(model: String, costUSD: Double, tokens: TokenCounts = .zero) {
        self.model = model
        self.costUSD = costUSD.isFinite ? max(0, costUSD) : 0
        self.tokens = tokens
    }
}

/// Spend attributed to one project folder within a tracker.
public struct ProjectUsage: Equatable, Sendable {
    public var name: String
    public var costUSD: Double

    public init(name: String, costUSD: Double) {
        self.name = name
        self.costUSD = costUSD.isFinite ? max(0, costUSD) : 0
    }
}

/// What one project used in a quarter of an hour.
public struct ActivitySlice: Equatable, Sendable {
    /// Quarter hours since 1970, as in `UsageBucket`.
    public var quarter: Int32
    public var project: String
    public var spent: Double

    public init(quarter: Int32, project: String, spent: Double) {
        self.quarter = quarter
        self.project = project
        self.spent = spent
    }
}

/// Usage for one tracker over one period, as produced by a `UsageSource`.
public struct UsageSample: Equatable, Sendable {
    public var tokens: TokenCounts
    public var costUSD: Double
    /// Per-model split, most expensive first. Empty when the source can't
    /// attribute spend to models.
    public var models: [ModelUsage]
    /// Per-project split, most expensive first. Only local logs know it.
    public var projects: [ProjectUsage]
    /// Since the longest plan limit's window began, USD. Only local logs know it.
    public var activity: [ActivitySlice] = []
    /// From a saved index, before the logs have been read since launch.
    public var isCatchingUp = false
    /// Plan limits, or per-model quotas. `hasCost` says whether there's money too.
    public var quotas: [QuotaUsage]
    /// Cost per sparkline bucket, USD.
    public var series: [Double]
    /// `true` when the cost is computed from token counts × rates rather than
    /// billed amounts.
    public var isEstimate: Bool
    /// Short provenance line, e.g. "Local logs · API-equivalent".
    public var sourceLabel: String
    /// Whether `tokens` is meaningful (cost-only APIs may not report tokens).
    public var hasTokenCounts: Bool
    /// Whether `costUSD` is meaningful (quota-only sources report no money).
    public var hasCost: Bool
    /// Average spend on an active day over the 30 days before today, USD.
    /// Used as the automatic budget.
    public var typicalDailyUSD: Double?

    public init(
        tokens: TokenCounts, costUSD: Double, models: [ModelUsage] = [], projects: [ProjectUsage] = [], quotas: [QuotaUsage] = [],
        series: [Double] = [], isEstimate: Bool, sourceLabel: String, hasTokenCounts: Bool = true,
        hasCost: Bool = true, typicalDailyUSD: Double? = nil
    ) {
        self.hasCost = hasCost
        self.typicalDailyUSD = typicalDailyUSD.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.tokens = tokens
        self.costUSD = costUSD.isFinite ? max(0, costUSD) : 0
        self.models = models.sorted { $0.costUSD != $1.costUSD ? $0.costUSD > $1.costUSD : $0.model < $1.model }
        self.projects = projects.sorted { $0.costUSD != $1.costUSD ? $0.costUSD > $1.costUSD : $0.name < $1.name }
        self.quotas = quotas.sorted { $0.used != $1.used ? $0.used > $1.used : $0.name < $1.name }
        self.series = series
        self.isEstimate = isEstimate
        self.sourceLabel = sourceLabel
        self.hasTokenCounts = hasTokenCounts
    }
}

public enum UsageError: Error, Equatable, Sendable {
    case missingKey
    case keychainRefused
    case unauthorized
    case rateLimited
    case notAvailable(String)
    case network(String)
    case badResponse
    case noConnector
    case logsMissing(String)
    case appNotRunning(String)

    /// Safe for display: never includes keys or raw response bodies.
    public var message: String {
        switch self {
        case .missingKey: "Add an Admin key in Settings"
        case .keychainRefused: "Keychain access denied. Refresh to try again"
        case .unauthorized: "Key was rejected"
        case .rateLimited: "Rate limited, retrying soon"
        case .notAvailable(let why): why
        case .network(let why): why
        case .badResponse: "Unexpected response"
        case .noConnector: "No live source"
        case .logsMissing(let path): "No logs at \(path)"
        case .appNotRunning(let app): "Open \(app) to see its quota"
        }
    }
}

public enum TrackerOutcome: Equatable, Sendable {
    case sample(UsageSample)
    case failure(UsageError)
    /// Limits can be known before the logs have been read.
    case loading(progress: Double?, quotas: [QuotaUsage] = [])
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
