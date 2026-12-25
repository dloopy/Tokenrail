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

/// A plan quota for one model (or model family), as reported by tools that
/// meter usage as a share of an allowance rather than in money.
public struct QuotaUsage: Equatable, Sendable {
    /// Display label, e.g. "Gemini 4 Hydrogen".
    public var label: String
    /// 0 … 1 share of the allowance already used.
    public var usedFraction: Double
    public var resetsAt: Date?
    /// Length of the window, when the source reports it.
    public var windowMinutes: Int?
    /// When the level was measured; `nil` means just now.
    public var observedAt: Date?

    public init(label: String, usedFraction: Double, resetsAt: Date?, windowMinutes: Int? = nil, observedAt: Date? = nil) {
        self.windowMinutes = windowMinutes
        self.observedAt = observedAt
        self.label = label
        self.usedFraction = usedFraction.isFinite ? min(max(usedFraction, 0), 1) : 0
        self.resetsAt = resetsAt
    }
}

/// A subscription's rolling usage limits as last reported by a CLI (Codex
/// logs a snapshot with every token count).
public struct PlanLimits: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        /// 0 … 100 as reported.
        public var usedPercent: Double
        public var windowMinutes: Int
        /// Seconds since 1970.
        public var resetsAt: Double?

        public init(usedPercent: Double, windowMinutes: Int, resetsAt: Double?) {
            self.usedPercent = usedPercent.isFinite ? min(max(usedPercent, 0), 100) : 0
            self.windowMinutes = max(0, windowMinutes)
            self.resetsAt = resetsAt
        }

        /// "5-hour limit", "Weekly limit", "Daily limit"…
        public var title: String {
            switch windowMinutes {
            case 10_080: return "Weekly limit"
            case 1_440: return "Daily limit"
            case 43_200: return "Monthly limit"
            case let m where m >= 60 && m % 60 == 0: return "\(m / 60)-hour limit"
            case let m: return "\(m)-minute limit"
            }
        }
    }

    /// When the snapshot was logged, seconds since 1970.
    public var observedAt: Double
    public var windows: [Window]
    public var planType: String?

    public init(observedAt: Double, windows: [Window], planType: String?) {
        self.observedAt = observedAt
        self.windows = windows
        self.planType = planType
    }

    /// Snapshots older than a week say nothing useful about any window.
    public func isFresh(now: Date) -> Bool { now.timeIntervalSince1970 - observedAt < 7 * 86_400 }

    /// Quotas as of `now`. A window whose reset time has passed since the
    /// snapshot has started over, so it reads 0% until the CLI reports again.
    public func quotas(now: Date) -> [QuotaUsage] {
        windows.sorted { $0.windowMinutes < $1.windowMinutes }.map { window in
            let reset = window.resetsAt.map { Date(timeIntervalSince1970: $0) }
            let expired = reset.map { $0 <= now } ?? false
            return QuotaUsage(
                label: window.title,
                usedFraction: expired ? 0 : window.usedPercent / 100,
                resetsAt: expired ? nil : reset,
                windowMinutes: window.windowMinutes,
                observedAt: Date(timeIntervalSince1970: observedAt)
            )
        }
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
    /// Per-model quotas. When non-empty the tracker is metered as a share of
    /// a plan allowance and `costUSD` is not meaningful.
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

    /// Raw model id that accounts for most of the cost, if known.
    public var topModel: String? { models.first?.model }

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
        self.quotas = quotas.sorted { $0.usedFraction != $1.usedFraction ? $0.usedFraction > $1.usedFraction : $0.label < $1.label }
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
    case appNotRunning(String)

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
        case .appNotRunning(let app): "Open \(app) to see its quota"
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
