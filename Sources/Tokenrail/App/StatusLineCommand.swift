import Foundation
import TokenrailCore

/// CLI for the Claude Code status line tap (the same switch lives in
/// Settings → Sources).
enum StatusLineCommand {
    /// The installed app if present, so the tap survives rebuilds of a dev
    /// checkout; otherwise this executable.
    static var tapPath: String {
        let installed = "/Applications/Tokenrail.app/Contents/MacOS/Tokenrail"
        if FileManager.default.isExecutableFile(atPath: installed) { return installed }
        return Bundle.main.executablePath ?? CommandLine.arguments[0]
    }

    static func run(_ action: String) -> Int32 {
        do {
            switch action {
            case "install":
                try StatusLineInstaller.apply(install: true, tapPath: tapPath)
                print("Claude Code status line tap installed. Limits appear after Claude's next reply.")
            case "uninstall":
                try StatusLineInstaller.apply(install: false, tapPath: tapPath)
                print("Claude Code status line restored.")
            default:
                print(StatusLineInstaller.isInstalled() ? "installed" : "not installed")
                if let limits = ClaudeStatusLine.load() {
                    for quota in limits.quotas(now: Date()) {
                        print("  \(quota.label): \(Int((quota.usedFraction * 100).rounded()))%")
                    }
                }
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("Couldn't update ~/.claude/settings.json (\(error)). Nothing was changed.\n".utf8))
            return 1
        }
    }
}
