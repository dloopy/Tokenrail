import Foundation

/// The sentence at the top of the panel: can you keep going? It never claims
/// more than the readings do.
public struct Headline: Equatable, Sendable {
    public var text: String
    /// One line of context. May be empty.
    public var detail: String
    /// The source it's about: the panel opens on it.
    public var sourceID: String?
    /// The limit it's about, if it's about one.
    public var limit: String?
    /// That limit won't last until its reset.
    public var isWarning: Bool

    init(_ text: String, _ detail: String = "", about source: TrackerReading? = nil, limit: String? = nil, isWarning: Bool = false) {
        self.text = text
        self.detail = detail
        sourceID = source?.id
        self.limit = limit
        self.isWarning = isWarning
    }

    /// For numbers that aren't about your own use.
    public static func notYours(isSample: Bool) -> Headline {
        isSample ? Headline("These are sample numbers.", "See how long your own plan will last. Your usage is read on this Mac and stays on it.")
            : Headline("An estimate, not your usage.", "It comes from the token mix you entered in Settings.")
    }

    /// Below this, a limit still leaves room for real work.
    static let roomLevel = 0.8
    /// A reset is news for this long. An unused tool would repeat it forever.
    static let freshAge: TimeInterval = 2 * 3_600

    public static func make(
        _ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod, now: Date = Date(), clock: WallClock = .current
    ) -> Headline {
        // A source that's still loading may already know its limits.
        let limited = readings.filter { $0.hasLevel && !$0.quotas.isEmpty }
        let known = limited.filter { $0.bindingQuota != nil }
        guard !limited.isEmpty else { return money(readings, currency: currency, period: period) }
        let levels = known.flatMap(\.quotas).filter(\.isKnown)
        guard let tightest = levels.mostUrgent(now: now), let owner = known.first(where: { $0.quotas.contains(tightest) })
        else {
            guard let source = known.first(where: { $0.quotas.contains { $0.hasJustReset(now: now) } }) else { return unread(limited) }
            return Headline("\(source.title) has just reset.", "Its new level comes with the next reading.", about: source)
        }

        let limit = QuotaUsage.phrase(tightest.name)
        let reset = tightest.resetsAt.map { ", resets \(clock.moment($0, now: now))" } ?? ""
        let forecast = tightest.forecast(now: now)
        let missing = missing(readings)

        if let warning = warning(owner.title, tightest, now: now, clock: clock) {
            var why = "That’s your \(limit)."
            if case .runsOut(let date) = forecast, let resetsAt = tightest.resetsAt {
                let gap = resetsAt.timeIntervalSince(date) < 60 ? "just" : Format.countdown(to: resetsAt, now: date)
                why = "At this pace, that’s \(gap) before your \(limit) resets."
            }
            return Headline(warning, join(why, room(readings, besides: owner, now: now)), about: owner, limit: tightest.name, isWarning: true)
        }

        if levels.allSatisfy({ $0.certainty == .assumed }) { return assumed(limited, missing, now: now, clock: clock) }

        // A limit that's nearly full is the answer, whatever else has happened.
        if tightest.used < roomLevel, let fresh = justReset(known, now: now, clock: clock) { return fresh }

        if tightest.certainty == .atLeast {
            let read = tightest.observedAt.map { "Its \(limit) was last read \(Format.age(of: $0, now: now)), and you’ve used it since." }
            return Headline("\(owner.title) is at \(Format.percent(tightest.used)) or more.", read ?? "", about: owner, limit: tightest.name)
        }

        let minimums = known.compactMap { source in
            source.quotas.filter { $0.certainty == .atLeast }.map(\.used).max().map { "\(source.title) is at \(Format.percent($0)) or more." }
        }.joined(separator: " ")
        let isComplete = missing.isEmpty && minimums.isEmpty
        let tightestText = "The tightest is \(owner.title)’s \(limit): \(tightest.percentText) used\(reset)."
        func answer(_ text: String, _ detail: String = tightestText) -> Headline {
            Headline(text, join(detail, minimums, missing), about: owner, limit: tightest.name)
        }

        let allLast = levels.allSatisfy { quota in
            if case .lasts = quota.forecast(now: now) { return true }
            return quota.certainty != .current
        }
        if allLast || tightest.used >= roomLevel && forecast != nil {
            return answer(allLast && isComplete ? "Nothing runs out before it resets." : "Nothing known runs out before it resets.")
        }
        let itsLevel = ("\(owner.title) is at \(tightest.percentText).", "That’s its \(limit)\(reset).")
        if tightest.used >= roomLevel {
            // Without a window there will never be a pace to go by.
            return tightest.windowMinutes == nil || tightest.resetsAt == nil
                ? answer(itsLevel.0, itsLevel.1) : answer("It’s too early to tell how long this lasts.")
        }
        if isComplete { return answer("You have room for now.") }
        let free = known.filter { $0.quotas.allSatisfy { $0.certainty == .current } }
        return free.isEmpty ? answer(itsLevel.0, itsLevel.1) : answer("\(list(free.map(\.title))) \(has(free)) room for now.")
    }

    /// What stops you, and when. `nil` for a limit that isn't forecast to.
    static func warning(_ title: String, _ quota: QuotaUsage, now: Date, clock: WallClock) -> String? {
        switch quota.forecast(now: now) {
        case .usedUp: "\(title) is used up\(quota.resetsAt.map { " until \(clock.time($0, now: now))" } ?? "")."
        case .runsOut(let date): "\(title) runs out around \(clock.time(date, now: now))."
        case .lasts, nil: nil
        }
    }

    private static func unread(_ sources: [TrackerReading]) -> Headline {
        Headline(
            "No current reading from \(list(sources.map(\.title))).",
            "You’ve used \(sources.count == 1 ? "it" : "them") since the last one. The level comes back when \(sources.count == 1 ? "it reports" : "they report") again.",
            about: sources.first
        )
    }

    /// What this can't speak for: tools nobody has read, also those on a plan
    /// that hasn't told its limits at all, and single limits. Billed sources
    /// have none.
    private static func missing(_ readings: [TrackerReading]) -> String {
        var sources: [String] = [], limits: [String] = []
        for source in readings {
            let unknown = source.quotas.filter { !$0.isKnown }
            if case .failed = source.state {
                sources.append(source.title)
            } else if source.quotas.isEmpty ? source.isEstimate : unknown.count == source.quotas.count {
                sources.append(source.title)
            } else if let first = unknown.first {
                limits.append("\(source.title)’s \(unknown.count == 1 ? QuotaUsage.phrase(first.name) : "other limits")")
            }
        }
        return join(
            sources.isEmpty ? "" : "No current reading from \(list(sources)).",
            limits.isEmpty ? "" : "No current reading of \(list(limits))."
        )
    }

    /// Every limit there is should have started over, and nobody has checked.
    private static func assumed(_ sources: [TrackerReading], _ missing: String, now: Date, clock: WallClock) -> Headline {
        let reset = sources.filter { $0.quotas.allSatisfy(\.isKnown) }
        guard let first = reset.first else { return unread(sources) }
        if let fresh = justReset(reset, now: now, clock: clock) { return fresh }
        let which = if reset.count > 1 { "Their limits" } else if first.quotas.count > 1 { "Its limits" } else { "Its \(QuotaUsage.phrase(first.quotas[0].name))" }
        return Headline(
            "\(list(reset.map(\.title))) should have room.",
            join("\(which) should have reset. The next reading will confirm it.", missing), about: first
        )
    }

    private static func justReset(_ sources: [TrackerReading], now: Date, clock: WallClock) -> Headline? {
        let resets = sources.filter { $0.quotas.allSatisfy(\.isKnown) }.flatMap { source in
            source.quotas.compactMap { quota in quota.endedAt.map { (source: source, quota: quota, ended: $0) } }
        }
        guard let last = resets.filter({ $0.quota.certainty == .assumed && (0...freshAge).contains(now.timeIntervalSince($0.ended)) })
            .max(by: { $0.ended < $1.ended })
        else { return nil }
        return Headline(
            "\(last.source.title) should be fresh again.",
            "Its \(QuotaUsage.phrase(last.quota.name)) was due to reset \(clock.moment(last.ended, now: now)). The next reading will confirm it.",
            about: last.source
        )
    }

    /// "Codex has room.": every one of its limits is comfortable. "Should have"
    /// when one of them is only assumed to have reset.
    private static func room(_ readings: [TrackerReading], besides source: TrackerReading, now: Date) -> String {
        let (read, assumed) = withRoom(readings, besides: source.id, now: now)
        return join(
            read.isEmpty ? "" : "\(list(read.map(\.title))) \(has(read)) room.",
            assumed.isEmpty ? "" : "\(list(assumed.map(\.title))) should have room."
        )
    }

    static func withRoom(_ readings: [TrackerReading], besides id: String, now: Date) -> (read: [TrackerReading], assumed: [TrackerReading]) {
        let free = readings.filter { other in
            other.id != id && other.hasLevel && !other.quotas.isEmpty && other.quotas.allSatisfy {
                // Too early in its window to tell where it's heading: be stricter.
                let isEarly = $0.windowMinutes != nil && $0.forecast(now: now) == nil
                return $0.isKnown && $0.certainty != .atLeast && $0.used < (isEarly ? roomLevel / 2 : roomLevel) && !$0.isAtRisk(now: now)
            }
        }
        let read = free.filter { $0.quotas.allSatisfy { $0.certainty == .current } }
        return (read, free.filter { source in !read.contains { $0.id == source.id } })
    }

    private static func has(_ sources: [TrackerReading]) -> String { sources.count == 1 ? "has" : "have" }

    private static func money(_ readings: [TrackerReading], currency: CurrencyCode, period: UsagePeriod) -> Headline {
        let priced = readings.filter { $0.state == .ready && $0.hasCost }
        guard !priced.isEmpty else {
            if readings.isEmpty { return Headline("Nothing to show yet.", "Turn on a source in Settings.") }
            if readings.contains(where: { if case .loading = $0.state { true } else { false } }) { return Headline("Reading your usage…") }
            let reasons = readings.compactMap { reading in
                if case .failed(let why) = reading.state { "\(reading.title): \(why)" } else { nil }
            }
            return Headline("No numbers right now.", reasons.first ?? "")
        }
        let totals = ReadingBuilder.totals(priced)
        let when = period == .today ? "today" : "in the \(period.title.lowercased())"
        let typical = priced.allSatisfy { $0.budgetBasis == .typicalDay }
        let against = typical ? "a typical \(period.noun)" : "your budget"
        return Headline(
            "\(Format.money(totals.spent, currency: currency)) spent \(when).",
            join(totals.budget > 0 ? "That’s \(Format.percent(totals.fraction)) of \(against)." : "", missing(readings.filter { if case .failed = $0.state { true } else { false } }))
        )
    }

    /// "Codex", "Codex and Antigravity", "A, B and C".
    private static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    private static func join(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: " ") }
}
