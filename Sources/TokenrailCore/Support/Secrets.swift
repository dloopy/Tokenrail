import Foundation

/// Identifiers for credentials the app may hold. Values live only in the
/// macOS Keychain, never in the settings file, logs, or memory longer than a
/// request needs them.
public enum SecretKey: String, CaseIterable, Sendable {
    case anthropicAdmin = "anthropic-admin-key"
    case openAIAdmin = "openai-admin-key"

    public var label: String {
        switch self {
        case .anthropicAdmin: "Anthropic Admin key"
        case .openAIAdmin: "OpenAI Admin key"
        }
    }

    public var expectedPrefix: String {
        switch self {
        case .anthropicAdmin: "sk-ant-admin"
        case .openAIAdmin: "sk-admin-"
        }
    }

    /// Validates shape before anything is stored or sent. Rejects whitespace,
    /// control characters, wrong prefixes and implausible lengths, which also
    /// prevents header injection through the key field.
    public func validate(_ candidate: String) -> String? {
        let key = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix(expectedPrefix) else { return nil }
        guard (24...512).contains(key.count) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard key.unicodeScalars.allSatisfy({ allowed.contains($0) && $0.isASCII }) else { return nil }
        return key
    }

    /// "sk-ant-admin…3f9a": enough to recognise a key, useless to an attacker.
    public static func redacted(_ key: String) -> String {
        guard key.count > 8 else { return "••••" }
        return String(key.prefix(6)) + "…" + String(key.suffix(4))
    }
}

public protocol SecretStore: Sendable {
    /// How a stored key is shown, or `nil` when there is none. Never needs
    /// the key itself, so it can't cause a Keychain prompt.
    func hint(_ key: SecretKey) -> String?
    func read(_ key: SecretKey) throws -> String?
    func write(_ value: String, for key: SecretKey) throws
    func delete(_ key: SecretKey) throws
}

/// In-memory store for tests and previews.
public final class EphemeralSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretKey: String] = [:]

    public init(_ initial: [SecretKey: String] = [:]) { values = initial }

    public func hint(_ key: SecretKey) -> String? { lock.withLock { values[key].map(SecretKey.redacted) } }
    public func read(_ key: SecretKey) throws -> String? { lock.withLock { values[key] } }
    public func write(_ value: String, for key: SecretKey) throws { lock.withLock { values[key] = value } }
    public func delete(_ key: SecretKey) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}
