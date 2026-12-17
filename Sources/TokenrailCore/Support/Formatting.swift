import Foundation

public enum Format {
    /// "€2.44", "€12.9", "€1,204". Symbol first, as on the rail.
    public static func money(_ value: Double, currency: CurrencyCode) -> String {
        let v = value.isFinite ? value : 0
        let abs = Swift.abs(v)
        let digits: Int
        switch abs {
        case ..<100: digits = 2
        case ..<1_000: digits = 1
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
        let value = Int((fraction * 100).rounded())
        return value > 999 ? "999%+" : "\(max(0, value))%"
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

    /// Time left until `date`, compact: "now", "42m", "5h 10m", "6d 3h".
    public static func countdown(to date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds.isFinite, seconds >= 60 else { return "now" }
        let minutes = Int(seconds / 60)
        let days = minutes / 1_440, hours = (minutes % 1_440) / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }
}
