import Foundation
import Testing
@testable import TokenrailCore

@Suite("Preferences")
struct PreferencesTests {
    @Test func missingKeysFallBackToDefaults() throws {
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(#"{"autoHide": false, "futureKey": 1}"#.utf8))
        #expect(decoded.autoHide == false)
        #expect(decoded.trackers == Preferences.defaultTrackers)
        #expect(decoded.dataMode == .demo)
    }

    @Test func sanitizeRepairsHostileValues() {
        var prefs = Preferences()
        prefs.trackers[0].dailyBudget = .infinity
        prefs.trackers[1].id = prefs.trackers[0].id // duplicate id
        prefs.trackers[2].connector = .claudeCodeLogs // not valid for Google
        prefs.railPosition = 7
        prefs.currency.perUSD = -1
        prefs.pinnedTrackerID = "nope"
        let clean = prefs.sanitized()
        #expect(clean.trackers.count == 2)
        #expect(clean.trackers[0].dailyBudget == 5)
        #expect(clean.trackers[1].connector == LiveConnector.none)
        #expect(clean.railPosition == 1)
        #expect(clean.currency.perUSD == 0.0001)
        #expect(clean.pinnedTrackerID == nil)
    }

    @Test func storeRoundTripsWithPrivatePermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(url: dir.appending(path: "settings.json"))
        var prefs = Preferences()
        prefs.ringDisplay = .tokens
        try store.save(prefs)
        #expect(store.load().ringDisplay == .tokens)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func corruptFileIsMovedAsideNotTrusted() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "settings.json")
        try Data("{not json".utf8).write(to: url)
        #expect(SettingsStore(url: url).load() == Preferences())
        #expect(FileManager.default.fileExists(atPath: dir.appending(path: "settings.corrupt.json").path))
    }
}

@Suite("Demo and manual sources")
struct DemoTests {
    @Test func demoReproducesTheReferenceDesign() async {
        let prefs = Preferences()
        let outcomes = await DemoUsageSource().outcomes(for: prefs.trackers, period: .today, settings: prefs, now: Date(), calendar: .current)
        let readings = ReadingBuilder.build(settings: prefs, outcomes: outcomes)
        let spent = readings.map { Format.money($0.spent, currency: .eur) }
        let left = readings.map { Format.money($0.left, currency: .eur) }
        let used = readings.map { Format.percent($0.fraction) }
        #expect(spent == ["€0.58", "€2.44", "€2.60"])
        #expect(left == ["€2.19", "€0.89", "€2.39"])
        #expect(used == ["21%", "73%", "52%"])
        let totals = ReadingBuilder.totals(readings)
        #expect(Format.money(totals.spent, currency: .eur) == "€5.62")
        #expect(Format.money(totals.left, currency: .eur) == "€5.47")
        #expect(Format.percent(totals.fraction) == "51%")
    }

    @Test func demoMultiplierScalesCostNotTokens() async {
        var prefs = Preferences()
        let ten = DemoUsageSource().sample(for: prefs.trackers[1], period: .today, settings: prefs, now: Date(), calendar: .current)
        prefs.demoRateMultiplier = 1
        let one = DemoUsageSource().sample(for: prefs.trackers[1], period: .today, settings: prefs, now: Date(), calendar: .current)
        #expect(ten.tokens == one.tokens)
        #expect(abs(ten.costUSD - one.costUSD * 10) < 1e-9)
    }

    @Test func demoIsDeterministic() {
        let prefs = Preferences()
        let a = DemoUsageSource().sample(for: prefs.trackers[0], period: .last30Days, settings: prefs, now: Date(), calendar: .current)
        let b = DemoUsageSource().sample(for: prefs.trackers[0], period: .last30Days, settings: prefs, now: Date(), calendar: .current)
        #expect(a == b)
        #expect(a.series.count == 30)
    }

    @Test func manualScalesByDays() {
        let tracker = Preferences.defaultTrackers[1]
        let day = ManualUsageSource.sample(for: tracker, period: .today)
        let week = ManualUsageSource.sample(for: tracker, period: .last7Days)
        #expect(abs(week.costUSD - day.costUSD * 7) < 1e-9)
        #expect(week.tokens.total == day.tokens.total * 7)
    }

    @Test func overBudgetReadings() {
        var prefs = Preferences()
        prefs.currency = CurrencySettings(code: .usd)
        let sample = UsageSample(tokens: .zero, costUSD: 5, isEstimate: true, sourceLabel: "")
        let reading = ReadingBuilder.build(settings: prefs, outcomes: ["openai": .sample(sample)])[0]
        #expect(reading.isOverBudget)
        #expect(reading.left == 0)
        #expect(abs(reading.overBy - (5 - 2.77)) < 1e-9)
    }
}

@Suite("Admin API parsing")
struct AdminAPITests {
    func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// Answers each endpoint with its pages, in order; `nil` fails.
    func transport(_ pages: [String: [Data?]]) -> FakeTransport {
        FakeTransport { request in
            let list = pages[request.url!.lastPathComponent] ?? []
            let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value
            guard let data = list[page.flatMap { Int($0) } ?? 0] else { return (Data(), 500) }
            return (data, 200)
        }
    }

    let days = DateInterval(start: ISOTimestamp.parse("2026-12-15T00:00:00Z")!, end: ISOTimestamp.parse("2026-12-17T00:00:00Z")!)

    @Test func anthropicAmountsAreCents() async throws {
        let client = AnthropicAnalyticsClient(apiKey: "k", transport: transport([
            "cost": [try fixture("anthropic-cost")], "usage": [try fixture("anthropic-usage")],
        ]))
        let usage = try await client.fetch(days)
        #expect(abs(usage.costUSD - 245.505) < 1e-9)
        #expect(usage.costByModel.max { $0.value < $1.value }?.key == "claude-sonnet-5-5")
        #expect(usage.costByDay.count == 2)
        #expect(usage.tokens == TokenCounts(input: 1000, output: 400, cacheWrite5m: 20, cacheWrite1h: 10, cacheRead: 3000))
    }

    @Test func openAIAmountsAreDollarsAndCachedIsSubsetOfInput() async throws {
        let client = OpenAIUsageClient(apiKey: "k", transport: transport([
            "costs": [try fixture("openai-costs")], "completions": [try fixture("openai-usage")],
        ]))
        let usage = try await client.fetch(days)
        #expect(abs(usage.costUSD - 2.5) < 1e-9)
        #expect(usage.costByModel.max { $0.value < $1.value }?.key == "gpt-6.2-sol")
        #expect(usage.tokens == TokenCounts(input: 1000, output: 700, cacheRead: 4000))
    }

    @Test func pagesAddUpAndPartialAnswersArentTotals() async throws {
        func cost(next: Int?) -> Data {
            let more = next.map { #""has_more":true,"next_page":"\#($0)""# } ?? #""has_more":false"#
            return Data(#"{"data":[{"start_time":0,"results":[{"amount":{"value":1}}]}],\#(more)}"#.utf8)
        }
        let tokens = Data(#"{"data":[{"results":[{"input_tokens":5,"output_tokens":1}]}],"has_more":true,"next_page":"1"}"#.utf8)

        let two = OpenAIUsageClient(apiKey: "k", transport: transport(["costs": [cost(next: 1), cost(next: nil)], "completions": [tokens, nil]]))
        let usage = try await two.fetch(days)
        #expect(usage.costUSD == 2)
        #expect(!usage.hasTokens && usage.tokens == .zero) // its second page failed

        let endless = OpenAIUsageClient(apiKey: "k", transport: transport(["costs": [cost(next: 0)]]))
        await #expect(throws: UsageError.self) { try await endless.fetch(days) }
    }

    /// The APIs bill UTC days. Each local day must count exactly one.
    @Test(arguments: [
        ("Europe/Madrid", "2026-12-16T10:00:00Z", "2026-12-16"), ("Europe/Madrid", "2026-12-15T23:30:00Z", "2026-12-16"),
        ("America/Los_Angeles", "2026-12-16T20:00:00Z", "2026-12-16"), ("America/Los_Angeles", "2026-12-17T04:00:00Z", "2026-12-16"),
        ("Asia/Tokyo", "2026-12-16T10:00:00Z", "2026-12-16"), ("Asia/Kolkata", "2026-12-16T10:00:00Z", "2026-12-16"),
        ("UTC", "2026-12-16T00:00:00Z", "2026-12-16"),
    ])
    func localDaysMatchOneUTCDayEach(zone: String, time: String, today: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        let now = ISOTimestamp.parse(time)! as Date
        let day = ISOTimestamp.parse("\(today)T00:00:00Z")! as Date
        for period in UsagePeriod.allCases {
            let range = UTCDays.matching(localDaysFrom: period.interval(now: now, calendar: calendar).start, through: now, calendar: calendar)
            #expect(range.duration == Double(period.dayCount) * 86_400)
            #expect(range.end == day.addingTimeInterval(86_400))
        }
    }

    @Test func aUTCDayThatHasNotBegunIsntRequested() async {
        var prefs = Preferences()
        prefs.trackers[0].connector = .openAIAPI
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let called = Counter()
        let source = LiveUsageSource(
            store: LogUsageStore(roots: [:], indexURL: nil), secrets: EphemeralSecretStore([.openAIAdmin: "k"]),
            fetchBilled: { _, _, _ in called.increment(); return BilledUsage() }, limits: .none
        )
        let earlyMorning = ISOTimestamp.parse("2026-12-15T22:00:00Z")! as Date // 07:00 on the 16th
        let outcomes = await source.outcomes(for: [prefs.trackers[0]], period: .today, settings: prefs, now: earlyMorning, calendar: tokyo)
        guard case .sample(let sample) = outcomes["openai"] else { Issue.record("expected sample"); return }
        #expect(sample.costUSD == 0 && called.value == 0)
    }

    @Test func aRefusedKeychainIsntAMissingKey() async {
        struct Locked: SecretStore {
            func hint(_ key: SecretKey) -> String? { "saved" }
            func read(_ key: SecretKey) throws -> String? { throw CocoaError(.fileReadNoPermission) }
            func write(_ value: String, for key: SecretKey) throws {}
            func delete(_ key: SecretKey) throws {}
        }
        var prefs = Preferences()
        prefs.trackers[0].connector = .openAIAPI
        let source = LiveUsageSource(store: LogUsageStore(roots: [:], indexURL: nil), secrets: Locked(), limits: .none)
        let outcomes = await source.outcomes(for: [prefs.trackers[0]], period: .today, settings: prefs, now: Date(), calendar: .current)
        #expect(outcomes["openai"] == .failure(.keychainRefused))
    }

    @Test func anthropicRequestCarriesRequiredHeadersOnly() {
        let client = AnthropicAnalyticsClient(apiKey: "sk-ant-admin-test")
        let request = client.request(endpoint: "cost", range: days, page: nil)
        #expect(request.url?.host() == "api.anthropic.com")
        #expect(request.url?.scheme == "https")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-admin-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "analytics-usage-cost-2026-08-24")
        #expect(request.url?.query()?.contains("time_bucket_width=1d") == true)
        #expect(request.url?.query()?.contains("sk-ant") == false) // key never in the URL
    }

    @Test func statusCodesMapToSafeErrors() throws {
        func response(_ code: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: code, httpVersion: nil, headerFields: nil)!
        }
        #expect(throws: UsageError.unauthorized) { try HTTPStatus.check(response(401), notFound: "") }
        #expect(throws: UsageError.rateLimited) { try HTTPStatus.check(response(429), notFound: "") }
        #expect(throws: UsageError.notAvailable("x")) { try HTTPStatus.check(response(404), notFound: "x") }
        try HTTPStatus.check(response(200), notFound: "")
    }

    @Test func liveSourceNeedsAKeyAndNeverCallsWithoutOne() async {
        var prefs = Preferences()
        prefs.dataMode = .live
        prefs.trackers[1].connector = .anthropicAPI
        let called = Counter()
        let source = LiveUsageSource(
            store: LogUsageStore(roots: [:], indexURL: nil),
            secrets: EphemeralSecretStore(),
            fetchBilled: { _, _, _ in called.increment(); return BilledUsage() }
        )
        let outcomes = await source.outcomes(for: [prefs.trackers[1]], period: .today, settings: prefs, now: Date(), calendar: .current)
        #expect(outcomes["anthropic"] == .failure(.missingKey))
        #expect(called.value == 0)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
