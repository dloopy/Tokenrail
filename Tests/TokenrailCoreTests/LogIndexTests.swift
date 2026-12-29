import Foundation
import Testing
@testable import TokenrailCore

/// Builds throwaway CLI log trees and checks the indexer against them.
struct LogFixture {
    let root: URL
    var claude: URL { root.appending(path: "claude") }
    var codex: URL { root.appending(path: "codex") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "tokenrail-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: claude.appending(path: "proj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codex.appending(path: "2026/12/16"), withIntermediateDirectories: true)
    }

    func store(index: URL? = nil) -> LogUsageStore {
        LogUsageStore(roots: [.claudeCode: claude, .codex: codex], indexURL: index)
    }

    func append(_ lines: [String], to url: URL) throws {
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        } else {
            try data.write(to: url)
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    static func claudeLine(id: String, request: String, at stamp: String, model: String = "claude-sonnet-5-5", input: Int = 10, output: Int = 100, read: Int = 1000, write1h: Int = 0, write5m: Int = 50, text: String = "hi") -> String {
        #"{"parentUuid":"x","message":{"model":"\#(model)","id":"\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"\#(text)"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(write1h + write5m),"cache_read_input_tokens":\#(read),"output_tokens":\#(output),"cache_creation":{"ephemeral_1h_input_tokens":\#(write1h),"ephemeral_5m_input_tokens":\#(write5m)}}},"requestId":"\#(request)","type":"assistant","timestamp":"\#(stamp)"}"#
    }

    static func codexContext(_ model: String, at stamp: String) -> String {
        #"{"timestamp":"\#(stamp)","type":"turn_context","payload":{"model":"\#(model)"}}"#
    }

    static func codexTokens(total: Int, input: Int, cached: Int, output: Int, at stamp: String) -> String {
        #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output),"total_tokens":\#(input + output)}}}}"#
    }
}

@Suite("Log parsing")
struct LogParserTests {
    @Test func claudeLineExtractsUsageOnly() throws {
        let line = LogFixture.claudeLine(id: "msg_1", request: "req_1", at: "2026-12-16T10:00:00.000Z", write1h: 7, write5m: 3, text: "secret prompt text")
        let event = try #require(LogLineParser.parseClaudeCode(Data(line.utf8)))
        #expect(event.model == "claude-sonnet-5-5")
        #expect(event.tokens == TokenCounts(input: 10, output: 100, cacheWrite5m: 3, cacheWrite1h: 7, cacheRead: 1000))
        #expect(event.dedupeKey == "msg_1|req_1")
        #expect(!String(describing: event).contains("secret prompt text"))
    }

    @Test func ignoresSyntheticAndUserLines() {
        let synthetic = LogFixture.claudeLine(id: "m", request: "r", at: "2026-12-16T10:00:00Z", model: "<synthetic>")
        #expect(LogLineParser.parseClaudeCode(Data(synthetic.utf8)) == nil)
        let user = #"{"type":"user","message":{"role":"user","content":"\"output_tokens\""},"timestamp":"2026-12-16T10:00:00Z"}"#
        #expect(LogLineParser.parseClaudeCode(Data(user.utf8)) == nil)
        #expect(LogLineParser.parseClaudeCode(Data("{broken".utf8)) == nil)
    }

    @Test func codexCountsOnlyWhenTotalsMove() throws {
        var state = CodexFileState()
        #expect(LogLineParser.parseCodex(Data(LogFixture.codexContext("gpt-6.2-sol", at: "2026-12-16T10:00:00Z").utf8), state: &state) == nil)
        let first = try #require(LogLineParser.parseCodex(Data(LogFixture.codexTokens(total: 1100, input: 1000, cached: 600, output: 100, at: "2026-12-16T10:00:01Z").utf8), state: &state))
        #expect(first.model == "gpt-6.2-sol")
        #expect(first.tokens == TokenCounts(input: 400, output: 100, cacheRead: 600))
        // Same running total re-emitted: ignored.
        #expect(LogLineParser.parseCodex(Data(LogFixture.codexTokens(total: 1100, input: 1000, cached: 600, output: 100, at: "2026-12-16T10:00:02Z").utf8), state: &state) == nil)
    }
}

@Suite("Log index")
struct LogIndexTests {
    let now = ISOTimestamp.parse("2026-12-16T12:00:00Z")!

    var day: DateInterval { DateInterval(start: ISOTimestamp.parse("2026-12-16T00:00:00Z")!, end: now) }

    @Test func deduplicatesStreamedLinesAndIndexesIncrementally() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let file = fx.claude.appending(path: "proj/session.jsonl")
        let line = LogFixture.claudeLine(id: "msg_1", request: "req_1", at: "2026-12-16T10:00:00Z")
        try fx.append([line, line, line], to: file) // one message, streamed three times

        let store = fx.store()
        await store.refresh(now: now)
        var total = await store.buckets(kind: .claudeCode, in: day).reduce(TokenCounts.zero) { $0 + $1.tokens }
        #expect(total.output == 100)

        try fx.append([LogFixture.claudeLine(id: "msg_2", request: "req_2", at: "2026-12-16T11:00:00Z", output: 5)], to: file)
        await store.refresh(now: now)
        total = await store.buckets(kind: .claudeCode, in: day).reduce(TokenCounts.zero) { $0 + $1.tokens }
        #expect(total.output == 105)
    }

    @Test func partialTrailingLineWaitsForItsNewline() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let file = fx.claude.appending(path: "proj/s.jsonl")
        let line = LogFixture.claudeLine(id: "m", request: "r", at: "2026-12-16T10:00:00Z")
        try Data(line.prefix(60).utf8).write(to: file) // CLI mid-write
        let store = fx.store()
        await store.refresh(now: now)
        #expect(await store.buckets(kind: .claudeCode, in: day).isEmpty)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line.dropFirst(60) + "\n").utf8))
        try handle.close()
        await store.refresh(now: now)
        #expect(await store.buckets(kind: .claudeCode, in: day).count == 1)
    }

    @Test func dropsEventsOutsideTheWindow() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try fx.append([
            LogFixture.claudeLine(id: "old", request: "r", at: "2026-10-01T10:00:00Z"),
            LogFixture.claudeLine(id: "new", request: "r", at: "2026-12-16T10:00:00Z"),
        ], to: fx.claude.appending(path: "proj/s.jsonl"))
        let store = fx.store()
        await store.refresh(now: now)
        let all = await store.buckets(kind: .claudeCode, in: DateInterval(start: .distantPast, end: now))
        #expect(all.count == 1)
    }

    @Test func persistsAndResumesFromDisk() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let index = fx.root.appending(path: "index.plist")
        try fx.append([LogFixture.claudeLine(id: "a", request: "r", at: "2026-12-16T10:00:00Z")], to: fx.claude.appending(path: "proj/s.jsonl"))
        await fx.store(index: index).refresh(now: now)

        let attributes = try FileManager.default.attributesOfItem(atPath: index.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // A new store resumes from the cursor: the same line is not counted twice.
        let resumed = fx.store(index: index)
        await resumed.refresh(now: now)
        let total = await resumed.buckets(kind: .claudeCode, in: day).reduce(TokenCounts.zero) { $0 + $1.tokens }
        #expect(total.output == 100)
    }

    @Test func codexFilesAreAggregatedByModel() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try fx.append([
            LogFixture.codexContext("gpt-6.2-sol", at: "2026-12-16T09:00:00Z"),
            LogFixture.codexTokens(total: 300, input: 200, cached: 50, output: 100, at: "2026-12-16T09:00:01Z"),
            LogFixture.codexTokens(total: 300, input: 200, cached: 50, output: 100, at: "2026-12-16T09:00:02Z"),
            LogFixture.codexTokens(total: 700, input: 350, cached: 300, output: 50, at: "2026-12-16T09:05:00Z"),
        ], to: fx.codex.appending(path: "2026/12/16/rollout-a.jsonl"))
        let store = fx.store()
        await store.refresh(now: now)
        let buckets = await store.buckets(kind: .codex, in: day)
        #expect(buckets.count == 1)
        #expect(buckets[0].model == "gpt-6.2-sol")
        #expect(buckets[0].tokens == TokenCounts(input: 200, output: 150, cacheRead: 350))
    }

    @Test func seekSkipsOldHeadOfLargeFiles() throws {
        // 2 MB of old lines followed by recent ones: the seek must land
        // before the first recent line and after most of the old data.
        var lines: [String] = []
        for i in 0..<6_000 { lines.append(LogFixture.claudeLine(id: "o\(i)", request: "r", at: "2026-09-01T10:00:00Z", text: String(repeating: "x", count: 300))) }
        let recentStart = lines.joined(separator: "\n").utf8.count + 1
        for i in 0..<10 { lines.append(LogFixture.claudeLine(id: "n\(i)", request: "r", at: "2026-12-16T10:00:00Z")) }
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        let since = ISOTimestamp.parse("2026-12-01T00:00:00Z")!.timeIntervalSince1970

        let offset = data.withUnsafeBytes { LogUsageStore.Scanner.seekStart(base: $0.baseAddress!, count: $0.count, since: since) }
        #expect(offset <= recentStart)
        #expect(offset > recentStart / 2)
    }

    @Test func liveSourcePricesLogsWithPublishedRates() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try fx.append([
            LogFixture.claudeLine(id: "a", request: "r", at: "2026-12-16T10:00:00Z", model: "claude-opus-5-5", input: 1_000_000, output: 0, read: 0, write5m: 0),
        ], to: fx.claude.appending(path: "proj/s.jsonl"))
        let store = fx.store()
        await store.refresh(now: now)
        var prefs = Preferences()
        prefs.dataMode = .live
        let source = LiveUsageSource(store: store, secrets: EphemeralSecretStore(), limits: .none)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let outcomes = await source.outcomes(for: [prefs.trackers[1]], period: .today, settings: prefs, now: now, calendar: utc)
        guard case .sample(let sample) = outcomes["anthropic"] else { Issue.record("expected sample"); return }
        #expect(abs(sample.costUSD - 4.0) < 1e-9) // Opus 5.5 input: $4 / 1M
        #expect(sample.models.first?.model == "claude-opus-5-5")
        #expect(sample.series.reduce(0, +) > 3.99)
    }

    // MARK: Files that move, change or break

    func output(_ store: LogUsageStore, _ kind: LogKind) async -> Int64 {
        await store.buckets(kind: kind, in: day).reduce(0) { $0 + $1.tokens.output }
    }

    @Test func compressingACodexLogDoesntCountItTwice() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let compressed = try #require(Bundle.module.url(forResource: "codex-rollout.jsonl", withExtension: "zst", subdirectory: "Fixtures"))
        let plain = fx.codex.appending(path: "2026/12/16/rollout-a.jsonl")
        try Data(contentsOf: compressed).withUnsafeBytes { try Zstd.decompress($0) }.write(to: plain)
        let store = fx.store()
        await store.refresh(now: now)
        #expect(await output(store, .codex) == 200)
        try FileManager.default.removeItem(at: plain)
        try FileManager.default.copyItem(at: compressed, to: plain.appendingPathExtension("zst"))
        await store.refresh(now: now)
        #expect(await output(store, .codex) == 200)
    }

    @Test func replacedAndTruncatedLogsAreReadAgainWithoutDoubleCounting() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let file = fx.codex.appending(path: "2026/12/16/rollout-a.jsonl")
        func lines(_ count: Int) -> [String] {
            [LogFixture.codexContext("gpt-6.2-sol", at: "2026-12-16T09:00:00Z")]
                + (1...count).map { LogFixture.codexTokens(total: 300 * $0, input: 200, cached: 50, output: 100, at: "2026-12-16T09:00:0\($0)Z") }
        }
        try fx.append(lines(2), to: file)
        let store = fx.store()
        await store.refresh(now: now)
        try Data((lines(3).joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic) // new inode
        await store.refresh(now: now)
        #expect(await output(store, .codex) == 300)
        try Data((lines(1).joined(separator: "\n") + "\n").utf8).write(to: file) // same inode, shorter
        await store.refresh(now: now)
        #expect(await output(store, .codex) == 300)
    }

    @Test func aStreamedMessageCountsItsFinalOutput() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try fx.append([2, 500, 3].map { LogFixture.claudeLine(id: "m", request: "r", at: "2026-12-16T10:00:00Z", output: $0) }, to: fx.claude.appending(path: "proj/s.jsonl"))
        let store = fx.store()
        await store.refresh(now: now)
        #expect(await output(store, .claudeCode) == 500)
    }

    @Test func aDamagedCompressedLogIsTriedOnce() throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try Data("not zstd at all".utf8).write(to: fx.codex.appending(path: "2026/12/16/rollout-a.jsonl.zst"))
        var state = LogUsageStore.State()
        LogUsageStore.Scanner.scan(roots: [.codex: fx.codex], since: 0, state: &state, progress: nil)
        #expect(state.cursors.values.first?.sourceSize == 15)
    }

    @Test func aLinkedLogFolderIsFollowedButLinksInsideAreNot() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let file = fx.claude.appending(path: "proj/s.jsonl"), outside = fx.root.appending(path: "outside.jsonl")
        try fx.append([LogFixture.claudeLine(id: "a", request: "r", at: "2026-12-16T10:00:00Z")], to: file)
        try fx.append([LogFixture.claudeLine(id: "b", request: "r", at: "2026-12-16T10:00:00Z")], to: outside)
        try FileManager.default.createSymbolicLink(at: fx.claude.appending(path: "proj/link.jsonl"), withDestinationURL: outside)
        let link = fx.root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fx.claude)
        let store = LogUsageStore(roots: [.claudeCode: link], indexURL: nil)
        await store.refresh(now: now)
        #expect(await store.rootExists(.claudeCode))
        #expect(await output(store, .claudeCode) == 100)
    }

    // MARK: Launching

    @Test func theSavedIndexIsReadyBeforeAnyScan() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let index = fx.root.appending(path: "index.plist")
        try fx.append([LogFixture.claudeLine(id: "a", request: "r", at: "2026-12-16T10:00:00Z")], to: fx.claude.appending(path: "proj/s.jsonl"))
        let first = fx.store(index: index)
        await first.load()
        #expect(await !first.hasIndex)
        await first.refresh(now: now)
        #expect(await first.lastActivity(kind: .claudeCode, now: now) == ISOTimestamp.parse("2026-12-16T10:00:00Z"))
        #expect(await first.lastActivity(kind: .codex, now: now) == nil)

        let relaunched = fx.store(index: index)
        await relaunched.load()
        #expect(await relaunched.hasIndex)
        #expect(await output(relaunched, .claudeCode) == 100)
        #expect(await relaunched.lastActivity(kind: .claudeCode, now: now) == now) // not known until a scan

        // An unchanged index isn't written again.
        let written = try FileManager.default.attributesOfItem(atPath: index.path)[.systemFileNumber] as? NSNumber
        await relaunched.refresh(now: now)
        #expect(try FileManager.default.attributesOfItem(atPath: index.path)[.systemFileNumber] as? NSNumber == written)
    }

    @Test func emptyLogFoldersCountAsIndexed() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let store = fx.store()
        await store.refresh(now: now)
        #expect(await store.hasIndex)
    }

    /// Midnight in Kolkata and Kathmandu isn't on a UTC hour.
    @Test(arguments: [("Asia/Kolkata", "2026-12-15T18:15:00Z", "2026-12-15T18:30:00Z"), ("Asia/Kathmandu", "2026-12-15T18:14:59Z", "2026-12-15T18:15:00Z")])
    func daysSplitAtLocalMidnightInEveryZone(zone: String, before: String, after: String) async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try fx.append([
            LogFixture.claudeLine(id: "a", request: "r", at: before, model: "claude-opus-5-5", input: 5_000_000, output: 0, read: 0, write5m: 0),
            LogFixture.claudeLine(id: "b", request: "r", at: after, model: "claude-opus-5-5", input: 1_000_000, output: 0, read: 0, write5m: 0),
        ], to: fx.claude.appending(path: "proj/s.jsonl"))
        let store = fx.store()
        await store.refresh(now: now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        let prefs = Preferences(dataMode: .live)
        let source = LiveUsageSource(store: store, secrets: EphemeralSecretStore(), limits: .none)
        let outcomes = await source.outcomes(for: [prefs.trackers[1]], period: .today, settings: prefs, now: now, calendar: calendar)
        guard case .sample(let sample) = outcomes["anthropic"] else { Issue.record("expected sample"); return }
        #expect(abs(sample.costUSD - 4) < 1e-9)
        #expect(sample.typicalDailyUSD.map { abs($0 - 20) < 1e-9 } == true)
    }
}
