import Foundation

/// Turns moments into the time you'd read on a clock: "21:40", "Sunday 07:00".
/// Hours follow the Mac's region. Dates are Gregorian and in English, like the
/// app, whatever calendar the Mac uses: others have 13 months or other years.
public struct WallClock: Sendable {
    public var calendar: Calendar
    public var locale: Locale

    public init(calendar: Calendar, locale: Locale) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.calendar = gregorian
        self.locale = locale
    }

    public static var current: WallClock { WallClock(calendar: .current, locale: .current) }

    /// "21:40", "Sunday 07:00" or "10 Jan".
    public func time(_ date: Date, now: Date = Date()) -> String {
        switch distance(date, now) {
        case .soon: hours(date)
        case .thisWeek: "\(Self.days[calendar.component(.weekday, from: date) - 1]) \(hours(date))"
        case .later: day(date)
        }
    }

    /// Where there's little room: "21:40", "Sun 07:00" or "10 Jan".
    public func brief(_ date: Date, now: Date = Date()) -> String {
        distance(date, now) == .thisWeek ? "\(short(date, now: now)) \(hours(date))" : time(date, now: now)
    }

    /// The start of a stretch: "16:40", but "28 Dec" for a week ago, which would
    /// have the same weekday and time as its end.
    public func start(_ date: Date, now: Date = Date()) -> String {
        distance(date, now) == .soon ? hours(date) : day(date)
    }

    /// For the menu bar: "21:40", "Sun" or "10 Jan".
    public func short(_ date: Date, now: Date = Date()) -> String {
        switch distance(date, now) {
        case .soon: hours(date)
        case .thisWeek: String(Self.days[calendar.component(.weekday, from: date) - 1].prefix(3))
        case .later: day(date)
        }
    }

    /// The same where even that is too much: "9:40" instead of "9:40 PM", or
    /// "9:40p" if "9:40" could also be the one before.
    public func tight(_ date: Date, now: Date = Date()) -> String {
        guard distance(date, now) == .soon, locale.hourCycle != .zeroToTwentyThree else { return short(date, now: now) }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0, half = abs(date.timeIntervalSince(now)) < 12 * 3_600 ? "" : hour < 12 ? "a" : "p"
        return String(format: "%d:%02d", (hour + 11) % 12 + 1, parts.minute ?? 0) + half
    }

    /// After a verb: resets "at 21:40", "Sunday at 07:00", "on 10 Jan".
    public func moment(_ date: Date, now: Date = Date()) -> String {
        switch distance(date, now) {
        case .soon: "at \(hours(date))"
        case .thisWeek: "\(Self.days[calendar.component(.weekday, from: date) - 1]) at \(hours(date))"
        case .later: "on \(day(date))"
        }
    }

    private enum Distance { case soon, thisWeek, later }

    /// A time late tonight is still tonight, whatever the date says.
    private func distance(_ date: Date, _ now: Date) -> Distance {
        let gap = abs(date.timeIntervalSince(now))
        if calendar.isDate(date, inSameDayAs: now) || gap < 12 * 3_600 { return .soon }
        return gap < 6.5 * 86_400 ? .thisWeek : .later
    }

    private func hours(_ date: Date) -> String {
        // Regions disagree on "7:00" or "07:00". Two digits line up.
        if locale.hourCycle == .zeroToTwentyThree {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    private func day(_ date: Date) -> String {
        "\(calendar.component(.day, from: date)) \(Self.months[calendar.component(.month, from: date) - 1])"
    }

    private static let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
}
