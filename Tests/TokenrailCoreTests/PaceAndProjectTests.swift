import Foundation
import Testing
@testable import TokenrailCore

private let now = ISOTimestamp.parse("2026-12-16T12:00:00Z")!
private let week = 10_080
private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

/// A weekly limit `elapsed` days into its window.
private func weekly(_ used: Double, elapsed: Double, observedAt: Date? = nil, certainty: QuotaUsage.Certainty = .current) -> QuotaUsage {
    QuotaUsage(name: "Weekly limit", used: used, resetsAt: now.addingTimeInterval((7 - elapsed) * 86_400), windowMinutes: week, observedAt: observedAt, certainty: certainty)
}

private func reading(_ quotas: [QuotaUsage], id: String = "anthropic", title: String = "Claude Code", spent: Double = 0) -> TrackerReading {
    TrackerReading(
        id: id, title: title, provider: .anthropic, accent: .coral, spent: spent, budget: 100, tokens: .zero,
        hasTokenCounts: true, series: [], sourceLabel: "", isEstimate: true, state: .ready, quotas: quotas
    )
}

@Suite("Pace")
struct PaceTests {
    @Test func projectsTheAverageRateToTheReset() throws {
        guard case .lasts(let projected) = weekly(0.45, elapsed: 5.25).forecast(now: now) else { Issue.record("expected lasts"); return }
        #expect(abs(projected - 0.6) < 1e-9)
        #expect(weekly(0.45, elapsed: 5.25).paceText(now: now) == "On pace for 60% by reset")
    }

    @Test func findsTheMomentItRunsOut() {
        // 80% in 4 days: the rest goes in one more day, two before the reset.
        let quota = weekly(0.8, elapsed: 4)
        guard case .runsOut(let date) = quota.forecast(now: now) else { Issue.record("expected runsOut"); return }
        #expect(abs(date.timeIntervalSince(now) - 86_400) < 1)
        #expect(quota.paceText(now: now.addingTimeInterval(-1))?.hasSuffix("resets in 3d") == true)
        #expect(quota.isAtRisk(now: now))
        #expect(weekly(0.79, elapsed: 4).paceText(now: now, withReset: false) == "Runs out in 1d 1h")
    }

    @Test func oldReadingsUseTheTimeTheyWereTaken() {
        // 70% after three days, and used since: at that rate the other 30%
        // goes in 1.3 days from now, before the reset in two. Had it stayed at
        // 70% for all five days, it would last.
        let seen = now.addingTimeInterval(-2 * 86_400)
        guard case .runsOut(let date) = weekly(0.7, elapsed: 5, observedAt: seen, certainty: .atLeast).forecast(now: now) else { Issue.record("expected runsOut"); return }
        #expect(abs(date.timeIntervalSince(now) - 0.3 / 0.7 * 3 * 86_400) < 1)
        guard case .lasts = weekly(0.7, elapsed: 5, observedAt: seen).forecast(now: now) else { Issue.record("expected lasts"); return }
    }

    @Test func anIdleLimitIsNeverAboutToRunOut() {
        // Used fast, then left alone: nothing is draining it now.
        let idle = weekly(0.9, elapsed: 6.9, observedAt: now.addingTimeInterval(-5 * 86_400))
        #expect(idle.paceText(now: now)?.hasPrefix("On pace") == true)
        #expect(!idle.isAtRisk(now: now))
    }

    @Test func staysSilentWithoutEnoughToGoOn() {
        #expect(weekly(0.1, elapsed: 0.2).forecast(now: now) == nil) // just opened
        #expect(QuotaUsage(name: "x", used: 0.5, resetsAt: nil, windowMinutes: week).forecast(now: now) == nil)
        #expect(QuotaUsage(name: "x", used: 0.5, resetsAt: now.addingTimeInterval(60)).forecast(now: now) == nil)
        #expect(weekly(1, elapsed: 0.2).forecast(now: now) == .usedUp)
        #expect(weekly(0, elapsed: 3).forecast(now: now) == .lasts(projected: 0))
    }

    @Test func urgencyPrefersWhatStopsYouOverTheHighestNumber() {
        let safe = weekly(0.85, elapsed: 6.9)
        let risky = QuotaUsage(name: "5-hour limit", used: 0.6, resetsAt: now.addingTimeInterval(3 * 3_600), windowMinutes: 300)
        #expect([safe, risky].mostUrgent(now: now)?.name == "5-hour limit")
        let bar = MenuBarSummary.make([reading([safe, risky])], currency: .eur, period: .today, now: now, clock: WallClock(calendar: utc, locale: Locale(identifier: "en_GB")))
        #expect(bar?.text == "60% · out 13:20")
    }

    @Test func menuBarFallsBackToMoney() {
        #expect(MenuBarSummary.make([reading([], spent: 12.5)], currency: .eur, period: .today, now: now)?.text == "€12.50")
        #expect(MenuBarSummary.make([], currency: .eur, period: .today, now: now) == nil)
    }
}

@Suite("Limit alerts")
struct LimitAlertTests {
    @Test func warnsOncePerWindowWhenRunningOut() {
        var alerts = LimitAlerts()
        #expect(alerts.evaluate([reading([weekly(0.8, elapsed: 4)])], now: now).map(\.kind) == [.runningOut])
        #expect(alerts.evaluate([reading([weekly(0.82, elapsed: 4)])], now: now).isEmpty)
        #expect(alerts.evaluate([reading([weekly(0.93, elapsed: 4)])], now: now).map(\.kind) == [.nearlyOut])
        #expect(alerts.evaluate([reading([weekly(1, elapsed: 4)])], now: now).isEmpty)
        #expect(alerts.evaluate([reading([weekly(0.8, elapsed: 4)])], now: now).isEmpty) // an older snapshot
    }

    @Test func staysQuietWhenTheLimitLasts() {
        var alerts = LimitAlerts()
        #expect(alerts.evaluate([reading([weekly(0.92, elapsed: 6.8)])], now: now).isEmpty)
        #expect(alerts.evaluate([reading([weekly(0.3, elapsed: 1)])], now: now).isEmpty) // fast, but early
    }

    @Test func announcesTheResetOfANearlyUsedLimit() {
        var alerts = LimitAlerts()
        _ = alerts.evaluate([reading([weekly(0.95, elapsed: 5)])], now: now)
        let after = now.addingTimeInterval(2 * 86_400 + 60)
        #expect(alerts.evaluate([], now: after).map(\.kind) == [.reset])
        #expect(alerts.evaluate([], now: after).isEmpty)

        var lightUse = LimitAlerts()
        _ = lightUse.evaluate([reading([weekly(0.3, elapsed: 5)])], now: now)
        #expect(lightUse.evaluate([], now: after).isEmpty)

        var asleep = LimitAlerts()
        _ = asleep.evaluate([reading([weekly(0.95, elapsed: 5)])], now: now)
        #expect(asleep.evaluate([], now: after.addingTimeInterval(86_400)).isEmpty)
    }

    /// "You're back to a full allowance" is wrong when another limit still stops you.
    @Test func aResetSaysWhatStillStandsInTheWay() {
        func alerts(weekly used: Double) -> [LimitAlerts.Alert] {
            func session(_ used: Double, resets: Double?) -> QuotaUsage {
                QuotaUsage(name: "5-hour limit", used: used, resetsAt: resets.map(now.addingTimeInterval), windowMinutes: 300)
            }
            let long = weekly(used, elapsed: 5), clock = WallClock(calendar: utc, locale: Locale(identifier: "en_GB"))
            var alerts = LimitAlerts()
            _ = alerts.evaluate([reading([session(0.95, resets: 60), long])], now: now)
            return alerts.evaluate([reading([session(0, resets: nil), long])], now: now.addingTimeInterval(120), clock: clock).filter { $0.kind == .reset }
        }
        #expect(alerts(weekly: 1).isEmpty) // still stopped, so no good news
        #expect(alerts(weekly: 0.95).map(\.body) == ["Your weekly limit is at 95%, resets Friday at 12:00."])
        #expect(alerts(weekly: 0.4).map(\.body) == ["It should start again from zero."])
    }

    @Test func twoCapsOfTheSameLengthAlertOnceEach() throws {
        let time = now.timeIntervalSince1970
        let payload = #"{"rate_limits":{"seven_day":{"used_percentage":95,"resets_at":\#(time + 6 * 86_400)},"spend_limit":{"used_percentage":95,"resets_at":\#(time + 86_400),"period":"weekly"}}}"#
        let quotas = try #require(ClaudeStatusLine.limits(fromPayload: Data(payload.utf8), now: now)).quotas(now: now, lastActivity: nil)
        var alerts = LimitAlerts()
        #expect(alerts.evaluate([reading(quotas)], now: now).count == 2)
        #expect(alerts.evaluate([reading(quotas)], now: now).isEmpty)
    }

    @Test func survivesARelaunch() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "tokenrail-alerts-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var alerts = LimitAlerts()
        _ = alerts.evaluate([reading([weekly(0.8, elapsed: 4)])], now: now)
        alerts.save(to: url)
        var loaded = LimitAlerts.load(from: url)
        #expect(loaded == alerts)
        #expect(loaded.evaluate([reading([weekly(0.8, elapsed: 4)])], now: now).isEmpty)
    }
}

@Suite("Projects")
struct ProjectTests {
    func name(_ cwd: String?, _ folder: String? = nil) -> String? {
        ProjectNaming.name(cwd: cwd, sessionFolder: folder, home: "/Users/me")
    }

    @Test func namesTheFolderTheSessionStartedIn() {
        #expect(name("/Users/me/dev/my-game/scripts/samples", "-Users-me-dev-my-game") == "my-game")
        #expect(name("/Users/me/dev/My app/src", "-Users-me-dev-My-app") == "My app")
        #expect(name("/Users/me/dev/webapp", nil) == "webapp")
        #expect(name("/Users/me/dev/webapp", "-somewhere-else") == "webapp")
        #expect(name("/Users/me/dev/webapp/.claude/worktrees/fix-1/src", "-Users-me-dev-webapp--claude-worktrees-fix-1") == "webapp")
        #expect(name("/Users/me/dev/webapp/.scratch/ninth/art", "-Users-me-dev-webapp--scratch-ninth") == "webapp")
    }

    @Test func labelsBackgroundToolsAndHome() {
        #expect(name("/Users/me/.claude-mem/observer-sessions", "-Users-me--claude-mem-observer-sessions") == "claude-mem (background)")
        #expect(name("/Users/me") == "Home folder")
        #expect(name(nil) == nil)
        #expect(name("relative") == nil)
    }

    @Test func splitsLogSpendByProject() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        func line(_ id: String, cwd: String, input: Int) -> String {
            let base = LogFixture.claudeLine(id: id, request: "r", at: "2026-12-16T10:00:00Z", model: "claude-opus-5-5", input: input, output: 0, read: 0, write5m: 0)
            return #"{"cwd":"\#(cwd)","# + base.dropFirst()
        }
        for folder in ["-dev-alpha", "-dev-beta/session/subagents"] {
            try FileManager.default.createDirectory(at: fx.claude.appending(path: folder), withIntermediateDirectories: true)
        }
        try fx.append([line("a", cwd: "/dev/alpha/src", input: 3_000_000)], to: fx.claude.appending(path: "-dev-alpha/s.jsonl"))
        try fx.append([line("b", cwd: "/dev/beta/x/y", input: 1_000_000)], to: fx.claude.appending(path: "-dev-beta/session/subagents/s.jsonl"))
        try fx.append([
            #"{"timestamp":"2026-12-16T09:00:00Z","type":"turn_context","payload":{"model":"gpt-6.2-sol","cwd":"/dev/beta"}}"#,
            LogFixture.codexTokens(total: 300, input: 200, cached: 50, output: 100, at: "2026-12-16T09:00:01Z"),
        ], to: fx.codex.appending(path: "2026/12/16/rollout-a.jsonl"))

        let index = fx.root.appending(path: "index.plist")
        await fx.store(index: index).refresh(now: now)
        let store = fx.store(index: index) // projects survive the round trip
        await store.refresh(now: now)

        var prefs = Preferences()
        prefs.dataMode = .live
        prefs.currency = CurrencySettings(code: .usd)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let source = LiveUsageSource(store: store, secrets: EphemeralSecretStore(), limits: .none)
        let trackers = Array(prefs.trackers.prefix(2))
        let outcomes = await source.outcomes(for: trackers, period: .today, settings: prefs, now: now, calendar: utc)
        let projects = ReadingBuilder.projects(ReadingBuilder.build(settings: prefs, outcomes: outcomes))
        #expect(projects.map(\.name) == ["alpha", "beta"])
        #expect(abs(projects[0].spent - 12) < 1e-9)
        #expect(projects[1].spent > 4) // Claude and Codex together
        #expect(abs(projects.reduce(0) { $0 + $1.share } - 1) < 1e-9)

        // By quarter of an hour it adds up to the same.
        let buckets = await store.buckets(kind: .claudeCode, in: DateInterval(start: now.addingTimeInterval(-86_400), end: now))
        let slices = LiveUsageSource.activity(buckets, tracker: trackers[1])
        #expect(slices.map(\.project) == ["alpha", "beta"])
        #expect(abs(slices.reduce(0) { $0 + $1.spent } - 16) < 1e-9)
    }

    @Test func newPreferencesDefaultOnForOldFiles() throws {
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(#"{"dataMode":"live"}"#.utf8))
        #expect(prefs.menuBarDetail && prefs.alertStyle == .drop)
    }
}
