import Foundation

/// A limit's level at a moment.
public struct LimitPoint: Codable, Equatable, Sendable {
    public var at: Date
    public var used: Double

    public init(at: Date, used: Double) {
        self.at = at
        self.used = used
    }
}

/// The readings of every limit's current window, for the chart. Sources only
/// report the present, so the app has to remember. Plain numbers, kept until
/// the window ends.
public struct LimitTrail: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        var resetsAt: Date
        var points: [LimitPoint]
    }

    static let maxPoints = 200
    var windows: [String: Window] = [:]

    public init() {}

    public var isEmpty: Bool { windows.isEmpty }

    public func points(source: String, limit: String) -> [LimitPoint] { windows[Self.key(source, limit)]?.points ?? [] }

    private static func key(_ source: String, _ limit: String) -> String { "\(source)|\(limit)" }

    public mutating func record(_ readings: [TrackerReading], now: Date = Date()) {
        windows = windows.filter { $0.value.resetsAt > now }
        for reading in readings where reading.hasLevel {
            for quota in reading.quotas where quota.certainty == .current || quota.certainty == .atLeast {
                guard let resetsAt = quota.resetsAt, resetsAt > now, let minutes = quota.windowMinutes else { continue }
                let key = Self.key(reading.id, quota.name)
                let point = LimitPoint(at: min(quota.observedAt ?? now, now), used: quota.used)
                var window = windows[key] ?? Window(resetsAt: resetsAt, points: [])
                // Reported reset times wobble by seconds; a new window moves a lot.
                if abs(window.resetsAt.timeIntervalSince(resetsAt)) > Double(minutes) * 30 {
                    window = Window(resetsAt: resetsAt, points: [])
                }
                window.resetsAt = resetsAt
                window.add(point)
                windows[key] = window
            }
        }
    }

    public static func load(from url: URL) -> LimitTrail {
        guard let data = SecureFile.read(url, limit: 1 << 20) else { return LimitTrail() }
        return (try? JSONDecoder().decode(LimitTrail.self, from: data)) ?? LimitTrail()
    }

    public func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? SecureFile.write(data, to: url)
    }
}

extension LimitTrail.Window {
    mutating func add(_ point: LimitPoint) {
        if let last = points.last {
            guard point.at > last.at else { return }
            // A flat stretch needs only its ends.
            if last.used == point.used, points.count > 1, points[points.count - 2].used == point.used { points.removeLast() }
        }
        points.append(point)
        guard points.count > LimitTrail.maxPoints else { return }
        // The older half keeps every other point.
        let half = points.count / 2
        points = points[..<half].enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element) + points[half...]
    }
}

/// One limit from the start of its window to its reset: what was read, and
/// where it's heading at the pace the rest of the app uses.
public struct LimitChart: Equatable, Sendable {
    public struct Level: Equatable, Sendable {
        /// `nil` after now without a forecast: nobody knows.
        public var used: Double?
        public var isUsedUp: Bool
    }

    public var start: Date
    public var end: Date
    public var now: Date
    /// From zero at the start to the last reading.
    public var measured: [LimitPoint]
    /// For a minimum: the same level again, now. What was used in between is
    /// unknown.
    public var held: LimitPoint?
    /// Where the projection, which starts now, ends. `nil` when there's too little to go on.
    public var projected: LimitPoint?
    public var runsOutAt: Date?

    /// `nil` for a limit without a known window.
    public static func make(_ quota: QuotaUsage, points: [LimitPoint], now: Date = Date()) -> LimitChart? {
        guard quota.isKnown, let end = quota.resetsAt, end > now, let minutes = quota.windowMinutes, minutes > 0 else { return nil }
        let start = end.addingTimeInterval(-Double(minutes) * 60)
        guard start < now else { return nil }
        // Nothing has been used since a current reading, so it holds until now.
        let last = LimitPoint(at: quota.certainty == .atLeast ? min(max(quota.observedAt ?? now, start), now) : now, used: quota.used)
        let measured = [LimitPoint(at: start, used: 0)] + points.filter { $0.at > start && $0.at < last.at } + [last]
        var chart = LimitChart(start: start, end: end, now: now, measured: measured)
        if last.at < now { chart.held = LimitPoint(at: now, used: quota.used) }
        switch quota.forecast(now: now) {
        case .runsOut(let date):
            chart.runsOutAt = date
            chart.projected = LimitPoint(at: date, used: 1)
        case .lasts(let projected): chart.projected = LimitPoint(at: end, used: projected)
        case .usedUp: chart.runsOutAt = now
        case nil: break
        }
        return chart
    }

    /// The level at any moment of the window: between readings, or projected.
    public func level(at date: Date) -> Level {
        if let runsOutAt, date >= runsOutAt, date > now || runsOutAt == now && date == now { return Level(used: 1, isUsedUp: true) }
        let line = measured + [held, projected].compactMap(\.self)
        guard let after = line.firstIndex(where: { $0.at >= date }) else { return Level(used: nil, isUsedUp: false) }
        guard after > 0 else { return Level(used: line[0].used, isUsedUp: false) }
        let a = line[after - 1], b = line[after], span = b.at.timeIntervalSince(a.at)
        let part = span > 0 ? date.timeIntervalSince(a.at) / span : 1
        return Level(used: a.used + (b.used - a.used) * part, isUsedUp: false)
    }
}

extension LimitChart {
    /// The part of the window to look into at a moment: half an hour of a
    /// 5-hour limit, a day of a weekly one. `nil` for what's still to come.
    public func stretch(at date: Date) -> DateInterval? {
        guard date >= start, date < now else { return nil }
        let length: TimeInterval = end.timeIntervalSince(start) > 86_400 ? 86_400 : 1_800
        let index = (date.timeIntervalSince(start) / length).rounded(.down)
        return DateInterval(start: start.addingTimeInterval(index * length), duration: length)
    }
}

extension TrackerReading {
    /// The limit behind the number under the ring: the one you asked to chart,
    /// or else the same as in the menu bar.
    public func numberedQuota(preferring name: String? = nil, now: Date = Date()) -> QuotaUsage? {
        quotas.first { $0.name == name && $0.isChartable(now: now) } ?? quotas.mostUrgent(now: now)
    }

    /// What the panel charts: that same limit, never another. `nil` if its
    /// window isn't known.
    public func chartedQuota(preferring name: String? = nil, now: Date = Date()) -> QuotaUsage? {
        numberedQuota(preferring: name, now: now).flatMap { $0.isChartable(now: now) ? $0 : nil }
    }

    /// Every limit in a place of its own: the shortest window first. Quotas per
    /// model have none, and there can be many, so the fullest of those first.
    /// - Parameter charted: always among them.
    public func limits(showing charted: String?, atMost count: Int) -> [QuotaUsage] {
        let ordered = quotas.enumerated().sorted { a, b in
            let x = a.element, y = b.element
            if x.windowMinutes != y.windowMinutes { return x.windowMinutes ?? .max < y.windowMinutes ?? .max }
            let isModel = x.windowMinutes == nil
            let p = isModel && x.isKnown ? x.used : -1, q = isModel && y.isKnown ? y.used : -1
            return p == q ? a.offset < b.offset : p > q
        }.map(\.element)
        let first = ordered.prefix(count)
        guard let missing = ordered.dropFirst(count).first(where: { $0.name == charted }) else { return Array(first) }
        return first.dropLast() + [missing]
    }
}

extension QuotaUsage {
    public func isChartable(now: Date = Date()) -> Bool {
        guard isKnown, let resetsAt, let windowStart else { return false }
        return resetsAt > now && windowStart < now
    }
}
