import Foundation

/// Turns the working directory in a log line into a project name, using text
/// alone. It never looks at the folders themselves, which would make macOS
/// ask for access to Documents.
public enum ProjectNaming {
    /// - Parameters:
    ///   - cwd: working directory of the message. It follows `cd`, so it can
    ///     be deep inside the project.
    ///   - sessionFolder: Claude Code's folder for the session, named after
    ///     the directory it started in with every symbol turned into "-".
    public static func name(cwd: String?, sessionFolder: String?, home: String = NSHomeDirectory()) -> String? {
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        if cwd.hasPrefix(home + "/.") {
            // Tools that run agents from their own hidden folder, e.g.
            // ~/.claude-mem/observer-sessions → "claude-mem".
            let hidden = cwd.dropFirst(home.count + 2).prefix { $0 != "/" }
            return hidden.isEmpty ? nil : "\(hidden) (background)"
        }
        var path = cwd
        if let sessionFolder { path = ancestor(of: path, encodedAs: sessionFolder) ?? path }
        // Worktrees and scratch folders (.claude/worktrees/x, .scratch/y)
        // belong to the project around them.
        if let hidden = path.range(of: "/."), hidden.lowerBound > path.startIndex {
            path = String(path[..<hidden.lowerBound])
        }
        if path == home { return "Home folder" }
        return path.split(separator: "/").last.map(String.init)
    }

    /// The closest directory at or above `path` whose encoded form is `folder`.
    static func ancestor(of path: String, encodedAs folder: String) -> String? {
        var candidate = path
        while !candidate.isEmpty {
            if encode(candidate) == folder { return candidate }
            guard let slash = candidate.lastIndex(of: "/") else { return nil }
            candidate = String(candidate[..<slash])
        }
        return nil
    }

    static func encode(_ path: String) -> String {
        String(path.utf16.map { unit -> Character in
            guard let scalar = Unicode.Scalar(unit), scalar.isASCII, scalar.properties.isAlphabetic || (48...57).contains(unit) else { return "-" }
            return Character(scalar)
        })
    }
}
