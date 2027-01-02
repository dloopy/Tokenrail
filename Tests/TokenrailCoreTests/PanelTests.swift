import Foundation
import Testing
@testable import TokenrailCore

/// Friday 1 January 2027, 20:50 in Madrid.
private let now = ISOTimestamp.parse("2027-01-01T19:50:00Z")!
private let hour = 3_600.0
private let madrid: WallClock = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
    return WallClock(calendar: calendar, locale: Locale(identifier: "en_GB"))
}()

/// A 5-hour limit that resets in `hours`.
private func session(_ used: Double, resetsIn hours: Double? = 5.0 / 3, seen: Double = 0, certainty: QuotaUsage.Certainty = .current) -> QuotaUsage {
    QuotaUsage(
        name: "5-hour limit", used: used, resetsAt: hours.map { now.addingTimeInterval($0 * hour) }, windowMinutes: 300,
        observedAt: now.addingTimeInterval(-seen * hour), certainty: certainty
    )
}

/// A weekly limit that resets on Sunday at 07:00.
private func weekly(_ used: Double, certainty: QuotaUsage.Certainty = .current) -> QuotaUsage {
    QuotaUsage(name: "Weekly limit", used: used, resetsAt: ISOTimestamp.parse("2027-01-03T06:00:00Z")!, windowMinutes: 10_080, observedAt: now, certainty: certainty)
}

private func reading(
    _ title: String, _ quotas: [QuotaUsage], spent: Double = 0, budget: Double = 10, state: TrackerReading.State = .ready
) -> TrackerReading {
    TrackerReading(
        id: title, title: title, provider: .anthropic, accent: .coral, spent: spent, budget: budget, tokens: .zero,
        hasTokenCounts: true, series: [], sourceLabel: "", isEstimate: true, state: state, quotas: quotas
    )
}

private func headline(_ readings: TrackerReading...) -> Headline {
    Headline.make(readings, currency: .eur, period: .today, now: now, clock: madrid)
}

@Suite("Clock times")
struct ClockTests {
    @Test func namesTheDayOnlyWhenItHelps() {
        func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * hour) }
        #expect(madrid.time(at(1), now: now) == "21:50")
        #expect(madrid.time(at(5), now: now) == "01:50") // past midnight, still tonight
        #expect(madrid.time(at(34), now: now) == "Sunday 06:50")
        #expect(madrid.time(at(24 * 9), now: now) == "10 Jan")
        #expect(madrid.brief(at(1), now: now) == "21:50")
        #expect(madrid.brief(at(34), now: now) == "Sun 06:50")
        #expect(madrid.brief(at(24 * 9), now: now) == "10 Jan")
        #expect(madrid.short(at(5), now: now) == "01:50")
        #expect(madrid.short(at(34), now: now) == "Sun")
        #expect(madrid.moment(at(1), now: now) == "at 21:50")
        #expect(madrid.moment(at(34), now: now) == "Sunday at 06:50")
    }

    @Test func followsTheRegion() {
        let us = WallClock(calendar: madrid.calendar, locale: Locale(identifier: "en_US"))
        #expect(us.time(now, now: now).replacingOccurrences(of: "\u{202F}", with: " ") == "8:50 PM")
    }

    /// The Mac's calendar may have 13 months, or count years from elsewhere.
    @Test(arguments: [Calendar.Identifier.hebrew, .islamicUmmAlQura, .ethiopicAmeteMihret, .buddhist, .japanese, .persian])
    func datesStayGregorian(_ identifier: Calendar.Identifier) {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = madrid.calendar.timeZone
        let clock = WallClock(calendar: calendar, locale: madrid.locale)
        for days in stride(from: 9.0, to: 380, by: 7) {
            let date = now.addingTimeInterval(days * 24 * hour)
            #expect(clock.time(date, now: now) == madrid.time(date, now: now))
        }
    }

    @Test func theMenuBarUsesShortTimes() {
        let bar = MenuBarSummary.make([reading("Claude Code", [session(0.8)])], currency: .eur, period: .today, now: now, clock: madrid)
        #expect(bar?.text == "80% · out 21:40")
    }
}

@Suite("Headline")
struct HeadlineTests {
    @Test func usedUp() {
        let line = headline(reading("Claude Code", [session(1), weekly(0.4)]), reading("Codex", [session(0.1), weekly(0.3)]))
        #expect(line.text == "Claude Code is used up until 22:30.")
        #expect(line.detail == "That’s your 5-hour limit. Codex has room.")
        #expect(line.isWarning && line.sourceID == "Claude Code")
    }

    @Test func runningOut() {
        let line = headline(reading("Claude Code", [session(0.8), weekly(0.4)]), reading("Codex", [session(0.1), weekly(0.3)]))
        #expect(line.text == "Claude Code runs out around 21:40.")
        #expect(line.detail == "At this pace, that’s 50m before your 5-hour limit resets. Codex has room.")
        #expect(line.isWarning)
    }

    @Test func onlySourcesWithRoomAreRecommended() {
        let claude = reading("Claude Code", [session(0.8)])
        for other in [
            reading("Codex", [session(0.1), weekly(0.85)]), reading("Codex", [session(0.1), weekly(0, certainty: .unknown)]),
            reading("Codex", [session(0.1)], state: .failed("offline")), reading("Codex", [], spent: 3),
        ] {
            #expect(headline(claude, other).detail == "At this pace, that’s 50m before your 5-hour limit resets.")
        }
        #expect(headline(claude, reading("Codex", [session(0)]), reading("Antigravity", [session(0.2)])).detail.hasSuffix("Codex and Antigravity have room."))
    }

    @Test func noReading() {
        let line = headline(reading("Claude Code", [session(0, resetsIn: nil, certainty: .unknown), weekly(0, certainty: .unknown)]))
        #expect(line.text == "No current reading from Claude Code.")
        #expect(line.detail == "You’ve used it since the last one. The level comes back when it reports again.")
        #expect(!line.isWarning)
    }

    @Test func justReset() {
        var fresh = session(0, resetsIn: nil, seen: 2, certainty: .assumed)
        fresh.endedAt = now.addingTimeInterval(-600)
        let line = headline(reading("Claude Code", [fresh, weekly(0.74)]))
        #expect(line.text == "Claude Code should be fresh again.")
        #expect(line.detail == "Its 5-hour limit was due to reset at 20:40. The next reading will confirm it.")
        // Not news for long, or an unused tool would say it forever.
        fresh.endedAt = now.addingTimeInterval(-3 * hour)
        #expect(headline(reading("Claude Code", [fresh, weekly(0.74)])).text == "Nothing runs out before it resets.")
    }

    /// 97% of a week that ends in 4 hours: it lasts, just.
    private var nearlyFull: QuotaUsage {
        QuotaUsage(name: "Weekly limit", used: 0.97, resetsAt: now.addingTimeInterval(4 * hour), windowMinutes: 10_080, observedAt: now)
    }

    @Test func aNearlyFullLimitIsNeverHidden() {
        var fresh = session(0, resetsIn: nil, seen: 2, certainty: .assumed)
        fresh.endedAt = now.addingTimeInterval(-600)
        let reset = headline(reading("Claude", [fresh, nearlyFull]))
        #expect(!reset.text.contains("fresh") && reset.detail.contains("Claude’s weekly limit: 97%"))
        let minimum = headline(reading("Claude", [nearlyFull]), reading("Codex", [weekly(0.05, certainty: .atLeast)]))
        #expect(minimum.text == "Nothing known runs out before it resets." && minimum.sourceID == "Claude")
        #expect(minimum.detail == "The tightest is Claude’s weekly limit: 97% used, resets at 00:50. Codex is at 5% or more.")
    }

    @Test func anAssumedResetIsNotAReading() {
        let old = session(0, resetsIn: nil, seen: 30, certainty: .assumed), claude = reading("Claude", [old])
        #expect(headline(claude).text == "Claude should have room.")
        #expect(headline(claude).detail == "Its 5-hour limit should have reset. The next reading will confirm it.")
        #expect(headline(claude, reading("Codex", [old])).text == "Claude and Codex should have room.")
        #expect(headline(reading("Claude", [old, weekly(0, certainty: .unknown)])).text == "No current reading from Claude.")
        #expect(headline(reading("Codex", [session(0.8)]), claude).detail.hasSuffix("resets. Claude should have room."))
    }

    @Test func roomIsOnlyClaimedWhereItWasRead() {
        let early = session(0.05, resetsIn: 4.9)
        let line = headline(reading("Codex", [early]), reading("Claude", [weekly(0, certainty: .unknown)]))
        #expect(line.text == "Codex has room for now." && line.detail.hasSuffix("No current reading from Claude."))
        let partly = headline(reading("Claude", [early, weekly(0, certainty: .unknown)]))
        #expect(partly.text == "Claude is at 5%." && partly.detail.hasSuffix("No current reading of Claude’s weekly limit."))
    }

    @Test func aLimitWithoutAWindowSaysItsLevel() {
        let line = headline(reading("Antigravity", [QuotaUsage(name: "Gemini 4 Hydrogen", used: 0.99, resetsAt: now.addingTimeInterval(hour))]))
        #expect(line.text == "Antigravity is at 99%." && line.detail == "That’s its Gemini 4 Hydrogen, resets at 21:50.")
    }

    @Test func aGapOfSecondsIsJustBefore() {
        // 2 hours left, and at this pace 30 seconds too few.
        let left = 2 * hour, elapsed = 3 * hour
        let used = elapsed / (elapsed + left - 30)
        #expect(headline(reading("Claude", [session(used, resetsIn: 2)])).detail == "At this pace, that’s just before your 5-hour limit resets.")
    }

    @Test func everythingLasts() {
        let line = headline(reading("Claude Code", [session(0.28), weekly(0.74)]), reading("Codex", [weekly(0.3)]))
        #expect(line.text == "Nothing runs out before it resets.")
        #expect(line.detail == "The tightest is Claude Code’s weekly limit: 74% used, resets Sunday at 07:00.")
        #expect(line.sourceID == "Claude Code")
    }

    @Test func anUnknownLimitIsNeverCalledFine() {
        let line = headline(reading("Claude Code", [session(0.28), weekly(0.74)]), reading("Codex", [weekly(0, certainty: .unknown)]))
        #expect(line.text == "Nothing known runs out before it resets.")
        #expect(line.detail.hasSuffix("No current reading from Codex."))
    }

    @Test func aToolWithoutLimitsIsNeverCalledFine() {
        let codex = reading("Codex", [weekly(0.3)])
        for other in [reading("Claude", []), reading("Claude", [], state: .failed("No logs"))] {
            let line = headline(codex, other)
            #expect(line.text == "Nothing known runs out before it resets.")
            #expect(line.detail.hasSuffix("No current reading from Claude."))
        }
    }

    @Test func aMinimumIsSaidAsOne() {
        let line = headline(reading("Claude Code", [session(0.28), weekly(0.44, certainty: .atLeast)]))
        #expect(line.text == "Claude Code is at 44% or more.")
        #expect(line.detail == "Its weekly limit was last read just now, and you’ve used it since.")
    }

    @Test func tooEarlyForAForecast() {
        #expect(headline(reading("Claude Code", [session(0.05, resetsIn: 4.9)])).text == "You have room for now.")
        #expect(headline(reading("Claude Code", [session(0.85, resetsIn: 4.9)])).text == "It’s too early to tell how long this lasts.")
    }

    @Test func moneyWithoutLimits() {
        var typical = reading("Claude Code", [], spent: 6.1, budget: 12.2)
        typical.budgetBasis = .typicalDay
        #expect(headline(typical).text == "€6.10 spent today.")
        #expect(headline(typical).detail == "That’s 50% of a typical day.")
        #expect(headline(reading("Claude Code", [], spent: 6.1, budget: 12.2)).detail == "That’s 50% of your budget.")
        let month = Headline.make([typical], currency: .eur, period: .last30Days, now: now, clock: madrid)
        #expect(month.text == "€6.10 spent in the last 30 days.")
        #expect(headline(typical, reading("Codex", [], state: .failed("offline"))).detail == "That’s 50% of a typical day. No current reading from Codex.")
    }

    @Test func aLoadingOrFailedSourceDoesntHideARisk() {
        let broken = reading("Codex", [], state: .failed("offline")), slow = reading("Gemini", [], state: .loading(progress: 0.4))
        #expect(headline(broken, slow, reading("Claude Code", [session(0.8)])).text == "Claude Code runs out around 21:40.")
        #expect(headline(slow).text == "Reading your usage…")
        #expect(headline(broken).text == "No numbers right now.")
        #expect(headline(broken).detail == "Codex: offline")
    }
}

@Suite("The warning line and the ring")
struct WarningTests {
    @Test func saysTheSameAsThePanel() {
        var alerts = LimitAlerts()
        let risk = reading("Claude", [session(0.78)])
        let due = alerts.evaluate([risk], now: now, clock: madrid)
        #expect(due.map(\.line) == [headline(risk).text])
        #expect(alerts.evaluate([risk], now: now, clock: madrid).isEmpty) // once
    }

    @Test func theSecondWarningSaysHowFarItGot() {
        var alerts = LimitAlerts()
        _ = alerts.evaluate([reading("Claude", [session(0.78)])], now: now, clock: madrid)
        let due = alerts.evaluate([reading("Claude", [session(0.9)])], now: now, clock: madrid)
        #expect(due.map(\.line) == ["Claude is at 90% and runs out around 21:12."])
        #expect(due.map(\.body) == ["Runs out around 21:12, resets at 22:30."])
    }

    /// A warning nobody saw waits, and then says what's true by then.
    @Test func aHeldWarningIsBroughtUpToDate() throws {
        var alerts = LimitAlerts()
        let first = try #require(alerts.evaluate([reading("Claude", [session(0.78)])], now: now, clock: madrid).first)
        #expect(LimitAlerts.updated(first, [reading("Claude", [session(0.8)])], now: now, clock: madrid)?.line == "Claude runs out around 21:40.")
        #expect(LimitAlerts.updated(first, [reading("Claude", [session(0.1)])], now: now, clock: madrid) == nil)
        #expect(LimitAlerts.updated(first, [], now: now, clock: madrid) == nil)
    }

    @Test func aWarningNamesWhoHasRoom() {
        func second(_ others: TrackerReading...) -> LimitAlerts.Alternative? {
            var alerts = LimitAlerts()
            return alerts.evaluate([reading("Claude", [session(0.78)])] + others, now: now, clock: madrid).first?.alternative
        }
        let codex = reading("Codex", [session(0.1), weekly(0.3)])
        #expect(second(codex) == LimitAlerts.Alternative(sourceID: "Codex", text: "Codex has room · 30% used"))
        // The one with the most room, going by its tightest limit.
        #expect(second(codex, reading("Antigravity", [session(0.2)]))?.sourceID == "Antigravity")
        // Read beats assumed, and a guess never comes with a number.
        let assumed = reading("Gemini", [session(0, resetsIn: nil, certainty: .assumed)])
        #expect(second(codex, assumed)?.sourceID == "Codex")
        #expect(second(assumed)?.text == "Gemini should have room")
        #expect(second(reading("Codex", [session(0.1), weekly(0, certainty: .unknown)])) == nil)
        #expect(second(reading("Codex", [session(0.79)])) == nil && second() == nil)
    }

    @Test func thePanelKnowsWhichWarningItShows() {
        let line = headline(reading("Claude", [session(0.8), weekly(0.4)]))
        #expect(line.limit == "5-hour limit" && line.sourceID == "Claude")
    }

    @Test func limitsKeepTheirPlace() {
        func model(_ name: String, _ used: Double) -> QuotaUsage { QuotaUsage(name: name, used: used, resetsAt: now.addingTimeInterval(hour)) }
        let models = reading("Antigravity", [model("A", 0), model("B", 0.2), model("C", 0), model("D", 0.1), model("E", 1)])
        #expect(models.orderedLimits.map(\.name) == ["E", "B", "D", "A", "C"])
        // The shortest window first, however full.
        #expect(reading("Claude", [weekly(0.9), session(0.1)]).orderedLimits.map(\.name) == ["5-hour limit", "Weekly limit"])
    }

    @Test func modelNamesKeepTheirCapitals() {
        let quota = QuotaUsage(name: "Gemini 4 Hydrogen", used: 0.95, resetsAt: now.addingTimeInterval(48 * hour))
        var alerts = LimitAlerts()
        let due = alerts.evaluate([reading("Antigravity", [quota])], now: now, clock: madrid)
        #expect(due.map(\.line) == ["Antigravity is at 95% of its Gemini 4 Hydrogen."])
        #expect(headline(reading("Antigravity", [quota])).detail.hasPrefix("That’s its Gemini 4 Hydrogen, "))
    }

    @Test func onlyAMeasuredLevelFillsTheRing() {
        func isMeasured(_ certainty: QuotaUsage.Certainty) -> Bool? {
            MenuBarSummary.make([reading("Claude", [session(0.3, certainty: certainty)])], currency: .eur, period: .today, now: now, clock: madrid)?.isMeasured
        }
        #expect(isMeasured(.current) == true && isMeasured(.atLeast) == true)
        #expect(isMeasured(.assumed) == false && isMeasured(.unknown) == false)
    }

    @Test func voiceOverNeverHearsAGuessAsALevel() {
        let spoken = reading("Claude", [session(0, certainty: .unknown), weekly(0.44, certainty: .atLeast)]).spokenSummary(currency: .eur)
        #expect(spoken.hasPrefix("Claude, 5-hour limit unknown, Weekly limit at least 44% used"))
    }
}

@Suite("Limit trail and chart")
struct LimitChartTests {
    private func trail(_ steps: [(hoursAgo: Double, used: Double)], wobble: Double = 0) -> LimitTrail {
        var trail = LimitTrail()
        for (n, step) in steps.enumerated() {
            let at = now.addingTimeInterval(-step.hoursAgo * hour)
            var quota = session(step.used)
            quota.observedAt = at
            quota.resetsAt = quota.resetsAt?.addingTimeInterval(n.isMultiple(of: 2) ? 0 : wobble)
            trail.record([reading("Claude Code", [quota])], now: at)
        }
        return trail
    }

    @Test func keepsOneWindowThroughWobblingResetTimes() {
        let points = trail([(3, 0.1), (2, 0.4), (1, 0.4), (0.5, 0.4), (0, 0.72)], wobble: 40).points(source: "Claude Code", limit: "5-hour limit")
        // A flat stretch needs only its ends.
        #expect(points.map(\.used) == [0.1, 0.4, 0.4, 0.72])
    }

    @Test func aNewWindowStartsOver() {
        var trail = trail([(1, 0.9)])
        trail.record([reading("Claude Code", [session(0.05, resetsIn: 4.8)])], now: now)
        #expect(trail.points(source: "Claude Code", limit: "5-hour limit").map(\.used) == [0.05])
        trail.record([], now: now.addingTimeInterval(6 * hour))
        #expect(trail.isEmpty)
    }

    @Test func ignoresWhatIsntMeasured() {
        var trail = LimitTrail()
        trail.record([reading("Claude Code", [session(0, certainty: .unknown), weekly(0.4, certainty: .assumed)])], now: now)
        #expect(trail.isEmpty)
    }

    @Test func staysSmall() {
        var trail = LimitTrail()
        for n in 0..<1_000 {
            var quota = session(Double(n) / 1_000)
            quota.observedAt = now.addingTimeInterval(Double(n) * 5)
            trail.record([reading("Claude Code", [quota])], now: now.addingTimeInterval(Double(n) * 5))
        }
        let points = trail.points(source: "Claude Code", limit: "5-hour limit")
        #expect(points.count <= LimitTrail.maxPoints && points.last?.used == 0.999)
        #expect(points == points.sorted { $0.at < $1.at })
    }

    @Test func survivesARelaunchAndADamagedFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "trail-\(UUID().uuidString)/limit-trail.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let trail = trail([(1, 0.2), (0, 0.3)])
        trail.save(to: url)
        #expect(LimitTrail.load(from: url) == trail)
        try Data("{".utf8).write(to: url)
        #expect(LimitTrail.load(from: url).isEmpty)
    }

    @Test func chartsWhatWasReadAndWhereItsGoing() throws {
        let quota = session(0.8)
        let points = trail([(2, 0.3), (1, 0.5), (0, 0.8)]).points(source: "Claude Code", limit: "5-hour limit")
        let chart = try #require(LimitChart.make(quota, points: points, now: now))
        #expect(chart.end.timeIntervalSince(chart.start) == 5 * hour)
        #expect(chart.measured.first == LimitPoint(at: chart.start, used: 0) && chart.measured.last?.used == 0.8)
        let out = try #require(chart.runsOutAt)
        #expect(abs(out.timeIntervalSince(now) - 50 * 60) < 1)
        func level(_ hours: Double) -> LimitChart.Level { chart.level(at: now.addingTimeInterval(hours * hour)) }
        #expect(abs((level(-1.5).used ?? 0) - 0.4) < 1e-9)
        #expect(level(0) == LimitChart.Level(used: 0.8, isUsedUp: false))
        #expect(abs((level(25.0 / 60).used ?? 0) - 0.9) < 1e-3 && !level(25.0 / 60).isUsedUp)
        #expect(level(1.2) == LimitChart.Level(used: 1, isUsedUp: true))
    }

    @Test func aChartWithoutHistoryIsStillSound() throws {
        let chart = try #require(LimitChart.make(session(0.28), points: [], now: now))
        #expect(chart.measured.count == 2 && chart.runsOutAt == nil)
        #expect(abs((chart.projected?.used ?? 0) - 0.42) < 1e-9)
        #expect(LimitChart.make(session(0, resetsIn: nil, certainty: .assumed), points: [], now: now) == nil)
        #expect(LimitChart.make(QuotaUsage(name: "x", used: 0.4, resetsAt: now.addingTimeInterval(60)), points: [], now: now) == nil)
    }

    @Test func aMinimumEndsWhereItWasRead() throws {
        let chart = try #require(LimitChart.make(session(0.5, seen: 1, certainty: .atLeast), points: [], now: now))
        #expect(chart.measured.last == LimitPoint(at: now.addingTimeInterval(-hour), used: 0.5))
    }

    /// The chart once said "93% or more" for what was read as 80%.
    @Test func aMinimumIsNeverInflated() throws {
        let chart = try #require(LimitChart.make(session(0.8, seen: 1, certainty: .atLeast), points: [], now: now))
        #expect(chart.held == LimitPoint(at: now, used: 0.8))
        #expect(chart.level(at: now).used == 0.8 && chart.level(at: now.addingTimeInterval(-0.5 * hour)).used == 0.8)
        #expect(chart.runsOutAt.map { $0 > now } == true)
    }

    @Test func withoutAForecastTheFutureIsUnknown() throws {
        let chart = try #require(LimitChart.make(session(0.05, resetsIn: 4.9), points: [], now: now))
        #expect(chart.projected == nil && chart.level(at: now).used == 0.05)
        #expect(chart.level(at: now.addingTimeInterval(hour)) == LimitChart.Level(used: nil, isUsedUp: false))
    }

    /// The same limit as in the menu bar, until you pick one.
    @Test func showsTheLimitTheMenuBarIsAbout() {
        func shown(_ quotas: [QuotaUsage], _ choice: String? = nil) -> String? { reading("a", quotas).shownQuota(preferring: choice, now: now)?.name }
        #expect(shown([session(0.1), weekly(0.3)]) == "Weekly limit")
        #expect(shown([session(0.8), weekly(0.3)]) == "5-hour limit")
        #expect(shown([session(0.1), weekly(0.3)], "5-hour limit") == "5-hour limit")
        // What you pick is what you get, with or without a level.
        #expect(shown([session(0, certainty: .unknown), weekly(0.5)], "5-hour limit") == "5-hour limit")
        #expect(shown([weekly(0, certainty: .unknown), session(0, certainty: .unknown)]) == "5-hour limit")
        #expect(shown([session(0.1)], "Gone") == "5-hour limit" && shown([]) == nil)
        // One that has just reset gives way.
        #expect(shown([session(0.95, resetsIn: -0.01), weekly(0.3)]) == "Weekly limit")
        #expect(shown([QuotaUsage(name: "Gemini 4 Hydrogen", used: 0.4, resetsAt: nil)]) == nil)
        #expect(!session(0.9, resetsIn: nil).isChartable(now: now) && weekly(0.3).isChartable(now: now))
    }

    @Test func aStretchOfTheChart() throws {
        let five = try #require(LimitChart.make(session(0.5), points: [], now: now)) // 17:30 to 22:30, now 20:50
        let at = five.start.addingTimeInterval(1.2 * hour)
        #expect(five.stretch(at: at) == DateInterval(start: five.start.addingTimeInterval(hour), duration: hour / 2))
        #expect(five.stretch(at: now.addingTimeInterval(60)) == nil)
        let week = try #require(LimitChart.make(weekly(0.5), points: [], now: now))
        #expect(week.stretch(at: week.start.addingTimeInterval(30 * hour)) == DateInterval(start: week.start.addingTimeInterval(24 * hour), duration: 24 * hour))
    }

    @Test func projectsOfAStretch() {
        var source = reading("Claude", [session(0.5)])
        let start = now.addingTimeInterval(-2 * hour)
        func slice(_ minutes: Double, _ project: String, _ spent: Double) -> ActivitySlice {
            ActivitySlice(quarter: UsageBucket.quarter(at: start.timeIntervalSince1970 + minutes * 60), project: project, spent: spent)
        }
        source.activity = [slice(0, "web", 3), slice(15, "app", 1), slice(30, "web", 5), slice(60, "late", 1)]
        func lines(_ from: Double, _ to: Double, limit: Int = 3) -> [String] {
            ReadingBuilder.projects(of: source, in: DateInterval(start: start.addingTimeInterval(from * 60), end: start.addingTimeInterval(to * 60)), limit: limit)
                .map { "\($0.name) \(Format.percent($0.share))" }
        }
        #expect(lines(0, 30) == ["web 75%", "app 25%"])
        #expect(lines(0, 600) == ["web 80%", "app 10%", "late 10%"])
        #expect(lines(0, 600, limit: 1) == ["web 80%", "2 more 20%"])
        #expect(lines(90, 120).isEmpty)
        // Neighbouring stretches never count a quarter of an hour twice.
        #expect(lines(3, 33) == ["web 75%", "app 25%"] && lines(33, 63) == ["web 100%"])
    }

    /// A window that starts at 17:37, now 18:05, used at 18:02.
    @Test func theLatestUseIsInTheLatestStretch() {
        let hour18 = (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600
        func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: hour18 + minutes * 60) }
        var source = reading("Claude", [session(0.5)])
        source.activity = [ActivitySlice(quarter: UsageBucket.quarter(at: at(2).timeIntervalSince1970), project: "web", spent: 5)]
        func names(_ from: Double, _ to: Double, now: Double) -> [String] {
            ReadingBuilder.projects(of: source, in: DateInterval(start: at(from), end: at(to)), now: at(now)).map(\.name)
        }
        #expect(names(-23, 7, now: 5) == ["web"])
        #expect(names(-293, 7, now: 5) == ["web"]) // the window's last minutes
        #expect(names(-23, 7, now: 40).isEmpty && names(7, 37, now: 40).isEmpty == false)
    }

    @Test func roomNeedsMoreProofEarlyInAWindow() {
        func room(_ used: Double, resetsIn: Double) -> Int {
            Headline.withRoom([reading("a", [session(0.9)]), reading("b", [session(used, resetsIn: resetsIn)])], besides: "a", now: now).read.count
        }
        #expect(room(0.7, resetsIn: 4.8) == 0 && room(0.3, resetsIn: 4.8) == 1)
        #expect(room(0.7, resetsIn: 0.5) == 1)
    }
}

@Suite("Settings a previous version can read")
struct RollbackTests {
    @Test(arguments: [(AlertStyle.off, false), (.drop, true), (.notification, true)])
    func alertsStayOff(_ style: AlertStyle, _ old: Bool) throws {
        var settings = Preferences()
        settings.alertStyle = style
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        #expect(json["limitAlerts"] as? Bool == old)
    }

    /// The encoder is written by hand: a forgotten key would lose a setting.
    @Test func everySettingIsWritten() throws {
        let settings = Preferences()
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        let fields = Set(Mirror(reflecting: settings).children.compactMap(\.label)).subtracting(["pinnedTrackerID"]) // nil by default
        #expect(fields.isSubset(of: json.keys))
        var pinned = settings
        pinned.pinnedTrackerID = "x"
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(pinned)) == pinned)
    }
}

@Suite("Panel placement")
struct DropLayoutTests {
    private func place(_ item: ClosedRange<Double>?, notch: Double? = nil, barShown: Bool = true) -> DropLayout {
        DropLayout.make(item: item, screenWidth: 1_728, notchRight: notch, isBarVisible: barShown, bodyWidth: 348)
    }

    @Test func hangsUnderItsItem() {
        let layout = place(1_000...1_120, notch: 956)
        #expect(layout.neck == 1_000...1_120 && layout.bodyX == 886)
    }

    @Test func staysOnTheScreen() {
        #expect(place(1_640...1_720).bodyX == 1_728 - 348 - DropLayout.margin)
        #expect(place(0...60).bodyX == DropLayout.margin)
        #expect(place(1_640...1_720).neck == 1_640...1_720)
    }

    @Test func aHiddenItemLeavesItAtTheTopRight() {
        for layout in [place(830...870, notch: 956), place(1_000...1_120, barShown: false), place(nil)] {
            #expect(layout.neck == nil && layout.bodyX == 1_728 - 348 - DropLayout.margin)
        }
    }
}

@Suite("Panel preferences")
struct PanelPreferenceTests {
    private func load(_ json: String) throws -> Preferences { try JSONDecoder().decode(Preferences.self, from: Data(json.utf8)) }

    @Test func updatingFrom12TurnsTheRailOffAndSaysSoOnce() throws {
        let old = try load(#"{"schemaVersion":2,"autoHide":true,"limitAlerts":true}"#)
        #expect(!old.showsRail && old.showsMoveNotice && old.alertStyle == .drop)
        #expect(try load(#"{"limitAlerts":false}"#).alertStyle == .off)
        let again = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(old.noticeSeen()))
        #expect(!again.showsMoveNotice && !again.showsRail)
    }

    @Test func aFreshInstallHasNothingToAnnounce() throws {
        #expect(!Preferences().showsRail && !Preferences().showsMoveNotice && Preferences().alertStyle == .drop)
        #expect(try load(#"{"showsRail":true,"alertStyle":"notification"}"#).alertStyle == .notification)
        #expect(try load(#"{"showsRail":true,"alertStyle":"smoke"}"#).alertStyle == .drop)
    }

    /// A pinned card used to keep the rail open. Without a rail it means nothing.
    @Test func aPinNeedsARail() throws {
        #expect(try load(#"{"showsRail":false,"pinnedTrackerID":"openai"}"#).sanitized().pinnedTrackerID == nil)
        #expect(try load(#"{"showsRail":true,"pinnedTrackerID":"openai"}"#).sanitized().pinnedTrackerID == "openai")
    }
}

@Suite("Table of limits")
struct LimitTableTests {
    @Test func aWeeklyChartStartsOnADate() {
        #expect(madrid.start(now.addingTimeInterval(-150 * hour), now: now) == "26 Dec" && madrid.start(now.addingTimeInterval(-3 * hour), now: now) == "17:50")
    }


    private func table(_ readings: TrackerReading..., clock: WallClock = madrid) -> LimitTable {
        LimitTable(readings, currency: .eur, period: .today, now: now, clock: clock)
    }
    private func model(_ name: String, _ used: Double) -> QuotaUsage { QuotaUsage(name: name, used: used, resetsAt: now.addingTimeInterval(60 * hour)) }

    @Test func aColumnPerWindow() throws {
        let t = table(reading("Codex", [weekly(0.24)]), reading("Claude", [weekly(0.1), session(0.2)]))
        #expect(t.columns == ["5-hour", "Weekly"])
        #expect(t.rows[0].cells.map { $0?.value } == [nil, "24%"])
        #expect(t.rows[1].cells.map { $0?.value } == ["20%", "10%"])
        #expect(t.rows[1].cells.map { $0?.notes } == [["↻ 22:30"], ["↻ Sun"]])
        #expect(t.rows[1].cells.allSatisfy { $0?.label == nil && $0?.isWarning == false })
        #expect(table(reading("Codex", [weekly(0.24)]), reading("API", [])).columns == ["Weekly"])
    }

    @Test func saysWhenItRunsOutInsteadOfWhenItResets() throws {
        let cell = try #require(table(reading("Claude", [session(0.8)])).rows[0].cells[0])
        #expect(cell.isWarning && cell.notes == ["out 21:40"])
        #expect(cell.spoken == "Claude, 5-hour limit: 80% used. Runs out in 50m, resets in 1h 40m")
        let out = try #require(table(reading("Claude", [session(1)])).rows[0].cells[0])
        #expect(out.isWarning && out.notes == ["↻ 22:30"] && out.value == "100%")
    }

    @Test func neverShowsALevelNobodyRead() throws {
        let cells = table(reading("Claude", [session(0, resetsIn: nil, certainty: .assumed), weekly(0, certainty: .unknown)])).rows[0].cells
        #expect(cells.map { $0?.value } == ["~0%", "—"] && cells.map { $0?.notes } == [["likely reset"], ["not read"]])
        #expect(cells.allSatisfy { $0?.fill == nil && $0?.isWarning == false })
        #expect(cells[1]?.spoken.contains("level unknown") == true)
        let least = try #require(table(reading("Claude", [session(0.5, seen: 1, certainty: .atLeast)])).rows[0].cells[0])
        #expect(least.value == "50%+" && least.fill == 0.5)
    }

    @Test func aTwelveHourClockHasAShorterForm() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        let clock = WallClock(calendar: calendar, locale: Locale(identifier: "en_US"))
        let notes = table(reading("Claude", [session(0.1), weekly(0.1)]), clock: clock).rows[0].cells.map { $0?.notes ?? [] }
        #expect(notes[0].count == 2 && notes[0][0].hasSuffix("PM") && notes[0][1] == "↻ 10:30")
        #expect(notes[1] == ["↻ Sun"])
        #expect(clock.tight(ISOTimestamp.parse("2027-01-01T23:05:00Z")!, now: now) == "12:05")
        // Late today, seen in the morning: "10:30" could be this morning's.
        let morning = ISOTimestamp.parse("2027-01-01T08:00:00Z")!, night = ISOTimestamp.parse("2027-01-01T21:30:00Z")!
        #expect(clock.tight(night, now: morning) == "10:30p" && madrid.tight(night, now: morning) == "22:30")
    }

    /// Only the window in the header goes in its column.
    @Test func anotherWindowGetsALineOfItsOwn() throws {
        let spend = QuotaUsage(name: "Monthly spend limit", used: 0.9, resetsAt: now.addingTimeInterval(24 * 20 * hour), windowMinutes: 43_200)
        let claude = reading("Claude", [session(0.1), weekly(0.2), spend]), codex = reading("Codex", [weekly(0.1)])
        let t = table(claude, codex)
        #expect(t.columns == ["5-hour", "Weekly"] && table(claude).columns == ["5-hour", "Weekly"])
        #expect(t.rows[0].cells.map { $0?.value } == ["10%", "20%"])
        let line = try #require(t.rows[0].lines.first)
        #expect(line.value == "90%" && line.label == "Monthly spend" && line.isWarning && line.notes[0].hasPrefix("out "))
        #expect(t.rows[1].lines.isEmpty)
        // All of them are in the table: nothing to list again.
        #expect(t.rest(of: claude, besides: weekly(0.2)).isEmpty)
        // A source with nothing in the columns keeps its line.
        let monthly = table(claude, reading("Other", [spend]), codex).rows[1]
        #expect(monthly.cells.isEmpty && monthly.lines.map(\.value) == ["90%"])
    }

    /// The panel is open when a window ends: the old level isn't the new one's.
    @Test func aLimitThatHasJustResetHasNoLevel() throws {
        let over = session(0.95, resetsIn: -0.01)
        let cell = try #require(table(reading("Claude", [over, weekly(0.1)])).rows[0].cells[0])
        #expect(cell.value == "—" && cell.fill == nil && cell.notes == ["just reset"] && !cell.isWarning)
        #expect(over.statusText(now: now) == "Just reset" && !cell.spoken.contains("95"))
        // Nothing above the table may say otherwise.
        #expect(headline(reading("Claude", [over])).text == "Claude has just reset.")
        let bar = MenuBarSummary.make([reading("Claude", [over])], currency: .eur, period: .today, now: now, clock: madrid)
        #expect(bar?.text == "—" && bar?.isMeasured == false && bar?.detail == "Claude has just reset")
        #expect(!session(0.95).hasJustReset(now: now) && !session(0, resetsIn: nil, certainty: .assumed).hasJustReset(now: now))
    }

    @Test func moneyIsSpokenAsItIsWritten() {
        var typical = reading("API", [], spent: 2, budget: 10)
        #expect(typical.spokenSummary(currency: .eur) == "API, €2.00 spent, 20% of budget used, €8.00 left")
        typical.budgetBasis = .typicalDay
        #expect(typical.spokenSummary(currency: .eur) == "API, €2.00 spent, 20% of what’s typical")
    }

    @Test func sourcesWithoutWindowsGetOneWideCell() throws {
        let google = reading("Antigravity", [model("Gemini 4 Neon", 0.1), model("Gemini 4 Hydrogen", 0.38)])
        let t = table(google, reading("API", [], spent: 2, budget: 10), reading("Claude", [session(0.1)]))
        #expect(t.rows.map(\.cells.isEmpty) == [true, true, false])
        let quota = try #require(t.rows[0].lines.first), money = try #require(t.rows[1].lines.first)
        #expect(quota.value == "38%" && quota.label == "Gemini 4 Hydrogen" && quota.notes == ["↻ Mon"])
        #expect(money.value == "€2.00" && money.notes == ["20% of budget", "20%"] && money.fill == 0.2 && money.quota == nil)
        // All of its quotas are listed: the table has only one.
        #expect(t.rest(of: google, besides: google.shownQuota(now: now)).count == 2)
        let failed = table(reading("Claude", [], state: .failed("No logs")), google).rows[0].lines.first
        #expect(failed?.value == "—" && failed?.fill == nil)
    }

    @Test func onlyWhenThereIsSomethingToCompare() {
        #expect(!table().isNeeded && !table(reading("Claude", [session(0.1)])).isNeeded && !table(reading("API", [])).isNeeded)
        #expect(table(reading("Claude", [session(0.1), weekly(0.1)])).isNeeded && table(reading("API", []), reading("API 2", [])).isNeeded)
        // Without the table, the other limit still has to be somewhere.
        let claude = reading("Claude", [session(0.1)])
        #expect(table(claude).rest(of: claude, besides: nil).count == 1)
    }
}
