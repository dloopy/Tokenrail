import Foundation

/// Routes each tracker to its configured connector: local logs, admin APIs,
/// or manual entries as a fallback.
public struct LiveUsageSource: UsageSource {
    public typealias BilledFetcher = @Sendable (LiveConnector, String, DateInterval) async throws -> BilledUsage

    let store: LogUsageStore
    let secrets: any SecretStore
    let fetchBilled: BilledFetcher

    public init(store: LogUsageStore, secrets: any SecretStore, fetchBilled: BilledFetcher? = nil) {
        self.store = store
        self.secrets = secrets
        self.fetchBilled = fetchBilled ?? { connector, key, interval in
            switch connector {
            case .anthropicAPI: try await AnthropicAnalyticsClient(apiKey: key).fetch(interval)
            case .openAIAPI: try await OpenAIUsageClient(apiKey: key).fetch(interval)
            default: throw UsageError.noConnector
            }
        }
    }

    public func outcomes(
        for trackers: [Tracker], period: UsagePeriod, settings: Preferences, now: Date, calendar: Calendar
    ) async -> [String: TrackerOutcome] {
        let interval = period.interval(now: now, calendar: calendar)
        let starts = period.bucketStarts(now: now, calendar: calendar)

        return await withTaskGroup(of: (String, TrackerOutcome).self) { group in
            for tracker in trackers {
                group.addTask {
                    (tracker.id, await outcome(for: tracker, period: period, interval: interval, starts: starts))
                }
            }
            var result: [String: TrackerOutcome] = [:]
            for await (id, outcome) in group { result[id] = outcome }
            return result
        }
    }

    private func outcome(for tracker: Tracker, period: UsagePeriod, interval: DateInterval, starts: [Date]) async -> TrackerOutcome {
        switch tracker.connector {
        case .none:
            var sample = ManualUsageSource.sample(for: tracker, period: period)
            sample.sourceLabel = "No live source · manual entries"
            return .sample(sample)

        case .claudeCodeLogs, .codexLogs:
            let kind: LogKind = tracker.connector == .claudeCodeLogs ? .claudeCode : .codex
            guard await store.rootExists(kind) else { return .failure(.logsMissing(kind.defaultRoot)) }
            let buckets = await store.buckets(kind: kind, in: interval)
            return .sample(Self.aggregate(buckets, tracker: tracker, period: period, interval: interval, starts: starts))

        case .anthropicAPI, .openAIAPI:
            guard let secret = tracker.connector.secret,
                  let key = (try? secrets.read(secret)) ?? nil, !key.isEmpty
            else { return .failure(.missingKey) }
            do {
                let billed = try await fetchBilled(tracker.connector, key, interval)
                return .sample(Self.sample(from: billed, period: period, starts: starts))
            } catch let error as UsageError {
                return .failure(error)
            } catch {
                return .failure(.network("Can't reach the provider"))
            }
        }
    }

    /// Prices log buckets: published model rates first, tracker rates otherwise.
    static func aggregate(
        _ buckets: [UsageBucket], tracker: Tracker, period: UsagePeriod, interval: DateInterval, starts: [Date]
    ) -> UsageSample {
        var tokens = TokenCounts.zero
        var cost = 0.0
        var costByModel: [String: Double] = [:]
        var series = Array(repeating: 0.0, count: starts.count)
        let fallback = tracker.rates.sanitized()

        for bucket in buckets {
            // `buckets(kind:in:)` already limits to hours overlapping the period.
            let hourStart = Date(timeIntervalSince1970: Double(bucket.hour) * 3_600)
            let rates = PriceBook.rates(forModel: bucket.model) ?? fallback
            let bucketCost = rates.cost(of: bucket.tokens)
            tokens += bucket.tokens
            cost += bucketCost
            costByModel[bucket.model, default: 0] += bucketCost
            if let index = period.bucketIndex(for: hourStart, starts: starts) { series[index] += bucketCost }
        }
        let label = tracker.connector == .claudeCodeLogs ? "Claude Code logs" : "Codex logs"
        return UsageSample(
            tokens: tokens,
            costUSD: cost,
            topModel: costByModel.max { $0.value < $1.value }?.key,
            series: series,
            isEstimate: true,
            sourceLabel: "\(label) · API-equivalent"
        )
    }

    static func sample(from billed: BilledUsage, period: UsagePeriod, starts: [Date]) -> UsageSample {
        var series: [Double] = []
        if period != .today {
            series = Array(repeating: 0, count: starts.count)
            for (day, usd) in billed.costByDay {
                // API days are UTC; nudge to midday so they land on the local day.
                if let index = period.bucketIndex(for: day.addingTimeInterval(43_200), starts: starts) { series[index] += usd }
            }
        }
        return UsageSample(
            tokens: billed.tokens,
            costUSD: billed.costUSD,
            topModel: billed.topModel,
            series: series,
            isEstimate: false,
            sourceLabel: "Billed · updates every few hours",
            hasTokenCounts: billed.hasTokens
        )
    }
}
