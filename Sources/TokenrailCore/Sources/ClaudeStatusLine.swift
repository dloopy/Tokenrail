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
                resetsAt: (window["resets_at"] as? NSNumber)?.doubleValue,
                observedAt: now.timeIntervalSince1970, isSpend: key == "spend_limit"
            )
        }
        return windows.isEmpty ? nil : PlanLimits(windows: windows)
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
    /// status line.
    public static func runTap(input: FileHandle = .standardInput, to url: URL = limitsURL()) {
        guard let data = (try? input.read(upToCount: 1 << 20)) ?? nil else { return }
        record(payload: data, to: url)
    }

    /// Merges a payload's limits into the saved ones. A payload without any
    /// (a fresh session) changes nothing.
    ///
    /// Every open session refreshes its status line, and one that has been
    /// idle for hours re-sends the numbers of its last reply. Only a report
    /// that moves something is news; the rest doesn't even count as a sighting.
    static func record(payload: Data, to url: URL, now: Date = Date()) {
        guard let report = limits(fromPayload: payload, now: now) else { return }
        guard let saved = load(from: url)?.usable(at: now) else { return save(report, to: url) }
        let merged = saved.merging(report)
        let isNews = merged.windows.contains { window in
            !saved.windows.contains { $0.repeats(window) }
        }
        if isNews { save(merged, to: url) }
    }

    static func save(_ limits: PlanLimits, to url: URL) {
        guard let data = try? JSONEncoder().encode(limits) else { return }
        try? SecureFile.write(data, to: url)
    }

    public static func load(from url: URL = limitsURL()) -> PlanLimits? {
        SecureFile.read(url, limit: 64 * 1024).flatMap { try? JSONDecoder().decode(PlanLimits.self, from: $0) }
    }

    /// The numbers stop being updated once the tap is gone.
    static func forget(at url: URL = limitsURL()) { try? FileManager.default.removeItem(at: url) }
}

// MARK: - Installer

/// Wraps the `statusLine.command` in Claude Code's settings so the tap sees
/// each payload, and unwraps it again. Edits only the `statusLine` entry's
/// text span, so the rest of the file keeps its exact formatting and order.
public enum StatusLineInstaller {
    public enum Failure: Error, Equatable {
        case unreadableSettings
        case unsafeTapPath
        /// The wrapped command was changed by hand; only its author can say
        /// what should stay.
        case editedCommand
    }

    static let marker = "# tokenrail:statusline-tap v1"

    public static func defaultSettingsURL() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".claude/settings.json")
    }

    static func isInstalled(settings text: String) -> Bool {
        statusLineCommand(in: text)?.contains(marker) ?? false
    }

    /// The status line command with the tap in front.
    /// - Parameter originalEntry: the exact JSON text of the previous
    ///   `statusLine` entry. It travels in the marker, a shell comment, so
    ///   that uninstalling can put back the very same bytes.
    static func wrap(_ original: String?, originalEntry: String? = nil, tapPath: String) -> String {
        let tap = invocation(tapPath)
        let stored = originalEntry.map { " \(entryTag)\(Data($0.utf8).base64EncodedString())" } ?? ""
        guard let original, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "\(tap) >/dev/null 2>&1\n\(marker) \(noPrevious)\(stored)"
        }
        // The tap runs in the background so it never slows the status line;
        // the original runs in a brace group on its own lines, so a trailing
        // comment in it can't swallow the closing brace.
        return """
        i=$(cat); printf '%s' "$i" | \(tap) >/dev/null 2>&1 &
        printf '%s' "$i" | {
        \(original)
        }
        \(marker)\(stored)
        """
    }

    private static let noPrevious = "(no previous status line)"
    private static let entryTag = "entry:"

    private static func invocation(_ tapPath: String) -> String { "'\(tapPath)' --claude-statusline-tap" }

    /// The last line, if that's where the marker is.
    private static func markerLine(_ command: String) -> Substring? {
        command.split(separator: "\n", omittingEmptySubsequences: false).last.flatMap { $0.hasPrefix(marker) ? $0 : nil }
    }

    /// The original command, or `nil` inside if there was none.
    static func unwrap(_ command: String) throws -> String? {
        guard let last = markerLine(command) else { throw Failure.editedCommand }
        if last.dropFirst(marker.count).hasPrefix(" \(noPrevious)") { return nil }
        let body = command.dropLast(last.count)
        let open = "printf '%s' \"$i\" | {\n", close = "\n}\n"
        guard let start = body.range(of: open), body.hasSuffix(close),
              let end = body.range(of: close, options: .backwards), start.upperBound <= end.lowerBound
        else { throw Failure.editedCommand }
        return String(body[start.upperBound..<end.lowerBound])
    }

    /// The previous `statusLine` JSON kept by `wrap`.
    private static func storedEntry(_ command: String) -> String? {
        guard let word = markerLine(command)?.split(separator: " ").last, word.hasPrefix(entryTag),
              let data = Data(base64Encoded: String(word.dropFirst(entryTag.count)))
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func install(settings text: String, tapPath: String) throws -> String {
        guard isSafe(tapPath) else { throw Failure.unsafeTapPath }
        if let command = statusLineCommand(in: text), command.contains(marker) {
            if command.contains(invocation(tapPath)) { return text }
            // Installed by a copy of the app that lived somewhere else.
            return try install(settings: uninstall(settings: text), tapPath: tapPath)
        }
        guard let root = topLevel(text) else { throw Failure.unreadableSettings }
        var entry: String?
        if let span = root["statusLine"] { entry = String(text[span]) }
        return try replacing(key: "statusLine", in: text, root: root, with: render(wrapped(entry, tapPath: tapPath)))
    }

    /// The `statusLine` object to install in place of `entry`.
    private static func wrapped(_ entry: String?, tapPath: String) throws -> [String: Any] {
        var object: [String: Any] = [:]
        if let entry {
            guard let existing = Self.object(entry) else { throw Failure.unreadableSettings }
            object = existing
        }
        object["command"] = wrap(object["command"] as? String, originalEntry: entry, tapPath: tapPath)
        object["type"] = "command"
        if object["refreshInterval"] == nil { object["refreshInterval"] = 30 }
        return object
    }

    public static func uninstall(settings text: String) throws -> String {
        guard let root = topLevel(text) else { throw Failure.unreadableSettings }
        guard let span = root["statusLine"], var object = object(String(text[span])),
              let command = object["command"] as? String, command.contains(marker)
        else { return text }

        let original = try unwrap(command)
        if let entry = storedEntry(command), var previous = Self.object(entry), previous["command"] as? String == original {
            // Untouched since we installed it: put back the exact text.
            // Otherwise keep the later changes to its other settings.
            if previous["type"] == nil { previous["type"] = "command" }
            if previous["refreshInterval"] == nil { previous["refreshInterval"] = 30 }
            previous["command"] = command
            if NSDictionary(dictionary: previous) == NSDictionary(dictionary: object) {
                return try replacing(key: "statusLine", in: text, root: root, with: entry)
            }
        }
        guard let original else { return try removing(key: "statusLine", from: text, root: root) }
        object["command"] = original
        return try replacing(key: "statusLine", in: text, root: root, with: render(object))
    }

    static func statusLineCommand(in text: String) -> String? {
        topLevel(text)?["statusLine"].flatMap { object(String(text[$0])) }?["command"] as? String
    }

    private static func object(_ json: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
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
        defer { if !install { forgetIfRemoved(settingsURL: settingsURL, support: support) } }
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
    }

    /// Once the tap is gone, by "Disconnect" or by hand, the copy of the
    /// settings has no use (and can hold API keys), and the limits it saved
    /// stop being updated.
    public static func forgetIfRemoved(settingsURL: URL = defaultSettingsURL(), support: URL = SecureFile.supportDirectory()) {
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            guard let text = try? String(contentsOf: settingsURL, encoding: .utf8), topLevel(text) != nil,
                  !isInstalled(settings: text)
            else { return }
        }
        try? FileManager.default.removeItem(at: support.appending(path: "claude-settings-backup.json"))
        ClaudeStatusLine.forget(at: ClaudeStatusLine.limitsURL(support: support))
    }

    /// `false` too when the tap points at a copy of the app that's gone, so
    /// that Settings offers to connect it again.
    public static func isWorking(settingsURL: URL = defaultSettingsURL()) -> Bool {
        guard let text = try? String(contentsOf: settingsURL, encoding: .utf8),
              let command = statusLineCommand(in: text), command.contains(marker),
              let flag = command.range(of: "' --claude-statusline-tap"),
              let quote = command[..<flag.lowerBound].lastIndex(of: "'")
        else { return false }
        return FileManager.default.isExecutableFile(atPath: String(command[command.index(after: quote)..<flag.lowerBound]))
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

    /// Replaces or inserts one top-level entry. An inserted one goes right
    /// after the last value, leaving all other text as it was.
    static func replacing(key: String, in text: String, root: [String: Range<String.Index>], with json: String) throws -> String {
        if let span = root[key] { return text.replacingCharacters(in: span, with: json) }
        if let last = root.values.map(\.upperBound).max() {
            return text.replacingCharacters(in: last..<last, with: ",\n  \"\(key)\": \(json)")
        }
        guard let open = text.firstIndex(of: "{").map(text.index(after:)) else { throw Failure.unreadableSettings }
        // `{}` gets a line of its own; other empty objects keep their space.
        return text.replacingCharacters(in: open..<open, with: "\n  \"\(key)\": \(json)")
    }

    /// The reverse of an insertion: takes out `"key": value`, the space before
    /// it, and the comma that set it apart.
    static func removing(key: String, from text: String, root: [String: Range<String.Index>]) throws -> String {
        guard let span = root[key] else { return text }
        let utf8 = text.utf8
        let isSpace: (UInt8) -> Bool = { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
        guard let endQuote = utf8[..<span.lowerBound].lastIndex(of: 0x22),
              let startQuote = utf8[..<endQuote].lastIndex(of: 0x22),
              let before = utf8[..<startQuote].lastIndex(where: { !isSpace($0) })
        else { throw Failure.unreadableSettings }
        if utf8[before] == 0x2C { return text.replacingCharacters(in: before..<span.upperBound, with: "") }
        let start = utf8.index(after: before)
        if let next = utf8[span.upperBound...].firstIndex(where: { !isSpace($0) }), utf8[next] == 0x2C {
            return text.replacingCharacters(in: startQuote..<(utf8[utf8.index(after: next)...].firstIndex { !isSpace($0) } ?? next), with: "")
        }
        return text.replacingCharacters(in: start..<span.upperBound, with: "")
    }
}
