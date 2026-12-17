import Foundation
import Testing
@testable import TokenrailCore

@Suite("Codex compressed logs and plan limits")
struct CodexCompressedTests {
    let now = ISOTimestamp.parse("2026-12-16T12:00:00Z")!

    func fixtureURL() throws -> URL {
        try #require(Bundle.module.url(forResource: "codex-rollout.jsonl", withExtension: "zst", subdirectory: "Fixtures"))
    }

    @Test func zstdDecodesEveryFrame() throws {
        let data = try Data(contentsOf: fixtureURL())
        let text = try data.withUnsafeBytes { String(decoding: try Zstd.decompress($0), as: UTF8.self) }
        #expect(text.split(separator: "\n").count == 4) // two frames, two lines each
        #expect(text.hasPrefix(#"{"timestamp":"2026-12-16T10:00:00Z""#))
    }

    @Test func zstdRejectsGarbageAndCapsOutput() throws {
        let garbage = Data("definitely not zstd".utf8)
        #expect(throws: Zstd.Failure.self) { try garbage.withUnsafeBytes { try Zstd.decompress($0) } }
        let data = try Data(contentsOf: fixtureURL())
        #expect(throws: Zstd.Failure.tooLarge) { try data.withUnsafeBytes { try Zstd.decompress($0, limit: 100) } }
    }

    @Test func indexesCompressedRolloutsAndKeepsTheNewestLimits() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try FileManager.default.copyItem(at: fixtureURL(), to: fx.codex.appending(path: "2026/12/16/rollout-a.jsonl.zst"))
        let store = fx.store()
        await store.refresh(now: now)

        let day = DateInterval(start: ISOTimestamp.parse("2026-12-16T00:00:00Z")!, end: now)
        let total = await store.buckets(kind: .codex, in: day).reduce(TokenCounts.zero) { $0 + $1.tokens }
        // Two distinct totals; the re-emitted 2200 (a rate-limit refresh) is not counted twice.
        #expect(total == TokenCounts(input: 1400, output: 200, cacheRead: 600))

        let limits = try #require(await store.planLimits(kind: .codex))
        #expect(limits.planType == "plus")
        #expect(limits.windows.map(\.usedPercent) == [12, 32]) // from the refresh, the newest snapshot
        #expect(await store.planLimits(kind: .claudeCode) == nil)

        // A second refresh with an unchanged file reads nothing new.
        await store.refresh(now: now)
        let again = await store.buckets(kind: .codex, in: day).reduce(TokenCounts.zero) { $0 + $1.tokens }
        #expect(again == total)
    }

    @Test func expiredWindowsReadZero() throws {
        let limits = PlanLimits(observedAt: 0, windows: [
            .init(usedPercent: 80, windowMinutes: 300, resetsAt: now.timeIntervalSince1970 - 60),
            .init(usedPercent: 32, windowMinutes: 10_080, resetsAt: now.timeIntervalSince1970 + 86_400),
        ], planType: nil)
        let quotas = limits.quotas(now: now)
        #expect(quotas.map(\.label) == ["5-hour limit", "Weekly limit"])
        #expect(quotas[0].usedFraction == 0 && quotas[0].resetsAt == nil)
        #expect(abs(quotas[1].usedFraction - 0.32) < 1e-9)
    }

    @Test func windowTitles() {
        #expect(PlanLimits.Window(usedPercent: 1, windowMinutes: 300, resetsAt: nil).title == "5-hour limit")
        #expect(PlanLimits.Window(usedPercent: 1, windowMinutes: 10_080, resetsAt: nil).title == "Weekly limit")
        #expect(PlanLimits.Window(usedPercent: 1, windowMinutes: 1_440, resetsAt: nil).title == "Daily limit")
        #expect(PlanLimits.Window(usedPercent: 1, windowMinutes: 45, resetsAt: nil).title == "45-minute limit")
    }
}

@Suite("Budgets")
struct BudgetTests {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func bucket(day: Int, hour: Int = 10, output: Int64) -> UsageBucket {
        // 2026-12-01 + day, priced at Sonnet 5.5 ($10 / M output).
        let base = ISOTimestamp.parse("2026-12-01T00:00:00Z")!.timeIntervalSince1970
        let h = Int32((base + Double(day) * 86_400 + Double(hour) * 3_600) / 3_600)
        return UsageBucket(kind: .claudeCode, hour: h, model: "claude-sonnet-5-5", tokens: TokenCounts(output: output))
    }

    @Test func typicalDayAveragesActiveDaysOnly() throws {
        let tracker = Preferences.defaultTrackers[1]
        let buckets = [
            bucket(day: 0, output: 1_000_000), bucket(day: 0, hour: 15, output: 1_000_000), // $20
            bucket(day: 3, output: 4_000_000), // $40
        ]
        let typical = try #require(LiveUsageSource.typicalDay(buckets, tracker: tracker, calendar: calendar))
        #expect(abs(typical - 30) < 1e-9) // idle days don't drag it down
        #expect(LiveUsageSource.typicalDay([], tracker: tracker, calendar: calendar) == nil)
    }

    func liveReading(autoBudget: Bool, spentUSD: Double, typical: Double?, quotas: [QuotaUsage] = []) throws -> TrackerReading {
        var prefs = Preferences()
        prefs.dataMode = .live
        prefs.currency = CurrencySettings(code: .usd, perUSD: 1)
        prefs.trackers[1].autoBudget = autoBudget
        let sample = UsageSample(tokens: .zero, costUSD: spentUSD, quotas: quotas, isEstimate: true, sourceLabel: "x", typicalDailyUSD: typical)
        return try #require(ReadingBuilder.build(settings: prefs, outcomes: ["anthropic": .sample(sample)]).first { $0.id == "anthropic" })
    }

    @Test func autoBudgetMeasuresAgainstTypicalDay() throws {
        let reading = try liveReading(autoBudget: true, spentUSD: 120, typical: 80)
        #expect(reading.budgetBasis == .typicalDay)
        #expect(reading.budget == 80)
        #expect(abs(reading.fraction - 1.5) < 1e-9)
        #expect(!reading.isOverBudget) // a busy day isn't a blown budget
    }

    @Test func fixedBudgetStillFlagsOverspend() throws {
        let reading = try liveReading(autoBudget: false, spentUSD: 7.7, typical: 80)
        #expect(reading.budgetBasis == .fixed)
        #expect(reading.budget == 3.33)
        #expect(reading.isOverBudget)
    }

    @Test func autoBudgetFallsBackWithoutHistory() throws {
        let reading = try liveReading(autoBudget: true, spentUSD: 1, typical: nil)
        #expect(reading.budgetBasis == .fixed)
        #expect(reading.budget == 3.33)
    }

    @Test func planLimitsDriveTheRingButMoneyStaysInTotals() throws {
        let reading = try liveReading(
            autoBudget: true, spentUSD: 10, typical: 80,
            quotas: [QuotaUsage(label: "5-hour limit", usedFraction: 0.04, resetsAt: nil),
                     QuotaUsage(label: "Weekly limit", usedFraction: 0.3, resetsAt: nil)]
        )
        #expect(reading.isQuota && reading.hasCost)
        #expect(abs(reading.fraction - 0.3) < 1e-9)
        #expect(reading.bindingQuota?.name == "Weekly limit")
        #expect(ReadingBuilder.totals([reading]).spent == 10)
    }

    @Test func autoBudgetDefaultsOnForOldSettings() throws {
        let json = #"{"id":"anthropic","name":"Claude","provider":"anthropic","accent":"coral","dailyBudget":3.33,"connector":"claudeCodeLogs"}"#
        let tracker = try JSONDecoder().decode(Tracker.self, from: Data(json.utf8))
        #expect(tracker.autoBudget)
    }
}
