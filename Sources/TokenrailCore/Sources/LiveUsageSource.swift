import Foundation

/// Routes each tracker to its configured connector: local logs, admin APIs,
/// or manual entries as a fallback.
public struct LiveUsageSource: UsageSource {
    public typealias BilledFetcher = @Sendable (LiveConnector, String, DateInterval) async throws -> BilledUsage

    public typealias QuotaFetcher = @Sendable () async throws -> [QuotaUsage]
    public typealias LimitsLoader = @Sendable () -> PlanLimits?

    let store: LogUsageStore
    let secrets: any SecretStore
    let fetchBilled: BilledFetcher
    let fetchQuotas: QuotaFetcher
    let claudeLimits: LimitsLoader

    public init(
        store: LogUsageStore, secrets: any SecretStore,
        antigravity: AntigravityClient? = nil,
        fetchBilled: BilledFetcher? = nil, fetchQuotas: QuotaFetcher? = nil,
        claudeLimits: LimitsLoader? = nil
    ) {
        self.claudeLimits = claudeLimits ?? { ClaudeStatusLine.load() }
        self.store = store
        self.secrets = secrets
        let antigravity = antigravity ?? AntigravityClient()
        self.fetchQuotas = fetchQuotas ?? { try await antigravity.fetchQuotas() }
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
                    (tracker.id, await outcome(for: tracker, period: period, interval: interval, starts: starts, now: now, calendar: calendar))
                }
            }
            var result: [String: TrackerOutcome] = [:]
            for await (id, outcome) in group { result[id] = outcome }
            return result
        }
    }

    private func outcome(
        for tracker: Tracker, period: UsagePeriod, interval: DateInterval, starts: [Date], now: Date, calendar: Calendar
    ) async -> TrackerOutcome {
        switch tracker.connector {
        case .none:
            var sample = ManualUsageSource.sample(for: tracker, period: period)
            sample.sourceLabel = "No live source · manual entries"
            return .sample(sample)

        case .claudeCodeLogs, .codexLogs:
            let kind: LogKind = tracker.connector == .claudeCodeLogs ? .claudeCode : .codex
            guard await store.rootExists(kind) else { return .failure(.logsMissing(kind.defaultRoot)) }
            let buckets = await store.buckets(kind: kind, in: interval)
            var sample = Self.aggregate(buckets, tracker: tracker, period: period, interval: interval, starts: starts)
            let today = calendar.startOfDay(for: now)
            let history = DateInterval(start: calendar.date(byAdding: .day, value: -30, to: today) ?? today, end: today.addingTimeInterval(-1))
            sample.typicalDailyUSD = Self.typicalDay(await store.buckets(kind: kind, in: history), tracker: tracker, calendar: calendar)
            // Codex logs its limits; Claude Code's come from the status line tap.
            let limits = kind == .codex ? await store.planLimits(kind: kind) : claudeLimits()
            if let limits, limits.isFresh(now: now) {
                sample.quotas = limits.quotas(now: now)
                sample.sourceLabel = "Local logs · API prices"
            }
            return .sample(sample)

        case .antigravity:
            do {
                let quotas = try await fetchQuotas()
                return .sample(UsageSample(
                    tokens: .zero, costUSD: 0, quotas: quotas, isEstimate: false,
                    sourceLabel: "Antigravity · plan quota", hasTokenCounts: false, hasCost: false
                ))
            } catch let error as UsageError {
                return .failure(error)
            } catch {
                return .failure(.appNotRunning("Antigravity"))
            }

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

    /// Mean spend per active day (a day with any usage), so idle days don't
    /// make a normal working day look like a spike.
    static func typicalDay(_ buckets: [UsageBucket], tracker: Tracker, calendar: Calendar) -> Double? {
        let fallback = tracker.rates.sanitized()
        var byDay: [Date: Double] = [:]
        for bucket in buckets {
            let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(bucket.hour) * 3_600))
            byDay[day, default: 0] += (PriceBook.rates(forModel: bucket.model) ?? fallback).cost(of: bucket.tokens)
        }
        let active = byDay.values.filter { $0 > 0.005 }
        guard !active.isEmpty else { return nil }
        return active.reduce(0, +) / Double(active.count)
    }

    /// Prices log buckets: published model rates first, tracker rates otherwise.
    static func aggregate(
        _ buckets: [UsageBucket], tracker: Tracker, period: UsagePeriod, interval: DateInterval, starts: [Date]
    ) -> UsageSample {
        var tokens = TokenCounts.zero
        var cost = 0.0
        var byModel: [String: ModelUsage] = [:]
        var byProject: [String: Double] = [:]
        var series = Array(repeating: 0.0, count: starts.count)
        let fallback = tracker.rates.sanitized()

        for bucket in buckets {
            // `buckets(kind:in:)` already limits to hours overlapping the period.
            let hourStart = Date(timeIntervalSince1970: Double(bucket.hour) * 3_600)
            let rates = PriceBook.rates(forModel: bucket.model) ?? fallback
            let bucketCost = rates.cost(of: bucket.tokens)
            tokens += bucket.tokens
            cost += bucketCost
            byProject[bucket.project ?? "Unknown", default: 0] += bucketCost
            byModel[bucket.model, default: ModelUsage(model: bucket.model, costUSD: 0)].costUSD += bucketCost
            byModel[bucket.model]?.tokens += bucket.tokens
            if let index = period.bucketIndex(for: hourStart, starts: starts) { series[index] += bucketCost }
        }
        return UsageSample(
            tokens: tokens,
            costUSD: cost,
            models: byModel.values.filter { $0.costUSD > 0 || $0.tokens.total > 0 },
            projects: byProject.map { ProjectUsage(name: $0.key, costUSD: $0.value) },
            series: series,
            isEstimate: true,
            sourceLabel: "Local logs · API prices"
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
            models: billed.costByModel.map { ModelUsage(model: $0.key, costUSD: $0.value) },
            series: series,
            isEstimate: false,
            sourceLabel: "Billed · updates every few hours",
            hasTokenCounts: billed.hasTokens
        )
    }
}
