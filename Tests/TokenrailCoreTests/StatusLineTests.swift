import Foundation
import Testing
@testable import TokenrailCore

@Suite("Claude status line tap")
struct StatusLineTests {
    static let payload = #"""
    {"model":{"id":"claude-opus-5-5","display_name":"Opus"},"cwd":"/private/secret",
     "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},
                    "seven_day":{"used_percentage":41.2,"resets_at":1738857600},
                    "spend_limit":{"used_percentage":62.8,"resets_at":1740787200,"period":"monthly"}}}
    """#

    @Test func readsTheLimitsAndNothingElse() throws {
        let now = Date(timeIntervalSince1970: 1_738_400_000)
        let limits = try #require(ClaudeStatusLine.limits(fromPayload: Data(Self.payload.utf8), now: now))
        #expect(limits.windows.map(\.windowMinutes) == [300, 10_080, 43_200])
        #expect(limits.windows.map(\.usedPercent) == [23.5, 41.2, 62.8])
        #expect(limits.windows[0].resetsAt == 1_738_425_600)
        #expect(limits.observedAt == now.timeIntervalSince1970)
        let quotas = limits.quotas(now: now)
        #expect(quotas.map(\.label) == ["5-hour limit", "Weekly limit", "Monthly limit"])
        let encoded = String(decoding: try JSONEncoder().encode(limits), as: UTF8.self)
        #expect(!encoded.contains("secret") && !encoded.contains("opus"))
    }

    @Test func noLimitsMeansNil() {
        #expect(ClaudeStatusLine.limits(fromPayload: Data(#"{"model":{"id":"x"}}"#.utf8)) == nil)
        #expect(ClaudeStatusLine.limits(fromPayload: Data(#"{"rate_limits":{}}"#.utf8)) == nil)
        #expect(ClaudeStatusLine.limits(fromPayload: Data("not json".utf8)) == nil)
    }

    @Test func staleSnapshotsAreIgnored() {
        let limits = PlanLimits(observedAt: 0, windows: [], planType: nil)
        #expect(!limits.isFresh(now: Date(timeIntervalSince1970: 8 * 86_400)))
        #expect(limits.isFresh(now: Date(timeIntervalSince1970: 6 * 86_400)))
    }

    @Test func tapWritesAPrivateFileAndKeepsItWithoutLimits() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "tap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "claude-plan-limits.json")

        func feed(_ text: String) throws {
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
            try pipe.fileHandleForWriting.close()
            ClaudeStatusLine.runTap(input: pipe.fileHandleForReading, to: url)
        }
        try feed(Self.payload)
        let saved = try #require(ClaudeStatusLine.load(from: url))
        #expect(saved.windows.count == 3)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)

        try feed(#"{"model":{"id":"x"}}"#) // fresh session: no limits yet
        #expect(ClaudeStatusLine.load(from: url) == saved)
    }

    static let settings = """
    {
      "env": {
        "A": "1"
      },
      "statusLine": {
        "type": "command",
        "command": "i=$(cat); printf '%s' \\"$i\\" | wc -c # trailing comment {",
        "refreshInterval": 30
      },
      "enabledPlugins": {
        "x@y": false
      }
    }

    """

    @Test func installWrapsOnlyTheStatusLineAndUninstallRestoresIt() throws {
        let installed = try StatusLineInstaller.install(settings: Self.settings, tapPath: "/Applications/Tokenrail.app/Contents/MacOS/Tokenrail")
        #expect(StatusLineInstaller.isInstalled(settings: installed))
        #expect(installed.hasPrefix("{\n  \"env\": {\n    \"A\": \"1\"\n  },\n  \"statusLine\": {"))
        #expect(installed.hasSuffix("  \"enabledPlugins\": {\n    \"x@y\": false\n  }\n}\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(installed.utf8)) as? [String: Any])
        let line = try #require(object["statusLine"] as? [String: Any])
        #expect(line["refreshInterval"] as? Int == 30)

        // Installing twice changes nothing.
        #expect(try StatusLineInstaller.install(settings: installed, tapPath: "/x") == installed)

        let restored = try StatusLineInstaller.uninstall(settings: installed)
        #expect(!StatusLineInstaller.isInstalled(settings: restored))
        #expect(StatusLineInstaller.statusLineCommand(in: restored) == StatusLineInstaller.statusLineCommand(in: Self.settings))
        #expect(NSDictionary(dictionary: try JSONSerialization.jsonObject(with: Data(restored.utf8)) as! [String: Any])
            == NSDictionary(dictionary: try JSONSerialization.jsonObject(with: Data(Self.settings.utf8)) as! [String: Any]))
    }

    @Test func installWithoutAStatusLineAddsOneAndUninstallRemovesIt() throws {
        let plain = "{\n  \"theme\": \"dark\"\n}\n"
        let installed = try StatusLineInstaller.install(settings: plain, tapPath: "/T")
        #expect(StatusLineInstaller.isInstalled(settings: installed))
        let restored = try StatusLineInstaller.uninstall(settings: installed)
        #expect(restored == plain)
        #expect(try StatusLineInstaller.install(settings: "{}", tapPath: "/T").contains("statusLine"))
    }

    @Test func refusesUnsafeInput() throws {
        #expect(throws: StatusLineInstaller.Failure.unsafeTapPath) { try StatusLineInstaller.install(settings: "{}", tapPath: "/a'b") }
        #expect(throws: StatusLineInstaller.Failure.unsafeTapPath) { try StatusLineInstaller.install(settings: "{}", tapPath: "relative") }
        #expect(throws: StatusLineInstaller.Failure.unreadableSettings) { try StatusLineInstaller.install(settings: "{ nope", tapPath: "/T") }
        #expect(try StatusLineInstaller.uninstall(settings: Self.settings) == Self.settings) // nothing to undo
    }

    /// Runs the wrapped command in a real shell: the original still prints
    /// its output and the tap receives the same payload.
    @Test func wrappedCommandFeedsBothTheTapAndTheOriginal() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "sl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tap = dir.appending(path: "tap")
        let captured = dir.appending(path: "captured")
        try "#!/bin/sh\ncat > '\(captured.path)'\n".write(to: tap, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tap.path)

        let original = "i=$(cat); printf 'model:%s' \"$(printf '%s' \"$i\" | wc -c | tr -d ' ')\" # lpm-statusline:abc"
        let command = StatusLineInstaller.wrap(original, tapPath: tap.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data("hello".utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0)
        #expect(printed == "model:5")

        // The tap runs in the background; give it a moment.
        var tries = 0
        while (try? String(contentsOf: captured, encoding: .utf8)) != "hello", tries < 50 { usleep(20_000); tries += 1 }
        #expect(try String(contentsOf: captured, encoding: .utf8) == "hello")
    }

    @Test func liveSourceUsesTheTappedLimitsForClaude() async throws {
        let limits = PlanLimits(observedAt: Date().timeIntervalSince1970, windows: [
            .init(usedPercent: 23.5, windowMinutes: 300, resetsAt: Date().timeIntervalSince1970 + 3_600),
            .init(usedPercent: 41.2, windowMinutes: 10_080, resetsAt: Date().timeIntervalSince1970 + 86_400),
        ], planType: nil)
        let fx = try LogFixture()
        defer { fx.cleanup() }
        let source = LiveUsageSource(store: fx.store(), secrets: EphemeralSecretStore(), claudeLimits: { limits })
        var prefs = Preferences()
        prefs.dataMode = .live
        let claude = try #require(prefs.trackers.first { $0.connector == .claudeCodeLogs })
        let outcomes = await source.outcomes(for: [claude], period: .today, settings: prefs, now: Date(), calendar: .current)
        let reading = try #require(ReadingBuilder.build(settings: prefs, outcomes: outcomes).first { $0.id == claude.id })
        #expect(reading.bindingQuota?.name == "Weekly limit")
        #expect(abs(reading.fraction - 0.412) < 1e-9)
    }
}

@Suite("Claude status line formatting")
struct StatusLineFormattingTests {
    @Test func roundTripIsByteIdentical() throws {
        let original = """
        {
          "model": "opus",
          "statusLine": {
            "type": "command",
            "command": "node \\"/x/statusline.js\\" # note",
            "refreshInterval": 30
          },
          "z": [1, 2]
        }

        """
        let installed = try StatusLineInstaller.install(settings: original, tapPath: "/Applications/Tokenrail.app/Contents/MacOS/Tokenrail")
        #expect(installed.contains("\n    \"type\": \"command\",\n    \"command\": "))
        #expect(try StatusLineInstaller.uninstall(settings: installed) == original)
    }
}
