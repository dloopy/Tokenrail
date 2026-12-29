import Foundation

/// Writes app data so that only the current user can read it.
public enum SecureFile {
    /// Atomically writes `data`, keeping the parent directory at 0700 and the
    /// file at 0600. The directory belongs to this app: don't use this for
    /// files in shared folders.
    public static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try replace(url, with: data, permissions: 0o600)
    }

    /// Swaps in new contents atomically. The temporary file is created with
    /// its final permissions, so the data is never briefly readable by others.
    static func replace(_ url: URL, with data: Data, permissions: Int) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(permissions))
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            guard fchmod(descriptor, mode_t(permissions)) == 0 else { throw CocoaError(.fileWriteUnknown) }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    /// Reads a small regular file of the current user. `nil` for anything
    /// else: links, pipes, other owners' files, or more than `limit` bytes.
    static func read(_ url: URL, limit: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size <= limit, let data = try? handle.read(upToCount: limit + 1), data.count <= limit
        else { return nil }
        return data
    }

    /// `~/Library/Application Support`.
    static func applicationSupport() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
    }

    /// `~/Library/Application Support/Tokenrail`.
    public static func supportDirectory() -> URL {
        applicationSupport().appending(path: "Tokenrail", directoryHint: .isDirectory)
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
