import Foundation

/// Allocation-free parser for the UTC timestamps both CLIs write, e.g.
/// `2026-12-06T09:35:31.810Z`. Hundreds of thousands of lines go through this
/// during an index, so it avoids `DateFormatter` entirely.
public enum ISOTimestamp {
    /// Seconds since 1970 for `YYYY-MM-DDTHH:MM:SS[.fff…]Z`, or `nil`.
    public static func parse<C: Collection>(_ bytes: C) -> Double? where C.Element == UInt8 {
        var it = bytes.makeIterator()
        func digits(_ n: Int) -> Int? {
            var value = 0
            for _ in 0..<n {
                guard let b = it.next(), b >= 48, b <= 57 else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }
        func expect(_ c: UInt8) -> Bool { it.next() == c }

        guard let year = digits(4), expect(45),
              let month = digits(2), expect(45),
              let day = digits(2), expect(84),
              let hour = digits(2), expect(58),
              let minute = digits(2), expect(58),
              let second = digits(2)
        else { return nil }
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }

        var fraction = 0.0
        var scale = 0.1
        var terminator = it.next()
        if terminator == 46 { // "."
            while let b = it.next() {
                if b >= 48, b <= 57 {
                    fraction += Double(b - 48) * scale
                    scale /= 10
                } else {
                    terminator = b
                    break
                }
            }
        }
        guard terminator == 90 else { return nil } // "Z"

        let days = daysFromCivil(year: year, month: month, day: day)
        return Double(days * 86_400 + hour * 3_600 + minute * 60 + second) + fraction
    }

    public static func parse(_ string: String) -> Date? {
        parse(Array(string.utf8)).map { Date(timeIntervalSince1970: $0) }
    }

    /// Howard Hinnant's days-from-civil algorithm (proleptic Gregorian).
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
