import Foundation

public enum Format {
    /// "€2.44", "€12.90", "€129", "€1,204". Symbol first, as on the rail.
    public static func money(_ value: Double, currency: CurrencyCode) -> String {
        let v = value.isFinite ? value : 0
        let abs = Swift.abs(v)
        let digits: Int
        switch abs {
        case ..<99.995: digits = 2
        default: digits = 0
        }
        let number = v.formatted(
            .number
                .precision(.fractionLength(digits))
                .grouping(.automatic)
                .locale(Locale(identifier: "en_US"))
        )
        return v < 0 ? "-\(currency.symbol)\(number.dropFirst())" : "\(currency.symbol)\(number)"
    }

    /// "73%". Values above 999% are capped for layout.
    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "–" }
        let value = Int((min(max(fraction, 0), 100) * 100).rounded())
        return value > 999 ? "999%+" : "\(value)%"
    }

    /// "830", "12.4K", "1.2M", "3.4B".
    public static func tokens(_ count: Int64) -> String {
        let v = Double(count)
        func f(_ x: Double, _ suffix: String) -> String {
            let digits = x < 10 ? 1 : 0
            return x.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US"))) + suffix
        }
        switch v {
        case ..<1_000: return "\(count)"
        case ..<1_000_000: return f(v / 1_000, "K")
        case ..<1_000_000_000: return f(v / 1_000_000, "M")
        default: return f(v / 1_000_000_000, "B")
        }
    }

    /// "$2.00" for unit prices per million tokens.
    public static func unitPrice(_ usdPerMillion: Double) -> String {
        let digits = usdPerMillion < 1 ? 3 : 2
        return "$" + usdPerMillion.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "en_US")))
    }

    /// A number typed by hand. Decimal commas and points both work, whatever
    /// the Mac's region: the same figures are shown with a point everywhere.
    /// - Parameter wholeOnly: every separator is grouping ("120,000").
    public static func number(from text: String, wholeOnly: Bool = false) -> Double? {
        var digits = text.filter { !$0.isWhitespace && $0 != "'" }
        let marks = digits.filter { $0 == "," || $0 == "." }
        if wholeOnly {
            digits.removeAll { $0 == "," || $0 == "." }
        } else if let last = marks.last {
            // "1,234.5" and "1.234,5": the last kind is the decimal mark.
            // "1,234,567": repeated, so it can only be grouping.
            let decimal: Character? = marks.filter { $0 == last }.count == 1 ? last : nil
            digits = String(digits.compactMap { $0 == decimal ? "." : ($0 == "," || $0 == "." ? nil : $0) })
        }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { return nil }
        return Double(digits)
    }

    /// For editing: "0.125", "120,000". Reads back with `number(from:)`.
    public static func editable(_ value: Double, fractionDigits: Int) -> String {
        let style = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US"))
            .precision(.fractionLength(0...max(fractionDigits, 0)))
        return (value.isFinite ? value : 0).formatted(style.grouping(fractionDigits == 0 ? .automatic : .never))
    }

    /// How long ago, in its largest unit: "just now", "5m ago", "2d ago".
    public static func age(of date: Date, now: Date = Date()) -> String {
        let minutes = Int(min(max(now.timeIntervalSince(date), 0), 1e10) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        return minutes < 1_440 ? "\(minutes / 60)h ago" : "\(minutes / 1_440)d ago"
    }

    /// Time left until `date`, compact: "now", "42m", "5h 10m", "6d 3h".
    public static func countdown(to date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds.isFinite, seconds >= 60 else { return "now" }
        let minutes = Int(min(seconds, 1e10) / 60)
        let days = minutes / 1_440, hours = (minutes % 1_440) / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }
}
