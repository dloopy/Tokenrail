import Foundation
import Testing
@testable import TokenrailCore

@Suite("Tokens and pricing")
struct PricingTests {
    @Test func costSumsEveryTokenType() {
        let rates = TokenRates(input: 2, output: 10, cacheWrite5m: 2.5, cacheWrite1h: 4, cacheRead: 0.1)
        let tokens = TokenCounts(input: 1_000_000, output: 500_000, cacheWrite5m: 200_000, cacheWrite1h: 100_000, cacheRead: 2_000_000)
        // 2 + 5 + 0.5 + 0.4 + 0.2
        #expect(abs(rates.cost(of: tokens) - 8.1) < 1e-9)
    }

    @Test func tokenCountsNeverGoNegative() {
        let t = TokenCounts(input: -5, output: 3)
        #expect(t.input == 0)
        #expect(t.total == 3)
    }

    @Test func sanitizedRatesAreFiniteAndBounded() {
        let bad = TokenRates(input: .nan, output: -1, cacheWrite5m: .infinity, cacheWrite1h: 1e9, cacheRead: 0.5).sanitized()
        #expect(bad.input == 0)
        #expect(bad.output == 0)
        #expect(bad.cacheWrite5m == 0)
        #expect(bad.cacheWrite1h == 10_000)
        #expect(bad.cacheRead == 0.5)
    }

    @Test(arguments: [
        ("claude-opus-5-5", 4.0, 0.20),
        ("claude-opus-5", 5.0, 0.5),
        ("claude-opus-4-1-20250805", 15.0, 1.5),
        ("claude-opus-4-5-20251101", 5.0, 0.5),
        ("claude-sonnet-5-5", 2.0, 0.10),
        ("claude-sonnet-4-5-20250929", 3.0, 0.3),
        ("claude-fable-5-2", 8.0, 0.20),
        ("claude-fable-5", 10.0, 1.0),
        ("CLAUDE-HAIKU-5-5", 0.10, 0.01),
        ("claude-opus-5-6", 4.0, 0.20),
        ("claude-sonnet-5-6", 2.0, 0.10),
        ("gpt-6.3-astra", 8.0, 0.40),
        ("gpt-5.5-2026-04-23", 5.0, 0.50),
        ("gpt-6.2-sol+long", 4.0, 0.20),
        ("claude-opus-5-5+fast", 8.0, 0.40),
        ("claude-haiku-5-5+long", 0.50, 0.05),
    ])
    func priceBookKnowsPublishedPrices(model: String, input: Double, cacheRead: Double) throws {
        let rates = try #require(PriceBook.rates(forModel: model))
        #expect(rates.input == input)
        #expect(abs(rates.cacheRead - cacheRead) < 1e-9)
    }

    @Test func unknownModelsHaveNoPublishedPrice() {
        // A new model must not inherit the price of an older namesake.
        for id in ["", "+fast", "codex-auto-review", "claude-opus-5-7", "claude-opus-5-55", "gpt-6.3-astra-mini"] {
            #expect(PriceBook.rates(forModel: id) == nil, "\(id)")
        }
    }

    @Test func dearerRequestsAreMarkedOnTheModel() {
        #expect(PriceBook.pricedID("claude-haiku-5-5", promptTokens: 100_000) == "claude-haiku-5-5")
        #expect(PriceBook.pricedID("claude-haiku-5-5", promptTokens: 100_001) == "claude-haiku-5-5+long")
        #expect(PriceBook.pricedID("claude-opus-5-5", promptTokens: 900_000, isFast: true) == "claude-opus-5-5+fast")
        #expect(PriceBook.pricedID("gpt-6.3-astra", promptTokens: 272_001) == "gpt-6.3-astra+long")
        #expect(PriceBook.rates(forModel: "gpt-6.3-astra+long")?.output == 60)
        #expect(ModelNaming.displayName(for: "claude-opus-5-5+fast") == "Claude Opus 5.5")
    }

    @Test func hugeCountsStayCountable() throws {
        let huge = TokenCounts(input: .max, output: .max, cacheWrite5m: .max, cacheWrite1h: .max, cacheRead: .max)
        #expect((huge + huge).total == 5 * TokenCounts.limit)
        #expect(huge.scaled(by: 1e300).total == 5 * TokenCounts.limit)
        let json = #"{"input":9000000000000000000,"output":-5,"cacheWrite5m":0,"cacheWrite1h":0,"cacheRead":0}"#
        #expect(try JSONDecoder().decode(TokenCounts.self, from: Data(json.utf8)) == TokenCounts(input: TokenCounts.limit))
        let line = LogFixture.claudeLine(id: "m", request: "r", at: "2026-12-16T10:00:00Z", input: Int.max, output: 1)
        #expect(LogLineParser.parseClaudeCode(Data(line.utf8))?.tokens.input == TokenCounts.limit)
    }

    @Test func extremeNumbersFormat() {
        #expect(Format.percent(1e300) == "999%+" && Format.percent(-1) == "0%")
        #expect(Format.countdown(to: Date(timeIntervalSince1970: 1e300), now: Date()).contains("d"))
    }

    @Test func hiddenTrackersCantBePinned() {
        var prefs = Preferences(showsRail: true, pinnedTrackerID: "google")
        #expect(prefs.sanitized().pinnedTrackerID == "google")
        prefs.trackers[2].isVisible = false
        #expect(prefs.sanitized().pinnedTrackerID == nil)
    }
}

@Suite("Model naming")
struct ModelNamingTests {
    @Test(arguments: [
        ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude-fable-5-2", "Claude Fable 5.2"),
        ("claude-3-5-haiku-20241022", "Claude 3.5 Haiku"),
        ("claude-opus-4-1-20250805", "Claude Opus 4.1"),
        ("gpt-6.2-sol", "GPT-6.2 Sol"),
        ("gpt-4o-2024-08-06", "GPT-4o"),
        ("gemini-2.5-pro", "Gemini 2.5 Pro"),
        ("", "Unknown model"),
    ])
    func displayNames(raw: String, expected: String) {
        #expect(ModelNaming.displayName(for: raw) == expected)
    }
}

@Suite("Timestamps")
struct TimestampTests {
    @Test func parsesFractionalUTC() throws {
        let value = try #require(ISOTimestamp.parse(Array("2026-12-06T09:35:31.810Z".utf8)))
        let reference = ISO8601DateFormatter()
        reference.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expected = try #require(reference.date(from: "2026-12-06T09:35:31.810Z")).timeIntervalSince1970
        #expect(abs(value - expected) < 0.0005)
    }

    @Test func parsesWholeSecondsAndLeapDay() throws {
        let value = try #require(ISOTimestamp.parse(Array("2028-02-29T00:00:00Z".utf8)))
        #expect(value == 1_835_395_200)
    }

    @Test(arguments: ["", "2026-13-01T00:00:00Z", "2026-12-06 09:35:31Z", "2026-12-06T09:35:31+01:00", "garbage"])
    func rejectsMalformed(_ input: String) {
        #expect(ISOTimestamp.parse(Array(input.utf8)) == nil)
    }
}

@Suite("Periods")
struct PeriodTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return c
    }

    @Test func todayStartsAtLocalMidnight() {
        let now = ISOTimestamp.parse("2026-12-16T21:30:00Z")!
        let interval = UsagePeriod.today.interval(now: now, calendar: calendar)
        #expect(interval.start == ISOTimestamp.parse("2026-12-15T23:00:00Z")!)
        #expect(interval.end == now)
    }

    @Test func sevenDaysIncludesToday() {
        let now = ISOTimestamp.parse("2026-12-16T10:00:00Z")!
        let interval = UsagePeriod.last7Days.interval(now: now, calendar: calendar)
        #expect(interval.start == ISOTimestamp.parse("2026-12-09T23:00:00Z")!)
        #expect(UsagePeriod.last7Days.bucketStarts(now: now, calendar: calendar).count == 7)
    }

    @Test func bucketIndexFindsTheRightSlot() {
        let now = ISOTimestamp.parse("2026-12-16T10:00:00Z")!
        let starts = UsagePeriod.today.bucketStarts(now: now, calendar: calendar)
        #expect(starts.count == 24)
        #expect(UsagePeriod.today.bucketIndex(for: ISOTimestamp.parse("2026-12-16T09:15:00Z")!, starts: starts) == 10)
        #expect(UsagePeriod.today.bucketIndex(for: ISOTimestamp.parse("2026-12-14T09:15:00Z")!, starts: starts) == nil)
    }
}

@Suite("Formatting")
struct FormattingTests {
    @Test func money() {
        #expect(Format.money(2.44, currency: .eur) == "€2.44")
        #expect(Format.money(129.37, currency: .usd) == "$129")
        #expect(Format.money(1995.3, currency: .gbp) == "£1,995")
        #expect(Format.money(.nan, currency: .eur) == "€0.00")
    }

    @Test func percentAndTokens() {
        #expect(Format.percent(0.733) == "73%")
        #expect(Format.percent(25) == "999%+")
        #expect(Format.tokens(830) == "830")
        #expect(Format.tokens(12_400) == "12K")
        #expect(Format.tokens(1_240_000) == "1.2M")
        #expect(Format.tokens(3_900_000_000) == "3.9B")
    }
}

@Suite("Secrets")
struct SecretTests {
    @Test func validatesShapeAndRejectsInjection() {
        let good = "sk-ant-admin01-" + String(repeating: "a", count: 40)
        #expect(SecretKey.anthropicAdmin.validate("  \(good)\n") == good)
        #expect(SecretKey.anthropicAdmin.validate("sk-ant-api03-" + String(repeating: "a", count: 40)) == nil)
        #expect(SecretKey.anthropicAdmin.validate(good + "\r\nX-Evil: 1") == nil)
        #expect(SecretKey.openAIAdmin.validate("sk-admin-" + String(repeating: "b", count: 30)) != nil)
        #expect(SecretKey.openAIAdmin.validate("sk-admin-short") == nil)
    }

    @Test func redactionHidesTheMiddle() {
        let redacted = SecretKey.redacted("sk-ant-admin01-abcdefghijklmnop1234")
        #expect(redacted == "sk-ant…1234")
    }
}

@Suite("SVG path & brand marks")
struct SVGPathTests {
    @Test func parsesCompactSyntaxAndArcs() throws {
        let path = try SVGPath.parse("M0 0h10v10H0zm2.5.5a1 1 0 01.5.5l-1-1")
        let box = path.boundingBoxOfPath
        #expect(abs(box.minX) < 0.001 && abs(box.maxX - 10) < 0.001)
        #expect(abs(box.maxY - 10) < 0.001)
    }

    @Test func arcReachesItsEndpoint() throws {
        // Half circle of radius 5 from (0,5) to (10,5) bulging upwards.
        let path = try SVGPath.parse("M0 5A5 5 0 0 1 10 5")
        #expect(abs(path.currentPoint.x - 10) < 0.0001)
        #expect(abs(path.boundingBoxOfPath.minY) < 0.05)
    }

    @Test func rejectsGarbage() {
        #expect(throws: SVGPath.ParseError.self) { try SVGPath.parse("M0 0 L x") }
        #expect(throws: SVGPath.ParseError.self) { try SVGPath.parse("10 10") }
    }

    @Test(arguments: BrandMark.allCases)
    func brandMarksFitTheirBox(_ mark: BrandMark) throws {
        let box = try SVGPath.parse(mark.pathData).boundingBoxOfPath
        #expect(!box.isEmpty)
        #expect(box.minX >= -0.01 && box.minY >= -0.01)
        #expect(box.maxX <= 24.01 && box.maxY <= 24.01)
        #expect(box.width > 20 && box.height > 20)
    }

    @Test func providersMapToMarks() {
        #expect(BrandMark(provider: .anthropic) == .claude)
        #expect(BrandMark(provider: .custom) == nil)
    }
}
