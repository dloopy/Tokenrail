import Foundation

/// Turns raw model identifiers into the names people actually say.
///
///     claude-sonnet-5-5          → Claude Sonnet 5.5
///     claude-3-5-haiku-20241022  → Claude 3.5 Haiku
///     gpt-6.2-sol                → GPT-6.2 Sol
///     gemini-2.5-pro             → Gemini 2.5 Pro
public enum ModelNaming {
    public static func displayName(for modelID: String) -> String {
        let raw = PriceBook.plainID(modelID).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !raw.isEmpty else { return "Unknown model" }

        var parts = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        // Drop date snapshots such as 20241022 or 2024-08-06.
        parts.removeAll { $0.count == 8 && $0.allSatisfy(\.isNumber) }
        if parts.count >= 3, parts.suffix(3).allSatisfy({ $0.allSatisfy(\.isNumber) }),
           parts[parts.count - 3].count == 4 {
            parts.removeLast(3)
        }

        // Join runs of numeric tokens with "." (5 5 → 5.5).
        var words: [String] = []
        var numberRun: [String] = []
        func flushNumbers() {
            if !numberRun.isEmpty { words.append(numberRun.joined(separator: ".")) }
            numberRun.removeAll()
        }
        for part in parts {
            if part.first?.isNumber == true, part.allSatisfy({ $0.isNumber || $0 == "." }) {
                numberRun.append(part)
            } else {
                flushNumbers()
                words.append(part)
            }
        }
        flushNumbers()
        guard let first = words.first else { return modelID }

        if first == "gpt" {
            var result = "GPT"
            var rest = words.dropFirst()
            if let version = rest.first, version.first?.isNumber == true {
                result += "-" + version
                rest = rest.dropFirst()
            }
            return ([result] + rest.map(capitalized)).joined(separator: " ")
        }
        return words.map(capitalized).joined(separator: " ")
    }

    private static func capitalized(_ word: String) -> String {
        guard let head = word.first else { return word }
        if head.isNumber { return word }
        return head.uppercased() + word.dropFirst()
    }
}
