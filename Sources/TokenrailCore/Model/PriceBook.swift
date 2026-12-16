import Foundation

/// Built-in list prices for models whose rates are published.
///
/// Anthropic first-party API rates, USD per million tokens. Models not listed
/// here fall back to the rates configured on their tracker, which the user can
/// edit in Settings → Token costs.
public enum PriceBook {
    private struct Entry: Sendable {
        let prefix: String
        let rates: TokenRates
    }

    private static func r(_ i: Double, _ o: Double, w5 w5m: Double, w1 w1h: Double, read: Double) -> TokenRates {
        TokenRates(input: i, output: o, cacheWrite5m: w5m, cacheWrite1h: w1h, cacheRead: read)
    }

    /// Longest prefixes first: `claude-opus-5-5` must win over `claude-opus-5`.
    private static let entries: [Entry] = {
        let list: [Entry] = [
            Entry(prefix: "claude-fable-5-2", rates: r(8, 40, w5: 10, w1: 16, read: 0.20)),
            Entry(prefix: "claude-mythos-5-2", rates: r(8, 40, w5: 10, w1: 16, read: 0.20)),
            Entry(prefix: "claude-fable-5-1", rates: r(10, 50, w5: 12.5, w1: 20, read: 0.25)),
            Entry(prefix: "claude-mythos-5-1", rates: r(10, 50, w5: 12.5, w1: 20, read: 0.25)),
            Entry(prefix: "claude-fable-5", rates: r(10, 50, w5: 12.5, w1: 20, read: 1.0)),
            Entry(prefix: "claude-mythos-5", rates: r(10, 50, w5: 12.5, w1: 20, read: 1.0)),
            Entry(prefix: "claude-opus-5-5", rates: r(4, 20, w5: 5, w1: 8, read: 0.20)),
            Entry(prefix: "claude-opus-5", rates: .standard(input: 5, output: 25)),
            Entry(prefix: "claude-opus-4-8", rates: .standard(input: 5, output: 25)),
            Entry(prefix: "claude-opus-4-7", rates: .standard(input: 5, output: 25)),
            Entry(prefix: "claude-opus-4-6", rates: .standard(input: 5, output: 25)),
            Entry(prefix: "claude-opus-4-5", rates: .standard(input: 5, output: 25)),
            Entry(prefix: "claude-opus-4", rates: .standard(input: 15, output: 75)),
            Entry(prefix: "claude-sonnet-5-5", rates: r(2, 10, w5: 2.5, w1: 4, read: 0.10)),
            Entry(prefix: "claude-sonnet-5", rates: .standard(input: 2, output: 10)),
            Entry(prefix: "claude-sonnet-4", rates: .standard(input: 3, output: 15)),
            Entry(prefix: "claude-haiku-5-5", rates: .standard(input: 0.10, output: 0.50)),
            Entry(prefix: "claude-haiku-4-5", rates: .standard(input: 1, output: 5)),
        ]
        return list.sorted { $0.prefix.count > $1.prefix.count }
    }()

    /// Published rates for `modelID`, or `nil` when the model is unknown.
    public static func rates(forModel modelID: String) -> TokenRates? {
        let id = modelID.lowercased()
        return entries.first { id.hasPrefix($0.prefix) }?.rates
    }
}
