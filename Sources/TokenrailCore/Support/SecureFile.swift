import Foundation

/// Writes app data so that only the current user can read it.
public enum SecureFile {
    /// Atomically writes `data`, creating the parent directory with 0700 and
    /// the file with 0600 permissions.
    public static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try data.write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// `~/Library/Application Support/Tokenrail`.
    public static func supportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "Tokenrail", directoryHint: .isDirectory)
    }
}

/// Loads and saves `Preferences` as JSON. Never stores secrets.
public struct SettingsStore: Sendable {
    public let url: URL

    public init(url: URL = SecureFile.supportDirectory().appending(path: "settings.json")) {
        self.url = url
    }

    /// Missing file → defaults. Corrupt file → moved aside, then defaults.
    public func load() -> Preferences {
        guard let data = try? Data(contentsOf: url) else { return Preferences() }
        do {
            return try JSONDecoder().decode(Preferences.self, from: data).sanitized()
        } catch {
            let backup = url.deletingPathExtension().appendingPathExtension("corrupt.json")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: url, to: backup)
            return Preferences()
        }
    }

    public func save(_ settings: Preferences) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SecureFile.write(encoder.encode(settings.sanitized()), to: url)
    }
}
