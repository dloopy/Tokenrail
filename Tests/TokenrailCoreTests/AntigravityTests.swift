import Darwin
import Foundation
import Testing
@testable import TokenrailCore

@Suite("Antigravity")
struct AntigravityTests {
    func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "antigravity-user-status", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func parsesQuotasFoldingVariantsAndSkippingDisabled() throws {
        let quotas = try AntigravityQuotaParser.parse(fixture())
        #expect(quotas.map(\.name) == ["Gemini 4 Hydrogen", "Gemini 4 Neon"])
        // Variants share an allowance: the tighter one wins.
        #expect(abs(quotas[0].used - 0.4) < 1e-9)
        // Proto3 omits zero: a reset time without a fraction means exhausted.
        #expect(quotas[1].used == 1)
        #expect(quotas[1].resetsAt == ISOTimestamp.parse("2026-12-18T01:00:00Z"))
    }

    @Test func rejectsUnexpectedShapes() {
        #expect(throws: UsageError.badResponse) { try AntigravityQuotaParser.parse(Data("{}".utf8)) }
        #expect(throws: UsageError.badResponse) { try AntigravityQuotaParser.parse(Data("not json".utf8)) }
    }

    @Test func familyNames() {
        #expect(AntigravityQuotaParser.familyName("Gemini 4 Hydrogen (XHigh)") == "Gemini 4 Hydrogen")
        #expect(AntigravityQuotaParser.familyName("Claude Opus 5.5") == "Claude Opus 5.5")
        #expect(AntigravityQuotaParser.familyName("(High)") == "(High)")
    }

    @Test func launchFlags() {
        let args = ["/x/language_server", "--csrf_token", "abc-123-def", "--extension_server_port=4242", "--standalone"]
        #expect(AntigravityLocator.flag("csrf_token", in: args) == "abc-123-def")
        #expect(AntigravityLocator.flag("extension_server_port", in: args) == "4242")
        #expect(AntigravityLocator.flag("missing", in: args) == nil)
    }

    @Test func tokensMustBeHeaderSafe() {
        #expect(AntigravityLocator.isPlausibleToken("5b0a3c1e-7f4d-4c2b-9a8e-0d6f1e2a3b4c"))
        #expect(!AntigravityLocator.isPlausibleToken("short"))
        #expect(!AntigravityLocator.isPlausibleToken("abcdefgh\r\nX-Evil: 1"))
        #expect(!AntigravityLocator.isPlausibleToken("abc def ghi jkl"))
    }

    @Test func daemonFilesNeedALivePortOwnedByTheProcess() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = root.appending(path: "antigravity-cli/daemon")
        try FileManager.default.createDirectory(at: daemon, withIntermediateDirectories: true)
        // Our own pid exists but isn't listening on 1, so nothing qualifies.
        let json = #"{"pid": \#(getpid()), "httpPort": 1, "httpsPort": 0, "csrfToken": "5b0a3c1e-7f4d-4c2b"}"#
        try Data(json.utf8).write(to: daemon.appending(path: "cli_1.json"))
        #expect(AntigravityLocator(geminiRoot: root).daemonEndpoints().isEmpty)
    }

    @Test func requestsGoToLoopbackWithTheToken() throws {
        let endpoint = AntigravityEndpoint(pid: 1, port: 5555, secure: nil, csrfToken: "tok-12345678")
        let request = AntigravityClient.request(endpoint, secure: true)
        #expect(request.url?.absoluteString == "https://127.0.0.1:5555/exa.language_server_pb.LanguageServerService/GetUserStatus")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-Codeium-Csrf-Token") == "tok-12345678")
        #expect(!endpoint.description.contains("tok-12345678"))
    }

    @Test func loopbackTransportRefusesOtherHosts() async {
        let transport = LoopbackTransport()
        await #expect(throws: UsageError.badResponse) {
            _ = try await transport.get(URLRequest(url: URL(string: "https://example.com/")!))
        }
    }

    @Test func clientFallsBackFromHTTPToHTTPSAndRemembersTheWinner() async throws {
        let body = try fixture()
        let transport = FakeTransport { request in
            guard request.url?.scheme == "https" else { throw URLError(.badServerResponse) }
            return (body, 200)
        }
        let locator = FixedLocator([AntigravityEndpoint(pid: 9, port: 7000, secure: nil, csrfToken: "tok-12345678")])
        let client = AntigravityClient(locator: locator, transport: transport)

        let quotas = try await client.fetchQuotas()
        #expect(quotas.count == 2)
        #expect(transport.schemes == ["http", "https"])

        _ = try await client.fetchQuotas()
        #expect(transport.schemes.suffix(1) == ["https"]) // straight to the endpoint that worked
    }

    @Test(arguments: [(AF_INET, true), (AF_INET6, false)])
    func onlyPortsReachableOn127001Count(family: Int32, counts: Bool) throws {
        let fd = socket(family, SOCK_STREAM, 0)
        defer { close(fd) }
        var port = in_port_t(0)
        if family == AF_INET {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
            port = try listen(fd, on: &address) { $0.sin_port }
        } else {
            var only: Int32 = 1
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_addr = in6addr_loopback
            port = try listen(fd, on: &address) { $0.sin6_port }
        }
        #expect(ProcessInfoReader.listeningTCPPorts(getpid()).contains(Int(UInt16(bigEndian: port))) == counts)
    }

    private func listen<Address>(_ fd: Int32, on address: inout Address, port: (Address) -> in_port_t) throws -> in_port_t {
        var length = socklen_t(MemoryLayout<Address>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try #require(bind(fd, $0, length) == 0)
                try #require(Darwin.listen(fd, 1) == 0)
                try #require(getsockname(fd, $0, &length) == 0)
            }
        }
        return port(address)
    }

    @Test func clientReportsWhenNothingIsRunning() async {
        let client = AntigravityClient(locator: FixedLocator([]), transport: FakeTransport { _ in (Data(), 200) })
        await #expect(throws: UsageError.appNotRunning("Antigravity")) { try await client.fetchQuotas() }
    }

    @Test func clientMapsAuthFailures() async {
        let locator = FixedLocator([AntigravityEndpoint(pid: 9, port: 7000, secure: false, csrfToken: "tok-12345678")])
        let client = AntigravityClient(locator: locator, transport: FakeTransport { _ in (Data(), 401) })
        await #expect(throws: UsageError.notAvailable("Sign in to Antigravity")) { try await client.fetchQuotas() }
    }

    @Test func liveSourceTurnsQuotasIntoAQuotaReading() async throws {
        let quotas = [QuotaUsage(name: "Gemini 4 Hydrogen", used: 0.4, resetsAt: nil),
                      QuotaUsage(name: "Gemini 4 Neon", used: 0.9, resetsAt: nil)]
        let source = LiveUsageSource(
            store: LogUsageStore(roots: [:], indexURL: nil), secrets: EphemeralSecretStore(),
            fetchQuotas: { quotas }
        )
        var prefs = Preferences()
        prefs.dataMode = .live
        let google = try #require(prefs.trackers.first { $0.provider == .google })
        #expect(google.connector == .antigravity)
        let outcomes = await source.outcomes(for: [google], period: .today, settings: prefs, now: Date(), calendar: .current)
        let reading = try #require(ReadingBuilder.build(settings: prefs, outcomes: outcomes).first { $0.id == google.id })
        #expect(reading.title == "Antigravity")
        #expect(reading.isQuota)
        #expect(abs(reading.fraction - 0.9) < 1e-9) // the tightest quota drives the ring
        #expect(reading.quotas.first?.name == "Gemini 4 Neon")
        #expect(!reading.isOverBudget)
        #expect(ReadingBuilder.totals([reading]).spent == 0)
    }

    @Test func liveSourceSurfacesAppNotRunning() async throws {
        let source = LiveUsageSource(
            store: LogUsageStore(roots: [:], indexURL: nil), secrets: EphemeralSecretStore(),
            fetchQuotas: { throw UsageError.appNotRunning("Antigravity") }
        )
        var prefs = Preferences()
        prefs.dataMode = .live
        let google = try #require(prefs.trackers.first { $0.provider == .google })
        let outcomes = await source.outcomes(for: [google], period: .today, settings: prefs, now: Date(), calendar: .current)
        #expect(outcomes[google.id] == .failure(.appNotRunning("Antigravity")))
        #expect(UsageError.appNotRunning("Antigravity").message == "Open Antigravity to see its quota")
    }
}

@Suite("Per-model readings")
struct ModelBreakdownTests {
    @Test func liveReadingsListModelsMergedByDisplayName() throws {
        var prefs = Preferences()
        prefs.dataMode = .live
        prefs.currency = CurrencySettings(code: .usd, perUSD: 1)
        let sample = UsageSample(
            tokens: .zero, costUSD: 10,
            models: [
                ModelUsage(model: "claude-opus-5-5", costUSD: 3, tokens: TokenCounts(input: 10)),
                ModelUsage(model: "claude-fable-5-2", costUSD: 5),
                ModelUsage(model: "claude-opus-5-5-20261101", costUSD: 2, tokens: TokenCounts(input: 5)),
            ],
            isEstimate: true, sourceLabel: "x"
        )
        let readings = ReadingBuilder.build(settings: prefs, outcomes: ["anthropic": .sample(sample)])
        let reading = try #require(readings.first { $0.id == "anthropic" })
        #expect(reading.title == "Claude Code")
        #expect(sample.models.first?.model == "claude-fable-5-2")
        let names = reading.models.map(\.name)
        #expect(names.count == 2)
        #expect(names.first == "Claude Fable 5.2" || names.first == "Claude Opus 5.5")
        #expect(abs(reading.models.reduce(0) { $0 + $1.share } - 1) < 1e-9)
        #expect(reading.models.reduce(0) { $0 + $1.tokens } == 15)
    }

    @Test func demoReadingsKeepTheReferenceLook() throws {
        let prefs = Preferences()
        let sample = UsageSample(tokens: .zero, costUSD: 1, models: [ModelUsage(model: "gpt-6.2-sol", costUSD: 1)], isEstimate: true, sourceLabel: "x")
        let reading = try #require(ReadingBuilder.build(settings: prefs, outcomes: ["openai": .sample(sample)]).first)
        #expect(reading.title == "GPT-6.3 Astra")
        #expect(reading.models.isEmpty)
    }

    @Test func schemaOneMovesGoogleToAntigravity() throws {
        let json = #"{"schemaVersion":1,"trackers":[{"id":"google","name":"Gemini Pro","provider":"google","accent":"mint","connector":"none","dailyBudget":5}]}"#
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8)).sanitized()
        #expect(prefs.trackers.first?.connector == .antigravity)
        #expect(prefs.schemaVersion == 2)

        // A user who later picks Manual keeps it.
        var manual = prefs
        manual.trackers[0].connector = .none
        let reloaded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(manual)).sanitized()
        #expect(reloaded.trackers.first?.connector == LiveConnector.none)
    }

    @Test func countdown() {
        let now = Date(timeIntervalSince1970: 0)
        #expect(Format.countdown(to: now.addingTimeInterval(30), now: now) == "now")
        #expect(Format.countdown(to: now.addingTimeInterval(42 * 60), now: now) == "42m")
        #expect(Format.countdown(to: now.addingTimeInterval(5 * 3_600 + 600), now: now) == "5h 10m")
        #expect(Format.countdown(to: now.addingTimeInterval(6 * 86_400 + 3 * 3_600), now: now) == "6d 3h")
        #expect(Format.countdown(to: now.addingTimeInterval(-10), now: now) == "now")
    }
}

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    private let respond: @Sendable (URLRequest) throws -> (Data, Int)

    init(_ respond: @escaping @Sendable (URLRequest) throws -> (Data, Int)) { self.respond = respond }

    var schemes: [String] { lock.withLock { seen } }

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { seen.append(request.url?.scheme ?? "") }
        let (data, status) = try respond(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

struct FixedLocator: AntigravityLocating {
    let list: [AntigravityEndpoint]
    init(_ list: [AntigravityEndpoint]) { self.list = list }
    func endpoints() -> [AntigravityEndpoint] { list }
}
