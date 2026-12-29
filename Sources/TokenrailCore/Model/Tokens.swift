import Foundation

/// Token counts for one slice of usage.
///
/// `input` is *uncached* input only. Cached reads and cache writes are tracked
/// separately because providers bill them at very different rates.
public struct TokenCounts: Codable, Hashable, Sendable {
    public var input: Int64
    public var output: Int64
    public var cacheWrite5m: Int64
    public var cacheWrite1h: Int64
    public var cacheRead: Int64

    public init(
        input: Int64 = 0,
        output: Int64 = 0,
        cacheWrite5m: Int64 = 0,
        cacheWrite1h: Int64 = 0,
        cacheRead: Int64 = 0
    ) {
        func bounded(_ count: Int64) -> Int64 { min(max(count, 0), Self.limit) }
        self.input = bounded(input)
        self.output = bounded(output)
        self.cacheWrite5m = bounded(cacheWrite5m)
        self.cacheWrite1h = bounded(cacheWrite1h)
        self.cacheRead = bounded(cacheRead)
    }

    /// Far beyond real use, and small enough that adding counts can't
    /// overflow, whatever a damaged log or settings file says.
    static let limit: Int64 = 1_000_000_000_000_000

    /// Decoding goes through `init` too, so the limit always holds.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            input: try c.decode(Int64.self, forKey: .input),
            output: try c.decode(Int64.self, forKey: .output),
            cacheWrite5m: try c.decode(Int64.self, forKey: .cacheWrite5m),
            cacheWrite1h: try c.decode(Int64.self, forKey: .cacheWrite1h),
            cacheRead: try c.decode(Int64.self, forKey: .cacheRead)
        )
    }

    /// Nearest whole count within bounds.
    static func whole(_ value: Double) -> Int64 {
        value.isNaN ? 0 : Int64(min(max(value, 0), Double(limit)).rounded())
    }

    public static let zero = TokenCounts()

    public var total: Int64 { input + output + cacheWrite5m + cacheWrite1h + cacheRead }
    public var isZero: Bool { total == 0 }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheWrite5m: lhs.cacheWrite5m + rhs.cacheWrite5m,
            cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h,
            cacheRead: lhs.cacheRead + rhs.cacheRead
        )
    }

    public static func += (lhs: inout TokenCounts, rhs: TokenCounts) { lhs = lhs + rhs }

    /// Multiplies every bucket, rounding to whole tokens.
    public func scaled(by factor: Double) -> TokenCounts {
        guard factor.isFinite, factor > 0 else { return .zero }
        func s(_ v: Int64) -> Int64 { Self.whole(Double(v) * factor) }
        return TokenCounts(
            input: s(input), output: s(output),
            cacheWrite5m: s(cacheWrite5m), cacheWrite1h: s(cacheWrite1h),
            cacheRead: s(cacheRead)
        )
    }
}

/// Prices in **USD per million tokens**.
public struct TokenRates: Codable, Hashable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double

    public init(input: Double, output: Double, cacheWrite5m: Double, cacheWrite1h: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    /// Rates following the common convention: 5-minute cache writes at 1.25×
    /// input, 1-hour writes at 2×, reads at `cacheReadMultiplier`× input.
    public static func standard(input: Double, output: Double, cacheReadMultiplier: Double = 0.1) -> TokenRates {
        TokenRates(
            input: input,
            output: output,
            cacheWrite5m: input * 1.25,
            cacheWrite1h: input * 2,
            cacheRead: input * cacheReadMultiplier
        )
    }

    public static let zero = TokenRates(input: 0, output: 0, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0)

    /// USD cost of `tokens` at these rates.
    public func cost(of tokens: TokenCounts) -> Double {
        let perToken = 1.0 / 1_000_000
        return (Double(tokens.input) * input
            + Double(tokens.output) * output
            + Double(tokens.cacheWrite5m) * cacheWrite5m
            + Double(tokens.cacheWrite1h) * cacheWrite1h
            + Double(tokens.cacheRead) * cacheRead) * perToken
    }

    public func scaled(by factor: Double) -> TokenRates {
        TokenRates(
            input: input * factor, output: output * factor,
            cacheWrite5m: cacheWrite5m * factor, cacheWrite1h: cacheWrite1h * factor,
            cacheRead: cacheRead * factor
        )
    }

    /// Clamps every rate into a sane range so a corrupt settings file can never
    /// produce NaN, negative, or absurd numbers in the UI.
    public func sanitized() -> TokenRates {
        func c(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 10_000) : 0 }
        return TokenRates(
            input: c(input), output: c(output),
            cacheWrite5m: c(cacheWrite5m), cacheWrite1h: c(cacheWrite1h),
            cacheRead: c(cacheRead)
        )
    }
}
