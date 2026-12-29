import Foundation

/// Published API list prices, USD per million tokens, checked on 2026-12-29:
/// https://platform.claude.com/docs/en/about-claude/pricing
/// https://developers.openai.com/api/docs/pricing
///
/// Models not listed here fall back to the rates configured on their tracker,
/// which can be edited in Settings → Token costs.
public enum PriceBook {
    /// Some requests cost more than the model's normal price. Logs only show
    /// that per request, so the parser marks those on the model id, after a
    /// `+`, which never occurs in real ids.
    enum Surcharge: String {
        /// Claude's fast mode: twice the price.
        case fast
        /// A prompt over the model's long-context threshold.
        case long
    }

    private struct Entry: Sendable {
        var rates: TokenRates
        /// Prompts over this many tokens are billed at `longRates` throughout.
        var longThreshold = Int64.max
        var longRates: TokenRates?
    }

    private static func claude(_ input: Double, _ output: Double, read: Double) -> Entry {
        Entry(rates: TokenRates(input: input, output: output, cacheWrite5m: input * 1.25, cacheWrite1h: input * 2, cacheRead: read))
    }

    /// Cache writes are billed from GPT-5.6 on. Long prompts cost twice the
    /// input price and half as much again for output, from GPT-5.4 on.
    private static func gpt(_ input: Double, _ output: Double, read: Double, writes: Bool = true, long: Bool = true) -> Entry {
        let rates = TokenRates(
            input: input, output: output, cacheWrite5m: writes ? input * 1.25 : input,
            cacheWrite1h: writes ? input * 2.5 : input, cacheRead: read
        )
        guard long else { return Entry(rates: rates) }
        var longRates = rates.scaled(by: 2)
        longRates.output = output * 1.5
        return Entry(rates: rates, longThreshold: 272_000, longRates: longRates)
    }

    private static let entries: [String: Entry] = {
        var haiku = claude(0.10, 0.50, read: 0.01)
        haiku.longThreshold = 100_000
        haiku.longRates = claude(0.50, 2.50, read: 0.05).rates
        return [
            "claude-fable-5-2": claude(8, 40, read: 0.20),
            "claude-mythos-5-2": claude(8, 40, read: 0.20),
            "claude-fable-5-1": claude(10, 50, read: 0.25),
            "claude-mythos-5-1": claude(10, 50, read: 0.25),
            "claude-fable-5": claude(10, 50, read: 1),
            "claude-mythos-5": claude(10, 50, read: 1),
            "claude-opus-5-6": claude(4, 20, read: 0.20),
            "claude-opus-5-5": claude(4, 20, read: 0.20),
            "claude-opus-5": claude(5, 25, read: 0.50),
            "claude-opus-4-8": claude(5, 25, read: 0.50),
            "claude-opus-4-7": claude(5, 25, read: 0.50),
            "claude-opus-4-6": claude(5, 25, read: 0.50),
            "claude-opus-4-5": claude(5, 25, read: 0.50),
            "claude-opus-4-1": claude(15, 75, read: 1.50),
            "claude-opus-4": claude(15, 75, read: 1.50),
            "claude-sonnet-5-6": claude(2, 10, read: 0.10),
            "claude-sonnet-5-5": claude(2, 10, read: 0.10),
            "claude-sonnet-5": claude(2, 10, read: 0.20),
            "claude-sonnet-4-6": claude(3, 15, read: 0.30),
            "claude-sonnet-4-5": claude(3, 15, read: 0.30),
            "claude-sonnet-4": claude(3, 15, read: 0.30),
            "claude-haiku-5-5": haiku,
            "claude-haiku-4-5": claude(1, 5, read: 0.10),
            "gpt-6.3-astra": gpt(8, 40, read: 0.40),
            "gpt-6.2-astra": gpt(8, 40, read: 0.40),
            "gpt-6-astra": gpt(10, 50, read: 1),
            "gpt-6.2-sol": gpt(2, 10, read: 0.10),
            "gpt-6.1-sol": gpt(2, 10, read: 0.10),
            "gpt-6-sol": gpt(2, 10, read: 0.20),
            "gpt-6.1-terra": gpt(1, 5, read: 0.05),
            "gpt-6-luna": gpt(0.10, 0.50, read: 0.01),
            "gpt-5.6-sol": gpt(5, 30, read: 0.50),
            "gpt-5.6-terra": gpt(2, 12, read: 0.20),
            "gpt-5.6-luna": gpt(0.20, 1.20, read: 0.02),
            "gpt-5.5": gpt(5, 30, read: 0.50, writes: false),
            "gpt-5.4": gpt(2.5, 15, read: 0.25, writes: false),
            "gpt-5.5-pro": gpt(30, 180, read: 30, writes: false),
            "gpt-5.4-pro": gpt(30, 180, read: 30, writes: false),
            "gpt-5.2-pro": gpt(21, 168, read: 21, writes: false, long: false),
            "gpt-5.4-mini": gpt(0.75, 4.5, read: 0.075, writes: false, long: false),
            "gpt-5.4-nano": gpt(0.20, 1.25, read: 0.02, writes: false, long: false),
            "gpt-5.3-codex": gpt(1.75, 14, read: 0.175, writes: false, long: false),
            "gpt-5.2": gpt(1.75, 14, read: 0.175, writes: false, long: false),
            "gpt-5.1": gpt(1.25, 10, read: 0.125, writes: false, long: false),
        ]
    }()

    /// Published rates for `modelID`, or `nil` when the model is unknown.
    public static func rates(forModel modelID: String) -> TokenRates? {
        let parts = modelID.split(separator: "+")
        guard let model = parts.first, let entry = entry(String(model)) else { return nil }
        let surcharges = Set(parts.dropFirst().compactMap { Surcharge(rawValue: String($0)) })
        let rates = surcharges.contains(.long) ? entry.longRates ?? entry.rates : entry.rates
        return surcharges.contains(.fast) ? rates.scaled(by: 2) : rates
    }

    /// `modelID` marked with whatever makes this request cost more.
    static func pricedID(_ modelID: String, promptTokens: Int64, isFast: Bool = false) -> String {
        var id = modelID
        if isFast { id += "+\(Surcharge.fast.rawValue)" }
        if let entry = entry(modelID), promptTokens > entry.longThreshold { id += "+\(Surcharge.long.rawValue)" }
        return id
    }

    /// The id without those marks.
    static func plainID(_ modelID: String) -> String {
        modelID.firstIndex(of: "+").map { String(modelID[..<$0]) } ?? modelID
    }

    /// An exact id or a dated snapshot of it. A mere prefix isn't enough:
    /// `claude-opus-5-7` isn't priced like `claude-opus-5`.
    private static func entry(_ modelID: String) -> Entry? {
        let id = modelID.lowercased()
        if let exact = entries[id] { return exact }
        guard let date = id.firstMatch(of: /[-@](\d{8}|\d{4}-\d{2}-\d{2}|latest)$/) else { return nil }
        return entries[String(id[..<date.range.lowerBound])]
    }
}
