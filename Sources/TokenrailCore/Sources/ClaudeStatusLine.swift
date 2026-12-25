import Foundation

// Claude Code keeps your subscription's 5-hour and weekly limits to itself:
// they never reach the transcripts. It does hand them to your status line
// command on every refresh, as `rate_limits` in the JSON on stdin. So
// Tokenrail installs a "tap" in front of your status line: it copies just
// those numbers into a private file and passes the payload on to your own
// command untouched.

public enum ClaudeStatusLine {
    /// Where the tap leaves the latest limits for the app.
    public static func limitsURL(support: URL = SecureFile.supportDirectory()) -> URL {
        support.appending(path: "claude-plan-limits.json")
    }

    // MARK: Payload

    /// Extracts plan limits from a status line payload. Returns `nil` when
    /// there are none (API-key users, or before the session's first reply).
    /// Only numbers are read; the rest of the payload is ignored.
    public static func limits(fromPayload data: Data, now: Date = Date()) -> PlanLimits? {
        guard data.count <= 1 << 20,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = root["rate_limits"] as? [String: Any]
        else { return nil }

        let windows: [PlanLimits.Window] = [("five_hour", 300), ("seven_day", 10_080), ("spend_limit", nil)].compactMap { key, minutes in
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percentage"] as? NSNumber)?.doubleValue, used.isFinite
            else { return nil }
            let span = minutes ?? spendPeriodMinutes(window["period"] as? String)
            return PlanLimits.Window(
                usedPercent: used, windowMinutes: span,
                resetsAt: (window["resets_at"] as? NSNumber)?.doubleValue
            )
        }
        guard !windows.isEmpty else { return nil }
        return PlanLimits(observedAt: now.timeIntervalSince1970, windows: windows, planType: nil)
    }

    static func spendPeriodMinutes(_ period: String?) -> Int {
        switch period {
        case "daily": 1_440
        case "weekly": 10_080
        default: 43_200
        }
    }

    /// `Tokenrail --claude-statusline-tap`: reads the payload on stdin and
    /// saves the limits, if any. Never prints, so it can't disturb the
    /// status line, and leaves the previous file alone when a payload has no
    /// limits (e.g. a fresh session).
    public static func runTap(input: FileHandle = .standardInput, to url: URL = limitsURL()) {
        let data = (try? input.read(upToCount: 1 << 20)) ?? nil
        guard let data, let limits = limits(fromPayload: data) else { return }
        save(limits, to: url)
    }

    public static func save(_ limits: PlanLimits, to url: URL) {
        guard let data = try? JSONEncoder().encode(limits) else { return }
        try? SecureFile.write(data, to: url)
    }

    public static func load(from url: URL = limitsURL()) -> PlanLimits? {
        guard let data = try? Data(contentsOf: url), data.count < 64 * 1024 else { return nil }
        return try? JSONDecoder().decode(PlanLimits.self, from: data)
    }
}

// MARK: - Installer

/// Wraps the `statusLine.command` in Claude Code's settings so the tap sees
/// each payload, and unwraps it again. Edits only the `statusLine` entry's
/// text span, so the rest of the file keeps its exact formatting and order.
public enum StatusLineInstaller {
    public enum Failure: Error, Equatable {
        case unreadableSettings
        case unsafeTapPath
    }

    static let marker = "# tokenrail:statusline-tap v1"

    public static func defaultSettingsURL() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude/settings.json")
    }

    public static func isInstalled(settings text: String) -> Bool {
        statusLineCommand(in: text)?.contains(marker) ?? false
    }

    /// The status line command with the tap in front.
    static func wrap(_ original: String?, tapPath: String) -> String {
        let tap = "'\(tapPath)' --claude-statusline-tap"
        guard let original, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "\(tap) >/dev/null 2>&1\n\(marker) (no previous status line)"
        }
        // The tap runs in the background so it never slows the status line;
        // the original runs in a brace group on its own lines, so a trailing
        // comment in it can't swallow the closing brace.
        return """
        i=$(cat); printf '%s' "$i" | \(tap) >/dev/null 2>&1 &
        printf '%s' "$i" | {
        \(original)
        }
        \(marker)
        """
    }

    /// The original command, or `nil` if there was none.
    static func unwrap(_ command: String) -> String?? {
        guard command.contains(marker) else { return .none }
        if command.hasSuffix("\(marker) (no previous status line)") { return .some(nil) }
        let open = "printf '%s' \"$i\" | {\n"
        let close = "\n}\n\(marker)"
        guard let start = command.range(of: open), let end = command.range(of: close, options: .backwards),
              start.upperBound <= end.lowerBound
        else { return .none }
        return .some(String(command[start.upperBound..<end.lowerBound]))
    }

    public static func install(settings text: String, tapPath: String) throws -> String {
        guard isSafe(tapPath) else { throw Failure.unsafeTapPath }
        guard let root = topLevel(text) else { throw Failure.unreadableSettings }
        var object: [String: Any] = ["type": "command"]
        if let span = root["statusLine"] {
            guard let existing = try? JSONSerialization.jsonObject(with: Data(text.utf8[span].map { $0 })) as? [String: Any]
            else { throw Failure.unreadableSettings }
            object = existing
        }
        let current = object["command"] as? String
        if let current, current.contains(marker) { return text } // already installed
        object["type"] = "command"
        object["command"] = wrap(current, tapPath: tapPath)
        if object["refreshInterval"] == nil { object["refreshInterval"] = 30 }
        return try replacing(key: "statusLine", in: text, root: root, with: object)
    }

    public static func uninstall(settings text: String) throws -> String {
        guard let root = topLevel(text) else { throw Failure.unreadableSettings }
        guard let span = root["statusLine"],
              var object = try? JSONSerialization.jsonObject(with: Data(text.utf8[span].map { $0 })) as? [String: Any],
              let command = object["command"] as? String,
              case .some(let original) = unwrap(command)
        else { return text }
        guard let original else { return try replacing(key: "statusLine", in: text, root: root, with: nil) }
        object["command"] = original
        return try replacing(key: "statusLine", in: text, root: root, with: object)
    }

    static func statusLineCommand(in text: String) -> String? {
        guard let span = topLevel(text)?["statusLine"],
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8[span].map { $0 })) as? [String: Any]
        else { return nil }
        return object["command"] as? String
    }

    /// Paths go inside single quotes in a shell command: no quotes, no
    /// control characters.
    static func isSafe(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("'") && !path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    // MARK: File operations

    /// Installs or removes the tap in `~/.claude/settings.json`, keeping a
    /// copy of the previous file in Tokenrail's private folder while the tap
    /// is installed. Not next to the original: the file can hold API keys and
    /// may live in a dotfiles repo.
    public static func apply(
        install: Bool, tapPath: String, settingsURL: URL = defaultSettingsURL(),
        support: URL = SecureFile.supportDirectory()
    ) throws {
        let backup = support.appending(path: "claude-settings-backup.json")
        let fm = FileManager.default
        // People keep this file in a dotfiles repo: edit the real file, not the link.
        let settingsURL = settingsURL.resolvingSymlinksInPath()
        let exists = fm.fileExists(atPath: settingsURL.path)
        let text = exists ? (try? String(contentsOf: settingsURL, encoding: .utf8)) : "{}\n"
        guard let text else { throw Failure.unreadableSettings }
        let updated = install ? try self.install(settings: text, tapPath: tapPath) : try uninstall(settings: text)
        guard updated != text else { return }
        guard (try? JSONSerialization.jsonObject(with: Data(updated.utf8))) != nil else { throw Failure.unreadableSettings }

        if exists {
            if install { try SecureFile.write(Data(text.utf8), to: backup) }
        } else {
            try fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        // This file can hold API keys, so keep its permissions exactly (0600 if new).
        let permissions = (try? fm.attributesOfItem(atPath: settingsURL.path)[.posixPermissions]) as? NSNumber
        try SecureFile.replace(settingsURL, with: Data(updated.utf8), permissions: permissions?.intValue ?? 0o600)
        if !install { try? fm.removeItem(at: backup) }
    }

    public static func isInstalled(settingsURL: URL = defaultSettingsURL()) -> Bool {
        guard let text = try? String(contentsOf: settingsURL, encoding: .utf8) else { return false }
        return isInstalled(settings: text)
    }

    // MARK: Minimal JSON span scanning

    /// Byte ranges of each top-level value, keyed by name. `nil` if the text
    /// isn't a JSON object.
    static func topLevel(_ text: String) -> [String: Range<String.UTF8View.Index>]? {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any] else { return nil }
        let bytes = Array(text.utf8)
        var spans: [String: Range<Int>] = [:]
        var i = 0
        func skipSpace() { while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 } }
        func skipString() { // at opening quote
            i += 1
            while i < bytes.count {
                if bytes[i] == 0x5C { i += 2; continue }
                if bytes[i] == 0x22 { i += 1; return }
                i += 1
            }
        }
        func skipValue() {
            skipSpace()
            guard i < bytes.count else { return }
            switch bytes[i] {
            case 0x22: skipString()
            case 0x7B, 0x5B:
                var depth = 0
                while i < bytes.count {
                    switch bytes[i] {
                    case 0x22: skipString(); continue
                    case 0x7B, 0x5B: depth += 1
                    case 0x7D, 0x5D:
                        depth -= 1
                        if depth == 0 { i += 1; return }
                    default: break
                    }
                    i += 1
                }
            default:
                while i < bytes.count, ![0x2C, 0x7D, 0x5D, 0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
            }
        }
        skipSpace()
        guard i < bytes.count, bytes[i] == 0x7B else { return nil }
        i += 1
        while i < bytes.count {
            skipSpace()
            if bytes[i] == 0x7D { break }
            if bytes[i] == 0x2C { i += 1; continue }
            guard bytes[i] == 0x22 else { return nil }
            let keyStart = i
            skipString()
            guard let key = try? JSONSerialization.jsonObject(with: Data(bytes[keyStart..<i]), options: .fragmentsAllowed) as? String else { return nil }
            skipSpace()
            guard i < bytes.count, bytes[i] == 0x3A else { return nil }
            i += 1
            skipSpace()
            let valueStart = i
            skipValue()
            spans[key] = valueStart..<i
        }
        let utf8 = text.utf8
        return spans.mapValues { utf8.index(utf8.startIndex, offsetBy: $0.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: $0.upperBound) }
    }

    /// `{ "type": …, "command": …, other keys sorted }` in the same style
    /// Claude Code writes (two-space indent, `"key": value`), nested one level.
    static func render(_ object: [String: Any]) throws -> String {
        let order = ["type", "command"].filter { object[$0] != nil } + object.keys.filter { $0 != "type" && $0 != "command" }.sorted()
        let entries = try order.map { key -> String in
            let name = String(decoding: try JSONSerialization.data(withJSONObject: key, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
            let value = String(decoding: try JSONSerialization.data(withJSONObject: object[key]!, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
            return "    \(name): \(value)"
        }
        return "{\n" + entries.joined(separator: ",\n") + "\n  }"
    }

    /// Replaces (or inserts, or with `nil` removes) one top-level entry.
    static func replacing(key: String, in text: String, root: [String: Range<String.UTF8View.Index>], with object: [String: Any]?) throws -> String {
        var bytes = Array(text.utf8)
        let utf8 = text.utf8
        func offset(_ index: String.UTF8View.Index) -> Int { utf8.distance(from: utf8.startIndex, to: index) }

        guard let object else {
            guard let span = root[key] else { return text }
            // Remove `"key": value` plus one adjacent comma.
            guard let keyStart = bytes[..<offset(span.lowerBound)].lastIndex(of: 0x22).flatMap({ end in bytes[..<end].lastIndex(of: 0x22) })
            else { throw Failure.unreadableSettings }
            var start = keyStart, end = offset(span.upperBound)
            if let comma = bytes[..<start].lastIndex(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }), bytes[comma] == 0x2C {
                start = comma
            } else if let next = bytes[end...].firstIndex(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }), bytes[next] == 0x2C {
                end = next + 1
            }
            bytes.removeSubrange(start..<end)
            return String(decoding: bytes, as: UTF8.self)
        }

        let indented = try render(object)
        if let span = root[key] {
            bytes.replaceSubrange(offset(span.lowerBound)..<offset(span.upperBound), with: Array(indented.utf8))
        } else {
            guard let close = bytes.lastIndex(of: 0x7D) else { throw Failure.unreadableSettings }
            let hasEntries = !root.isEmpty
            let entry = (hasEntries ? ",\n  " : "\n  ") + "\"\(key)\": " + indented + "\n"
            // Drop trailing whitespace before the closing brace, then append.
            var insertAt = close
            while insertAt > 0, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[insertAt - 1]) { insertAt -= 1 }
            bytes.replaceSubrange(insertAt..<close, with: Array(entry.utf8))
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
