import Foundation
import TokenrailCore

/// `Tokenrail --diagnose [--index <path>]` builds (or updates) the local log
/// index and prints per-period totals. Prints numbers, model names and
/// project folder names, never content.
enum Diagnostics {
    static func run(arguments: [String]) async {
        let indexPath = arguments.firstIndex(of: "--index").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let store = LogUsageStore(
            roots: LogUsageStore.defaultRoots(),
            indexURL: indexPath.map { URL(fileURLWithPath: $0) } ?? SecureFile.supportDirectory().appending(path: "usage-index.plist")
        )
        let clock = ContinuousClock()
        let started = clock.now
        await store.refresh { progress in
            if progress.isInitialIndex {
                FileHandle.standardError.write(Data(String(format: "\rindexing %3.0f%%", progress.fraction * 100).utf8))
            }
        }
        print("\nindex ready in \(started.duration(to: clock.now))")

        let source = LiveUsageSource(store: store, secrets: EphemeralSecretStore())
        var prefs = Preferences()
        prefs.dataMode = .live
        for period in UsagePeriod.allCases {
            let outcomes = await source.outcomes(for: prefs.trackers, period: period, settings: prefs, now: Date(), calendar: .current)
            print("— \(period.title)")
            for tracker in prefs.trackers {
                switch outcomes[tracker.id] {
                case .sample(let s):
                    let name = tracker.connector.sourceName ?? tracker.name
                    if s.hasCost {
                        print("  \(name): $\(String(format: "%.2f", s.costUSD)) · \(Format.tokens(s.tokens.total)) tokens · \(s.sourceLabel)")
                    } else {
                        print("  \(name): \(s.sourceLabel)")
                    }
                    if let typical = s.typicalDailyUSD {
                        print("    typical active day: $\(String(format: "%.2f", typical))")
                    }
                    for model in s.models {
                        print("    \(ModelNaming.displayName(for: model.model)): $\(String(format: "%.2f", model.costUSD))")
                    }
                    for quota in s.quotas {
                        let reset = quota.resetsAt.map { " · resets \($0.formatted(.relative(presentation: .named)))" } ?? ""
                        print("    \(quota.label): \(Int((quota.usedFraction * 100).rounded()))% used\(reset)")
                    }
                case .failure(let e): print("  \(tracker.name): \(e.message)")
                default: print("  \(tracker.name): –")
                }
            }
            let readings = ReadingBuilder.build(settings: prefs, outcomes: outcomes)
            for reading in readings {
                for quota in reading.quotas { if let pace = quota.paceText() { print("  \(reading.title) \(quota.name): \(pace)") } }
            }
            if let bar = MenuBarSummary.make(readings, currency: prefs.currency.code, period: period) { print("  menu bar: \(bar.text)") }
            print("  where it went (\(prefs.currency.code.rawValue)):")
            for project in ReadingBuilder.projects(readings).prefix(12) {
                print("    \(project.name): \(Format.money(project.spent, currency: prefs.currency.code)) · \(Format.percent(project.share))")
            }
        }
    }
}
