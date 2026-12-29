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
                print(StatusLineInstaller.isWorking() ? "installed" : "not installed")
                // Claude may have been used since: this doesn't read the logs to find out.
                for quota in ClaudeStatusLine.load()?.quotas(now: Date(), lastActivity: Date()) ?? [] {
                    let seen = quota.observedAt.map { ", measured \(Format.age(of: $0))" } ?? ""
                    print("  \(quota.name): \(quota.percentText)\(seen)")
                }
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data((message(for: error) + "\n").utf8))
            return 1
        }
    }

    static func message(for error: any Error) -> String {
        switch error as? StatusLineInstaller.Failure {
        case .editedCommand: "The status line command was edited since. Take Tokenrail's lines out of ~/.claude/settings.json by hand."
        case .unsafeTapPath: "Tokenrail's own path has characters that aren't safe in a command. Move the app and try again."
        case .unreadableSettings, nil: "Couldn't update ~/.claude/settings.json. Nothing was changed."
        }
    }
}
