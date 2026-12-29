import Foundation

/// Deterministic sample data. With the default settings it reproduces the
/// reference design exactly: €0.58 / €2.44 / €2.60 spent today.
public struct DemoUsageSource: UsageSource {
    /// Today's spend per provider in display-currency units at the reference
    /// 10× multiplier, and how that spend splits across token types.
    struct Profile {
        var todaySpend: Double
        var mix: (input: Double, output: Double, cacheWrite: Double, cacheRead: Double)
    }

    static let referenceMultiplier = 10.0

    static func profile(for provider: Provider) -> Profile {
        switch provider {
        case .openAI: Profile(todaySpend: 0.58, mix: (0.38, 0.52, 0, 0.10))
        case .anthropic: Profile(todaySpend: 2.44, mix: (0.10, 0.46, 0.22, 0.22))
        case .google: Profile(todaySpend: 2.60, mix: (0.45, 0.55, 0, 0))
        case .custom: Profile(todaySpend: 1.10, mix: (0.5, 0.5, 0, 0))
        }
    }

    public init() {}

    public func outcomes(
        for trackers: [Tracker], period: UsagePeriod, settings: Preferences, now: Date, calendar: Calendar
    ) async -> [String: TrackerOutcome] {
        Dictionary(uniqueKeysWithValues: trackers.map { tracker in
            (tracker.id, .sample(sample(for: tracker, period: period, settings: settings, now: now, calendar: calendar)))
        })
    }

    public func sample(for tracker: Tracker, period: UsagePeriod, settings: Preferences, now: Date, calendar: Calendar) -> UsageSample {
        let profile = Self.profile(for: tracker.provider)
        let rates = tracker.rates.sanitized()
        let multiplier = settings.demoRateMultiplier
        let todayUSD = settings.currency.toUSD(profile.todaySpend)

        // Tokens that cost `usd` at the reference multiplier for this mix.
        func tokens(costingUSD usd: Double) -> TokenCounts {
            func t(_ share: Double, _ rate: Double) -> Int64 {
                let perToken = rate * Self.referenceMultiplier / 1_000_000
                return perToken > 0 ? TokenCounts.whole(usd * share / perToken) : 0
            }
            return TokenCounts(
                input: t(profile.mix.input, rates.input),
                output: t(profile.mix.output, rates.output),
                cacheWrite5m: t(profile.mix.cacheWrite, rates.cacheWrite5m),
                cacheRead: t(profile.mix.cacheRead, rates.cacheRead)
            )
        }

        // Past days wobble deterministically around today's figure.
        let dayFactors: [Double] = (0..<period.dayCount).map { offset in
            offset == 0 ? 1 : 0.55 + 0.8 * Self.noise(seed: tracker.id, day: offset)
        }
        var total = TokenCounts.zero
        var dailyTokens: [TokenCounts] = []
        for factor in dayFactors.reversed() {
            let day = tokens(costingUSD: todayUSD * factor)
            dailyTokens.append(day)
            total += day
        }

        let activeRates = rates.scaled(by: multiplier)
        let series: [Double]
        if period == .today {
            // Spread today's usage over a plausible working-hours curve.
            let weights = (0..<24).map { hour -> Double in
                let h = Double(hour)
                return max(0, exp(-pow((h - 14) / 4.2, 2))) * (0.6 + 0.4 * Self.noise(seed: tracker.id, day: 100 + hour))
            }
            let sum = weights.reduce(0, +)
            let todayCost = activeRates.cost(of: total)
            series = weights.map { todayCost * $0 / sum }
        } else {
            series = dailyTokens.map { activeRates.cost(of: $0) }
        }

        return UsageSample(
            tokens: total,
            costUSD: activeRates.cost(of: total),
            series: series,
            isEstimate: true,
            sourceLabel: "Demo · \(Format.multiplier(multiplier)) example rates"
        )
    }

    /// Stable pseudo-random value in 0…1.
    static func noise(seed: String, day: Int) -> Double {
        var hash = LogUsageStore.Scanner.fnv1a("\(seed)#\(day)")
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        return Double(hash % 10_000) / 10_000
    }
}

/// The user's own typical daily token mix × the tracker's rates.
public struct ManualUsageSource: UsageSource {
    public init() {}

    public func outcomes(
        for trackers: [Tracker], period: UsagePeriod, settings: Preferences, now: Date, calendar: Calendar
    ) async -> [String: TrackerOutcome] {
        Dictionary(uniqueKeysWithValues: trackers.map { ($0.id, .sample(Self.sample(for: $0, period: period))) })
    }

    static func sample(for tracker: Tracker, period: UsagePeriod) -> UsageSample {
        let days = period.dayCount
        let daily = tracker.manualDailyTokens
        let rates = tracker.rates.sanitized()
        let dailyCost = rates.cost(of: daily)
        let series = period == .today ? [] : Array(repeating: dailyCost, count: days)
        return UsageSample(
            tokens: daily.scaled(by: Double(days)),
            costUSD: dailyCost * Double(days),
            series: series,
            isEstimate: true,
            sourceLabel: "Manual entries"
        )
    }
}

extension Format {
    /// "10×", "2.5×".
    public static func multiplier(_ value: Double) -> String {
        // Also called with what's being typed, before it's sanitised.
        let value = value.isFinite ? min(max(value, 0), 1e6) : 0
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded))×" : "\(rounded)×"
    }
}
