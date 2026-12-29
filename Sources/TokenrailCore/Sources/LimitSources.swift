import Foundation

/// Where plan limits come from, besides Codex's own logs.
public struct LimitSources: Sendable {
    /// What Claude Code's status line last showed.
    public var claudeTap: @Sendable () -> PlanLimits?
    /// Readings another app on this Mac got by asking the provider.
    public var polled: @Sendable (LogKind) -> PlanLimits?

    public init(claudeTap: @escaping @Sendable () -> PlanLimits?, polled: @escaping @Sendable (LogKind) -> PlanLimits?) {
        self.claudeTap = claudeTap
        self.polled = polled
    }

    public static let live = LimitSources(claudeTap: { ClaudeStatusLine.load() }, polled: { OrcaReadings.limits(for: $0) })
    public static let none = LimitSources(claudeTap: { nil }, polled: { _ in nil })

    /// Best reading per window. `logged` is what the tool's own logs say.
    public func limits(for kind: LogKind, logged: PlanLimits?, now: Date) -> PlanLimits? {
        let pushed = (kind == .claudeCode ? claudeTap() : logged)?.usable(at: now)
        guard let polled = polled(kind)?.usable(at: now) else { return pushed }
        return pushed?.correctedBy(polled: polled) ?? polled
    }
}

/// Plan limits recorded by Orca, an app that runs coding agents.
///
/// Orca runs Claude Code without a status line, so the tap never hears from
/// those sessions. It does keep its own history of your plan limits, though,
/// in a private file of plain numbers. Tokenrail reads the last ones. The
/// format is Orca's own and undocumented: anything unexpected is ignored.
public enum OrcaReadings {
    public static func defaultURL() -> URL {
        SecureFile.applicationSupport().appending(path: "orca/orca-usage-readings.json")
    }

    /// `"local|claude|default|session": {"windowMinutes":300,
    ///   "points":[[seconds, usedPercent, resetsAt or null], …]}`
    private struct File: Decodable {
        struct Series: Decodable {
            var windowMinutes: Int
            var points: [[Double?]]
        }
        var version: Int
        /// Lossy, so one odd series doesn't hide the rest.
        var series: [String: Lossy<Series>]
    }

    private struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    public static func limits(for kind: LogKind, from url: URL = defaultURL()) -> PlanLimits? {
        guard let data = SecureFile.read(url, limit: 1 << 20),
              let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1
        else { return nil }
        let account = kind == .claudeCode ? "local|claude|default|" : "local|codex|default|"
        // One request returns every window, but a point is added only to the
        // ones that changed: the newest point dates them all.
        let points = file.series.filter { $0.key.hasPrefix(account) }.compactMapValues { $0.value?.points.last }
        guard let polledAt = points.values.compactMap({ $0.first ?? nil }).max() else { return nil }

        let windows: [PlanLimits.Window] = [("session", 300), ("weekly", 10_080)].compactMap { name, minutes in
            guard file.series[account + name]?.value?.windowMinutes == minutes,
                  let point = points[account + name], point.count == 3,
                  let used = point[1], (0...100).contains(used)
            else { return nil }
            return PlanLimits.Window(usedPercent: used, windowMinutes: minutes, resetsAt: point[2], observedAt: polledAt)
        }
        return windows.isEmpty ? nil : PlanLimits(windows: windows)
    }
}
