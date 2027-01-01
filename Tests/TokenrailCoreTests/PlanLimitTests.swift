import Foundation
import Testing
@testable import TokenrailCore

private let now = ISOTimestamp.parse("2026-12-16T12:00:00Z")!
private let t = now.timeIntervalSince1970
private let hour = 3_600.0
private let day = 86_400.0

private func window(_ used: Double, reset: Double?, seen: Double = t, minutes: Int = 300, spend: Bool = false) -> PlanLimits.Window {
    PlanLimits.Window(usedPercent: used, windowMinutes: minutes, resetsAt: reset, observedAt: seen, isSpend: spend)
}

private func limits(_ windows: PlanLimits.Window...) -> PlanLimits { PlanLimits(windows: windows) }

private func only(_ limits: PlanLimits, activity: Double?) throws -> QuotaUsage {
    try #require(limits.quotas(now: now, lastActivity: activity.map { Date(timeIntervalSince1970: $0) }).first)
}

/// The bug behind these: a snapshot from two days ago was shown as "0%" after
/// a relaunch, while the plan was really at 75%.
@Suite("What an old limit reading can still claim")
struct LimitCertaintyTests {
    @Test func aFinishedWindowIsUnknownOnceTheToolWasUsedAgain() throws {
        let old = limits(window(2, reset: t - 2 * hour, seen: t - 5 * hour))
        let quota = try only(old, activity: t - 60)
        #expect(quota.certainty == .unknown)
        #expect(quota.percentText == "—")
        #expect(quota.resetsAt == nil)
    }

    /// This Mac was idle, but the plan may have been used somewhere else.
    @Test func aFinishedWindowIsOnlyAssumedEmptyUntilItsRead() throws {
        let old = limits(window(80, reset: t - 2 * hour, seen: t - 5 * hour))
        for activity in [nil, t - 4 * hour] {
            let quota = try only(old, activity: activity)
            #expect(quota.certainty == .assumed && quota.used == 0 && quota.percentText == "~0%")
            #expect(quota.statusText(now: now) == "Should have reset, last read 5h ago")
            #expect(LimitAlerts.due(quota, now: now) == nil)
        }
        let read = try only(limits(window(0, reset: t + 3 * hour, seen: t - 60)), activity: nil)
        #expect(read.certainty == .current && read.percentText == "0%")
    }

    @Test func useSinceTheReadingMakesItAMinimum() throws {
        let weekly = limits(window(44, reset: t + 3 * day, seen: t - 2 * hour, minutes: 10_080))
        let behind = try only(weekly, activity: t - 60)
        #expect(behind.certainty == .atLeast && behind.percentText == "44%+")
        #expect(try only(weekly, activity: t - 2 * hour + 60).certainty == .current) // measured right after use
        #expect(try only(weekly, activity: nil).certainty == .current)
    }

    @Test func aMinimumOfZeroSaysNothing() throws {
        let weekly = limits(window(0, reset: t + 3 * day, seen: t - 2 * day, minutes: 10_080))
        #expect(try only(weekly, activity: t - 60).certainty == .unknown)
    }

    @Test func aWindowWithoutAResetEndsAfterItsOwnLength() throws {
        let idle = limits(window(30, reset: nil, seen: t - 6 * hour))
        #expect(try only(idle, activity: t - 7 * hour).used == 0)
        #expect(try only(idle, activity: t - 60).certainty == .unknown)
    }

    @Test func veryOldAndFutureReadingsAreDropped() {
        #expect(limits(window(5, reset: nil, seen: t - 8 * day, minutes: 10_080)).quotas(now: now, lastActivity: nil).isEmpty)
        #expect(limits(window(5, reset: nil, seen: t + hour)).quotas(now: now, lastActivity: nil).isEmpty)
    }

    @Test func implausibleResetsAreDropped() throws {
        for reset in [1e300, .infinity, .nan, -5, 0, t + 30 * day] {
            #expect(limits(window(100, reset: reset)).windows[0].resetsAt == nil, "\(reset)")
        }
        #expect(limits(window(100, reset: t + hour)).windows[0].resetsAt == t + hour)
        let json = #"{"windows":[{"usedPercent":400,"windowMinutes":300,"resetsAt":1e300}],"observedAt":\#(t)}"#
        let decoded = try JSONDecoder().decode(PlanLimits.self, from: Data(json.utf8))
        #expect(decoded.windows == [window(100, reset: nil)]) // also reads files written by 1.1
    }

    @Test func unknownLimitsDriveNothing() {
        let unknown = QuotaUsage(name: "5-hour limit", used: 0, resetsAt: nil, windowMinutes: 300, certainty: .unknown)
        let known = QuotaUsage(name: "Weekly limit", used: 0.44, resetsAt: now.addingTimeInterval(2 * day), windowMinutes: 10_080, certainty: .atLeast)
        #expect([unknown].mostUrgent(now: now) == nil)
        #expect([unknown, known].mostUrgent(now: now)?.name == "Weekly limit")

        var reading = TrackerReading(
            id: "anthropic", title: "Claude Code", provider: .anthropic, accent: .coral, spent: 12.5, budget: 50, tokens: .zero,
            hasTokenCounts: true, series: [], sourceLabel: "", isEstimate: true, state: .ready, quotas: [unknown]
        )
        // The ring keeps its meaning: an unread limit is never swapped for money.
        #expect(reading.bindingQuota == nil && reading.isQuota && reading.fraction == 0)
        let bar = MenuBarSummary.make([reading], currency: .eur, period: .today, now: now)
        #expect(bar?.text == "—" && bar?.fraction == 0)
        #expect(bar?.detail == "Claude Code: no reading of your limits since you last used it")
        #expect(!reading.isOverBudget)
        var alerts = LimitAlerts()
        #expect(alerts.evaluate([reading], now: now).isEmpty)

        reading.quotas = [unknown, known]
        #expect(reading.bindingQuota == known)
        #expect(MenuBarSummary.make([reading], currency: .eur, period: .today, now: now)?.text == "44%+")
    }

    @Test func aMinimumNeverPromisesToLast() {
        func quota(_ used: Double, _ certainty: QuotaUsage.Certainty) -> QuotaUsage {
            QuotaUsage(name: "Weekly limit", used: used, resetsAt: now.addingTimeInterval(2 * day), windowMinutes: 10_080, observedAt: now.addingTimeInterval(-hour), certainty: certainty)
        }
        guard case .lasts = quota(0.3, .current).forecast(now: now) else { Issue.record("expected lasts"); return }
        #expect(quota(0.3, .atLeast).forecast(now: now) == nil)
        guard case .runsOut = quota(0.9, .atLeast).forecast(now: now) else { Issue.record("expected runsOut"); return }
        #expect(quota(1, .atLeast).forecast(now: now) == .usedUp)
        #expect(LimitAlerts.due(quota(0.92, .unknown), now: now) == nil)
    }
}

@Suite("Merging limit readings")
struct LimitMergeTests {
    private func merged(_ a: PlanLimits.Window, _ b: PlanLimits.Window) -> PlanLimits.Window {
        let one = limits(a).merging(limits(b)), other = limits(b).merging(limits(a))
        #expect(one == other) // order never matters
        return one.windows[0]
    }

    @Test func theNewestReadingOfAWindowWins() {
        let early = window(20, reset: t + hour, seen: t - 600), late = window(25, reset: t + hour + 2, seen: t)
        #expect(merged(early, late) == late)
    }

    @Test func anIdleSessionCantLowerAWindow() {
        let real = window(85, reset: t + hour, seen: t - 2 * hour), idle = window(20, reset: t + hour, seen: t)
        #expect(merged(real, idle) == real)
    }

    @Test func aFinishedWindowNeverReplacesTheCurrentOne() {
        let current = window(10, reset: t + 4 * hour, seen: t - 600), finished = window(95, reset: t - hour, seen: t)
        #expect(merged(current, finished) == current)
        let next = window(1, reset: t + 5 * hour, seen: t), previous = window(95, reset: t - 60, seen: t - hour)
        #expect(merged(previous, next) == next)
    }

    @Test func anotherAccountsOpenWindowReplacesTheOldOne() {
        let old = window(60, reset: t + 5 * day, seen: t - day, minutes: 10_080)
        let switched = window(10, reset: t + 2 * day, seen: t, minutes: 10_080)
        #expect(merged(old, switched) == switched)
    }

    @Test func windowsAreKeptApart() {
        let weekly = window(50, reset: t + day, minutes: 10_080), spend = window(95, reset: t + day, minutes: 10_080, spend: true)
        let both = limits(weekly).merging(limits(spend))
        #expect(Set(both.quotas(now: now, lastActivity: nil).map(\.name)) == ["Weekly limit", "Weekly spend limit"])
    }

    @Test func aPolledDropIsReal() {
        // Providers do hand allowance back mid-window. Only a source that asks
        // the server can tell that apart from an idle session.
        let pushed = limits(window(55, reset: t + hour, seen: t - 600))
        #expect(pushed.correctedBy(polled: limits(window(31, reset: t + hour, seen: t))).windows[0].usedPercent == 31)
        #expect(pushed.correctedBy(polled: limits(window(50, reset: t + hour, seen: t - 900))).windows[0].usedPercent == 55)
        let idle = limits(window(20, reset: t + hour, seen: t))
        #expect(idle.correctedBy(polled: limits(window(71, reset: t + hour, seen: t - 600))).windows[0].usedPercent == 71)
    }

    /// Every open session refreshes its status line, idle ones included.
    @Test func theTapKeepsTheHighestAndIgnoresRepeats() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "tr-tap-\(UUID().uuidString)/l.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        func feed(_ used: Double, reset: Double, at time: Double) {
            let payload = #"{"rate_limits":{"five_hour":{"used_percentage":\#(used),"resets_at":\#(reset)}}}"#
            ClaudeStatusLine.record(payload: Data(payload.utf8), to: url, now: Date(timeIntervalSince1970: time))
        }
        feed(85, reset: t + hour, at: t)
        feed(20, reset: t + hour, at: t + 30) // idle since this morning
        feed(85, reset: t + hour, at: t + 60) // same reply, shown again
        let kept = try #require(ClaudeStatusLine.load(from: url)?.windows.first)
        #expect(kept == window(85, reset: t + hour, seen: t))
        feed(86, reset: t + hour, at: t + 90)
        #expect(ClaudeStatusLine.load(from: url)?.windows.first == window(86, reset: t + hour, seen: t + 90))
    }
}

@Suite("Limits recorded by Orca")
struct OrcaReadingsTests {
    private func write(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "orca-\(UUID().uuidString).json")
        try Data(text.utf8).write(to: url)
        return url
    }

    private let sample = #"""
    {"version":1,"series":{
      "local|claude|default|session":{"windowMinutes":300,"points":[[\#(Int(t - 900)),71,\#(Int(t + 3600))],[\#(Int(t - 300)),75,\#(Int(t + 3600))]]},
      "local|claude|default|weekly":{"windowMinutes":10080,"points":[[\#(Int(t - 900)),44,\#(Int(t + 86400))]]},
      "local|claude|default|fableWeekly":{"windowMinutes":10080,"points":[[\#(Int(t - 900)),3,null]]},
      "local|codex|default|session":{"windowMinutes":300,"points":[[\#(Int(t - 60)),2,null]]},
      "ssh|claude|default|session":{"windowMinutes":300,"points":[[\#(Int(t)),99,null]]}}}
    """#

    @Test func readsTheLatestPointOfEachWindow() throws {
        let url = try write(sample)
        defer { try? FileManager.default.removeItem(at: url) }
        let claude = try #require(OrcaReadings.limits(for: .claudeCode, from: url))
        // Orca only adds a point when a number changes, so the weekly level was
        // confirmed by the later session point too.
        #expect(claude.windows == [
            window(75, reset: t + 3_600, seen: t - 300), window(44, reset: t + 86_400, seen: t - 300, minutes: 10_080),
        ])
        #expect(OrcaReadings.limits(for: .codex, from: url)?.windows == [window(2, reset: nil, seen: t - 60)])
    }

    @Test func ignoresAnythingUnexpected() throws {
        for text in [
            "", "[]", "{}", #"{"version":2,"series":{}}"#, sample.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
            #"{"version":1,"series":{"local|claude|default|session":{"windowMinutes":300,"points":[["x",1,2],[1],[]]}}}"#,
            #"{"version":1,"series":{"local|claude|default|session":{"windowMinutes":7,"points":[[1,1,2]]}}}"#,
            #"{"version":1,"series":{"local|claude|default|session":{"windowMinutes":300,"points":[[\#(t),400,null]]}}}"#,
            sample + String(repeating: " ", count: 2 << 20),
        ] {
            let url = try write(text)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(OrcaReadings.limits(for: .claudeCode, from: url) == nil, "\(text.prefix(80))")
        }
        #expect(OrcaReadings.limits(for: .claudeCode, from: URL(fileURLWithPath: "/nonexistent/x.json")) == nil)
    }

    @Test func refusesLinks() throws {
        let url = try write(sample), link = url.appendingPathExtension("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        defer { for file in [url, link] { try? FileManager.default.removeItem(at: file) } }
        #expect(OrcaReadings.limits(for: .claudeCode, from: link) == nil)
    }

    /// The reported bug, end to end: an old tap file, use since, and a
    /// relaunch. The ring must follow the fresh reading, never the old "0%".
    @Test func aRelaunchShowsTheFreshReading() async throws {
        let fx = try LogFixture()
        defer { fx.cleanup() }
        try fx.append([LogFixture.claudeLine(id: "a", request: "r", at: "2026-12-16T11:59:00Z")], to: fx.claude.appending(path: "proj/s.jsonl"))
        let oldTap = limits(window(2, reset: t - 2 * day + 4 * hour, seen: t - 2 * day), window(0, reset: t + 4 * day, seen: t - 2 * day, minutes: 10_080))
        let orca = limits(window(75, reset: t + hour, seen: t - 300), window(44, reset: t + 4 * day, seen: t - 300, minutes: 10_080))
        var prefs = Preferences()
        prefs.dataMode = .live

        func reading(_ store: LogUsageStore, orca: PlanLimits?) async throws -> TrackerReading {
            let source = LiveUsageSource(store: store, secrets: EphemeralSecretStore(), limits: LimitSources(claudeTap: { oldTap }, polled: { _ in orca }))
            let outcomes = await source.outcomes(for: [prefs.trackers[1]], period: .today, settings: prefs, now: now, calendar: .current)
            return try #require(ReadingBuilder.build(settings: prefs, outcomes: outcomes).first { $0.id == "anthropic" })
        }

        let index = fx.root.appending(path: "index.plist")
        await fx.store(index: index).refresh(now: now)

        let relaunched = fx.store(index: index)
        await relaunched.load()
        // Before the logs are re-read we can't know what ran while we were
        // closed, so the old tap file alone proves nothing.
        #expect(try await reading(relaunched, orca: nil).quotas.allSatisfy { $0.certainty == .unknown })
        await relaunched.refresh(now: now)
        #expect(try await reading(relaunched, orca: nil).quotas.allSatisfy { $0.certainty == .unknown })
        #expect(MenuBarSummary.make([try await reading(relaunched, orca: nil)], currency: .eur, period: .today, now: now)?.text.contains("%") == false)

        let fresh = try await reading(relaunched, orca: orca)
        #expect(fresh.quotas.map(\.percentText).sorted() == ["44%", "75%"])
        #expect(fresh.bindingQuota?.percentText == "75%")
    }
}
