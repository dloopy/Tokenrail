import Foundation

/// A plan limit or model quota, metered as a share of an allowance rather
/// than in money.
public struct QuotaUsage: Identifiable, Equatable, Sendable {
    /// How much a reading still says about *now*. Tools report limits only
    /// while they run, so the last number can be older than the last use.
    public enum Certainty: Equatable, Sendable {
        /// Nothing was used since it was measured.
        case current
        /// Used since: the real level is this or higher.
        case atLeast
        /// The window has ended and this Mac hasn't used it since, so it
        /// should be empty. Nobody has checked, and the plan may have been
        /// used on another device. Shown as "~0%".
        case assumed
        /// Nothing sound to say. Shown as "—" and left out of every decision.
        case unknown
    }

    public var id: String { name }
    /// "5-hour limit", or the model for per-model quotas.
    public var name: String
    /// 0 … 1 share of the allowance already used.
    public var used: Double
    public var resetsAt: Date?
    /// When the window it was read in ended, if it has.
    public var endedAt: Date?
    /// Length of the window, when the source reports it.
    public var windowMinutes: Int?
    /// When the level was measured; `nil` means just now.
    public var observedAt: Date?
    public var certainty: Certainty

    public init(
        name: String, used: Double, resetsAt: Date?, windowMinutes: Int? = nil,
        observedAt: Date? = nil, certainty: Certainty = .current
    ) {
        self.name = name
        self.used = used.isFinite ? min(max(used, 0), 1) : 0
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
        self.observedAt = observedAt
        self.certainty = certainty
    }

    public var isKnown: Bool { certainty != .unknown }

    /// 0 … 1, if somebody read it.
    public var measuredLevel: Double? { certainty == .current || certainty == .atLeast ? used : nil }

    /// Its window has ended since this was put together: the level was the old
    /// window's. Lasts until the next refresh.
    public func hasJustReset(now: Date = Date()) -> Bool { isKnown && resetsAt.map { $0 <= now } ?? false }

    public var windowStart: Date? {
        guard let resetsAt, let windowMinutes else { return nil }
        return resetsAt.addingTimeInterval(-Double(windowMinutes) * 60)
    }

    /// Its name inside a sentence: "weekly limit", but "Gemini 4 Hydrogen".
    public static func phrase(_ name: String) -> String { name.hasSuffix(" limit") ? name.lowercased() : name }

    /// "44%", "44%+" for a minimum, "~0%" when assumed, "—" when unknown.
    public var percentText: String {
        switch certainty {
        case .current: Format.percent(used)
        case .atLeast: used >= 1 ? Format.percent(used) : Format.percent(used) + "+"
        case .assumed: "~" + Format.percent(used)
        case .unknown: "—"
        }
    }
}

/// A subscription's rolling usage limits, as last reported by some source.
public struct PlanLimits: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        /// 0 … 100 as reported.
        public var usedPercent: Double
        public var windowMinutes: Int
        /// Seconds since 1970.
        public var resetsAt: Double?
        /// When it was measured, seconds since 1970.
        public var observedAt: Double
        /// A cap on extra spend, which can be as long as a usage window.
        public var isSpend: Bool

        public init(usedPercent: Double, windowMinutes: Int, resetsAt: Double?, observedAt: Double, isSpend: Bool = false) {
            self.usedPercent = usedPercent.isFinite ? min(max(usedPercent, 0), 100) : 0
            self.windowMinutes = min(max(windowMinutes, 1), 366 * 1_440)
            self.observedAt = observedAt.isFinite ? min(max(observedAt, 0), 4e9) : 0
            self.isSpend = isSpend
            // A window can't reset later than its own length from now (with
            // some slack, as months differ), so anything else is garbage.
            let latest = self.observedAt + Double(self.windowMinutes) * 66 + 3_600
            self.resetsAt = resetsAt.flatMap { $0.isFinite && $0 > 0 && $0 <= latest ? $0 : nil }
        }

        /// "5-hour limit", "Weekly limit", "Monthly spend limit"…
        public var title: String {
            let span = switch windowMinutes {
            case 10_080: "Weekly"
            case 1_440: "Daily"
            case 43_200: "Monthly"
            case let m where m % 60 == 0: "\(m / 60)-hour"
            case let m: "\(m)-minute"
            }
            return span + (isSpend ? " spend limit" : " limit")
        }

        func measuresSame(as other: Window) -> Bool {
            windowMinutes == other.windowMinutes && isSpend == other.isSpend
        }

        /// The same number again, give or take the wobble of its reset time.
        func repeats(_ other: Window) -> Bool {
            guard measuresSame(as: other), usedPercent == other.usedPercent else { return false }
            guard let a = resetsAt, let b = other.resetsAt else { return resetsAt == other.resetsAt }
            return abs(a - b) <= Self.resetWobble
        }

        /// When this window is over. Without a reset time, its length after
        /// the reading is the latest it can last.
        var end: Double { resetsAt ?? observedAt + Double(windowMinutes) * 60 }

        /// Reported reset times wobble by a second or so between requests.
        static let resetWobble = 300.0

        /// Which of two readings describes the present.
        ///
        /// Tools re-send what they last saw, so a later reading isn't always
        /// a newer number: within one window use only grows, and a window
        /// that was already over when it was reported is history.
        static func latest(_ a: Window, _ b: Window) -> Window {
            let (old, new) = (a.observedAt, a.usedPercent) <= (b.observedAt, b.usedPercent) ? (a, b) : (b, a)
            guard let oldReset = old.resetsAt, let newReset = new.resetsAt else { return new }
            if abs(newReset - oldReset) > resetWobble { return newReset > new.observedAt || newReset > oldReset ? new : old }
            return new.usedPercent >= old.usedPercent ? new : old
        }
    }

    public var windows: [Window]

    public init(windows: [Window]) { self.windows = windows }

    private enum CodingKeys: String, CodingKey { case windows, observedAt }
    private struct StoredWindow: Decodable {
        var usedPercent: Double
        var windowMinutes: Int
        var resetsAt: Double?
        var observedAt: Double?
        var isSpend: Bool?
    }

    /// Goes through `Window.init`, so a damaged file can't bring in values no
    /// source could report. Up to 1.1 all windows shared one `observedAt`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let shared = try c.decodeIfPresent(Double.self, forKey: .observedAt) ?? 0
        windows = try c.decode([StoredWindow].self, forKey: .windows).prefix(16).map {
            Window(
                usedPercent: $0.usedPercent, windowMinutes: $0.windowMinutes, resetsAt: $0.resetsAt,
                observedAt: $0.observedAt ?? shared, isSpend: $0.isSpend ?? false
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(windows, forKey: .windows)
    }

    /// When any window was last measured, seconds since 1970.
    public var observedAt: Double? { windows.map(\.observedAt).max() }

    // MARK: Combining sources

    /// The most recent truth per window from two sources that repeat what a
    /// tool last saw.
    public func merging(_ other: PlanLimits) -> PlanLimits { combined(with: other, Window.latest) }

    /// Like `merging`, but `polled` comes from asking the server. When that's
    /// the newer reading it wins even if it's lower: providers sometimes hand
    /// allowance back in the middle of a window.
    public func correctedBy(polled: PlanLimits) -> PlanLimits {
        combined(with: polled) { pushed, polled in
            polled.observedAt >= pushed.observedAt ? polled : Window.latest(pushed, polled)
        }
    }

    private func combined(with other: PlanLimits, _ choose: (Window, Window) -> Window) -> PlanLimits {
        var result = windows
        for window in other.windows {
            if let index = result.firstIndex(where: { $0.measuresSame(as: window) }) {
                result[index] = choose(result[index], window)
            } else {
                result.append(window)
            }
        }
        return PlanLimits(windows: result.sorted { ($0.windowMinutes, $0.isSpend ? 1 : 0) < ($1.windowMinutes, $1.isSpend ? 1 : 0) })
    }

    // MARK: What it means now

    /// Older than this, a reading says nothing useful about any window.
    static let maximumAge = 7 * 86_400.0
    /// Sources report a little after the use they include.
    static let reportingDelay = 20 * 60.0

    /// Without readings that are too old, or dated in the future because the
    /// clock changed.
    public func usable(at now: Date) -> PlanLimits {
        let time = now.timeIntervalSince1970
        return PlanLimits(windows: windows.filter { time - $0.observedAt < Self.maximumAge && $0.observedAt - time < Window.resetWobble })
    }

    /// Quotas as of `now`.
    /// - Parameter lastActivity: when the tool last used tokens on this Mac.
    ///   It tells "nothing happened since" (the reading holds, and a finished
    ///   window should be back to 0%) from "it's been used and nobody measured".
    public func quotas(now: Date, lastActivity: Date?) -> [QuotaUsage] {
        let time = now.timeIntervalSince1970
        let activity = lastActivity?.timeIntervalSince1970 ?? 0
        return usable(at: now).windows.map { window in
            var quota = QuotaUsage(
                name: window.title, used: window.usedPercent / 100, resetsAt: window.resetsAt.map(Date.init(timeIntervalSince1970:)),
                windowMinutes: window.windowMinutes, observedAt: Date(timeIntervalSince1970: window.observedAt)
            )
            if window.end <= time {
                quota.used = 0
                quota.resetsAt = nil
                quota.endedAt = Date(timeIntervalSince1970: window.end)
                quota.certainty = activity > window.end ? .unknown : .assumed
            } else if activity > window.observedAt + Self.reportingDelay {
                // "At least 0%" is no information.
                quota.certainty = window.usedPercent >= 0.5 ? .atLeast : .unknown
            }
            return quota
        }
    }
}
