import Foundation

/// The window of time the rail summarises.
public enum UsagePeriod: String, Codable, CaseIterable, Sendable, Identifiable {
    case today
    case last7Days
    case last30Days

    public var id: String { rawValue }

    public var dayCount: Int {
        switch self {
        case .today: 1
        case .last7Days: 7
        case .last30Days: 30
        }
    }

    public var title: String {
        switch self {
        case .today: "Today"
        case .last7Days: "Last 7 days"
        case .last30Days: "Last 30 days"
        }
    }

    /// Where space is tight: "Today", "7 days".
    public var shortTitle: String { self == .today ? "Today" : "\(dayCount) days" }

    /// After "a typical": "day", "7 days".
    public var noun: String { self == .today ? "day" : "\(dayCount) days" }

    /// From local midnight `dayCount - 1` days ago until `now`.
    public func interval(now: Date, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: today) ?? today
        return DateInterval(start: start, end: max(now, start))
    }

    /// Sparkline bucket boundaries: hourly for today, daily otherwise.
    public func bucketStarts(now: Date, calendar: Calendar = .current) -> [Date] {
        let interval = interval(now: now, calendar: calendar)
        switch self {
        case .today:
            return (0..<24).compactMap { calendar.date(byAdding: .hour, value: $0, to: interval.start) }
        case .last7Days, .last30Days:
            return (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
        }
    }

    /// Index of the bucket containing `date`, or `nil` when outside the period.
    public func bucketIndex(for date: Date, starts: [Date]) -> Int? {
        guard let first = starts.first, date >= first else { return nil }
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= date { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
