import Foundation

/// Routes each tracker to its configured connector: local logs, admin APIs,
/// or manual entries as a fallback.
public struct LiveUsageSource: UsageSource {
    /// Billed usage for whole UTC days.
    public typealias BilledFetcher = @Sendable (LiveConnector, String, DateInterval) async throws -> BilledUsage
    public typealias QuotaFetcher = @Sendable () async throws -> [QuotaUsage]

    let store: LogUsageStore
    let secrets: any SecretStore
    let fetchBilled: BilledFetcher
    let fetchQuotas: QuotaFetcher
    let limits: LimitSources

    public init(
        store: LogUsageStore, secrets: any SecretStore,
        fetchBilled: BilledFetcher? = nil, fetchQuotas: QuotaFetcher? = nil,
        limits: LimitSources = .live
    ) {
        self.limits = limits
        self.store = store
        self.secrets = secrets
        let antigravity = AntigravityClient()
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
            var quotas: [QuotaUsage] = []
            if let limits = limits.limits(for: kind, logged: await store.planLimits(kind: kind), now: now) {
                quotas = limits.quotas(now: now, lastActivity: await store.lastActivity(kind: kind, now: now))
            }
            guard await store.hasIndex else { return .loading(progress: nil, quotas: quotas) }
            let buckets = await store.buckets(kind: kind, in: interval)
            var sample = Self.aggregate(buckets, tracker: tracker, period: period, starts: starts)
            let today = calendar.startOfDay(for: now)
            let history = DateInterval(start: calendar.date(byAdding: .day, value: -30, to: today) ?? today, end: today.addingTimeInterval(-1))
            sample.typicalDailyUSD = Self.typicalDay(await store.buckets(kind: kind, in: history), tracker: tracker, calendar: calendar)
            sample.quotas = quotas
            sample.isCatchingUp = await !store.hasScanned
            if let start = quotas.compactMap(\.windowStart).min() {
                sample.activity = Self.activity(await store.buckets(kind: kind, in: DateInterval(start: min(start, now), end: now)), tracker: tracker)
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
            do {
                guard let secret = tracker.connector.secret else { throw UsageError.noConnector }
                let stored: String?
                do { stored = try secrets.read(secret) } catch { throw UsageError.keychainRefused }
                guard let key = stored, !key.isEmpty else { throw UsageError.missingKey }
                let days = UTCDays.matching(localDaysFrom: interval.start, through: now, calendar: calendar)
                // Early in the day east of Greenwich, the matching UTC day
                // may not have begun: nothing to ask for.
                let billed = days.start > now ? BilledUsage() : try await fetchBilled(tracker.connector, key, days)
                return .sample(Self.sample(from: billed, period: period, starts: starts))
            } catch let error as UsageError {
                return .failure(error)
            } catch {
                return .failure(.network("Can't reach the provider"))
            }
        }
    }

    /// Published model rates first, the tracker's otherwise. Remembers each
    /// model: there are thousands of buckets, and a model without a published
    /// price is slow to look up.
    private struct Prices {
        let fallback: TokenRates
        private var known: [String: TokenRates] = [:]

        init(fallback: TokenRates) { self.fallback = fallback }

        mutating func cost(of bucket: UsageBucket) -> Double {
            if let rates = known[bucket.model] { return rates.cost(of: bucket.tokens) }
            let rates = PriceBook.rates(forModel: bucket.model) ?? fallback
            known[bucket.model] = rates
            return rates.cost(of: bucket.tokens)
        }
    }

    /// Mean spend per active day (a day with any usage), so idle days don't
    /// make a normal working day look like a spike.
    static func typicalDay(_ buckets: [UsageBucket], tracker: Tracker, calendar: Calendar) -> Double? {
        var prices = Prices(fallback: tracker.rates.sanitized())
        var byDay: [Date: Double] = [:]
        for bucket in buckets {
            let day = calendar.startOfDay(for: bucket.start)
            byDay[day, default: 0] += prices.cost(of: bucket)
        }
        let active = byDay.values.filter { $0 > 0.005 }
        guard !active.isEmpty else { return nil }
        return active.reduce(0, +) / Double(active.count)
    }

    static func activity(_ buckets: [UsageBucket], tracker: Tracker) -> [ActivitySlice] {
        struct Key: Hashable { var quarter: Int32, project: String }
        var prices = Prices(fallback: tracker.rates.sanitized())
        var spent: [Key: Double] = [:]
        for bucket in buckets {
            spent[Key(quarter: bucket.quarter, project: bucket.project ?? "Unknown"), default: 0] +=
                prices.cost(of: bucket)
        }
        return spent.map { ActivitySlice(quarter: $0.key.quarter, project: $0.key.project, spent: $0.value) }
            .sorted { ($0.quarter, $0.project) < ($1.quarter, $1.project) }
    }

    /// Prices log buckets: published model rates first, tracker rates otherwise.
    static func aggregate(
        _ buckets: [UsageBucket], tracker: Tracker, period: UsagePeriod, starts: [Date]
    ) -> UsageSample {
        var tokens = TokenCounts.zero
        var cost = 0.0
        var byModel: [String: ModelUsage] = [:]
        var byProject: [String: Double] = [:]
        var series = Array(repeating: 0.0, count: starts.count)
        var prices = Prices(fallback: tracker.rates.sanitized())

        for bucket in buckets {
            let bucketCost = prices.cost(of: bucket)
            tokens += bucket.tokens
            cost += bucketCost
            byProject[bucket.project ?? "Unknown", default: 0] += bucketCost
            byModel[bucket.model, default: ModelUsage(model: bucket.model, costUSD: 0)].costUSD += bucketCost
            byModel[bucket.model]?.tokens += bucket.tokens
            if let index = period.bucketIndex(for: bucket.start, starts: starts) { series[index] += bucketCost }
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
                // API days are UTC; their midday falls on the local day they match.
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
