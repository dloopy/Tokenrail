import Foundation
import Testing
@testable import TokenrailCore

@Suite("Billed cache")
struct BilledCacheTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let tracker = Preferences().trackers[0]

    private func key(_ period: UsagePeriod = .today, at date: Date? = nil) -> BilledCache.Key {
        .init(tracker: tracker, period: period, now: date ?? now, calendar: utc)
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func sample(_ cost: Double) -> UsageSample {
        UsageSample(tokens: .zero, costUSD: cost, isEstimate: false, sourceLabel: "Admin API")
    }

    @Test func answersAreKeptForTenMinutes() {
        var cache = BilledCache()
        #expect(cache.outcome(for: key(), now: now) == nil)
        #expect(cache.record(.sample(sample(3)), for: key(), now: now) == .sample(sample(3)))
        #expect(cache.outcome(for: key(), now: now.addingTimeInterval(599)) == .sample(sample(3)))
        #expect(cache.outcome(for: key(), now: now.addingTimeInterval(600)) == nil)
        #expect(cache.outcome(for: key(.last7Days), now: now) == nil)
    }

    @Test func aPassingProblemKeepsTheLastFigures() {
        var cache = BilledCache()
        _ = cache.record(.sample(sample(3)), for: key(), now: now)
        let later = now.addingTimeInterval(700)
        guard case .sample(let shown) = cache.record(.failure(.network("offline")), for: key(), now: later) else {
            Issue.record("expected the last figures")
            return
        }
        #expect(shown.costUSD == 3)
        #expect(shown.sourceLabel.contains("last known"))
        // Being offline is worth another try soon.
        #expect(cache.outcome(for: key(), now: later.addingTimeInterval(59)) != nil)
        #expect(cache.outcome(for: key(), now: later.addingTimeInterval(60)) == nil)
    }

    @Test func aRejectedKeyIsNotHiddenBehindOldFigures() {
        var cache = BilledCache()
        _ = cache.record(.sample(sample(3)), for: key(), now: now)
        #expect(cache.record(.failure(.missingKey), for: key(), now: now) == .failure(.missingKey))
    }

    @Test func aRefusedKeychainIsNotAskedAgain() {
        var cache = BilledCache()
        _ = cache.record(.failure(.keychainRefused), for: key(), now: now)
        #expect(cache.outcome(for: key(), now: now.addingTimeInterval(3_600)) == .failure(.keychainRefused))
        #expect(cache.outcome(for: key(.last7Days), now: now) == .failure(.keychainRefused))
        cache.expire()
        #expect(cache.outcome(for: key(), now: now) == nil)
    }

    @Test func refreshingWhileOfflineKeepsTheLastFigures() {
        var cache = BilledCache()
        _ = cache.record(.sample(sample(5)), for: key(), now: now)
        cache.expire()
        #expect(cache.outcome(for: key(), now: now) == nil)
        guard case .sample(let shown) = cache.record(.failure(.network("offline")), for: key(), now: now) else {
            Issue.record("expected the last figures")
            return
        }
        #expect(shown.costUSD == 5)
    }

    @Test func midnightStartsOver() {
        var cache = BilledCache()
        _ = cache.record(.sample(sample(3)), for: key(), now: now)
        let tomorrow = now.addingTimeInterval(86_400)
        #expect(cache.outcome(for: key(at: tomorrow), now: now) == nil)
    }
}

@Suite("Typed numbers and ages")
struct TypedNumberTests {
    @Test(arguments: [
        ("2.50", 2.5), ("2,50", 2.5), ("1,234.5", 1_234.5), ("1.234,5", 1_234.5), ("1,234,567", 1_234_567),
        ("0,125", 0.125), (" 12 ", 12), ("1'000", 1_000), (".5", 0.5),
    ]) func bothDecimalMarksWork(text: String, expected: Double) {
        #expect(Format.number(from: text) == expected)
    }

    @Test(arguments: ["", "abc", "-3", "1e9", "nan", "."]) func nonsenseIsRefused(text: String) {
        #expect(Format.number(from: text) == nil)
    }

    @Test func wholeNumbersIgnoreGrouping() {
        #expect(Format.number(from: "120,000", wholeOnly: true) == 120_000)
        #expect(Format.number(from: "120.000", wholeOnly: true) == 120_000)
    }

    @Test(arguments: [(0.125, 3), (8, 2), (1_234.5, 2), (120_000, 0), (0, 2)]) func editedTextReadsBack(value: Double, digits: Int) {
        let text = Format.editable(value, fractionDigits: digits)
        #expect(Format.number(from: text, wholeOnly: digits == 0) == value)
    }

    @Test func hugeMultipliersDontCrash() {
        #expect(Format.multiplier(1e20) == "1000000×")
        #expect(Format.multiplier(.nan) == "0×")
        #expect(Format.multiplier(2.5) == "2.5×")
    }

    @Test func limitsShowWhileTheLogsAreStillBeingRead() {
        let limit = QuotaUsage(name: "Weekly limit", used: 0.46, resetsAt: nil, windowMinutes: 10_080)
        var prefs = Preferences()
        prefs.dataMode = .live
        let readings = ReadingBuilder.build(settings: prefs, outcomes: ["anthropic": .loading(progress: 0.2, quotas: [limit])])
        #expect(readings.first { $0.id == "anthropic" }?.hasLevel == true)
        #expect(readings.first { $0.id == "openai" }?.hasLevel == false)
        let summary = MenuBarSummary.make(readings, currency: .eur, period: .today)
        #expect(summary?.text == "46%")
        #expect(summary?.detail == "Claude Code Weekly limit: 46% used")
        // No money total yet, rather than a wrong one.
        #expect(ReadingBuilder.totals(readings).spent == 0)
    }

    @Test func ages() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func age(_ seconds: Double) -> String { Format.age(of: now.addingTimeInterval(-seconds), now: now) }
        #expect(age(-50) == "just now")
        #expect(age(59) == "just now")
        #expect(age(300) == "5m ago")
        #expect(age(7_200) == "2h ago")
        #expect(age(2 * 86_400) == "2d ago")
    }

    @Test func statusSaysWhyThereIsNoNumber() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let seen = now.addingTimeInterval(-2 * 86_400)
        let gone = QuotaUsage(name: "5-hour limit", used: 0, resetsAt: nil, windowMinutes: 300, observedAt: seen, certainty: .unknown)
        #expect(gone.statusText(now: now) == "Used since the last reading, 2d ago")
        let low = QuotaUsage(name: "Weekly limit", used: 0.04, resetsAt: now.addingTimeInterval(86_400), windowMinutes: 10_080, observedAt: seen, certainty: .atLeast)
        #expect(low.statusText(now: now) == "At least this much, read 2d ago · resets in 1d")
    }

    @Test func smallProjectsFoldIntoOneLine() {
        var reading = ReadingBuilder.build(settings: Preferences(), outcomes: [:])[0]
        reading.projects = [5, 4, 3, 2].enumerated().map { ProjectLine(name: "p\($0.offset)", spent: $0.element, share: 0) }
        let lines = ReadingBuilder.projects([reading], limit: 2)
        #expect(lines.map(\.name) == ["p0", "p1", "2 more"])
        #expect(lines.last?.spent == 5)
        #expect(lines.last?.isRest == true)
        #expect(ReadingBuilder.projects([reading], limit: 4).count == 4)
    }
}
