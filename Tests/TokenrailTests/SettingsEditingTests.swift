import Foundation
import Testing
import TokenrailCore
@testable import Tokenrail

/// Settings has no Save button, so what happens to each change is up to `AppModel`.
@MainActor @Suite("Editing settings")
struct SettingsEditingTests {
    private struct NoSource: UsageSource {
        func outcomes(for trackers: [Tracker], period: UsagePeriod, settings: Preferences, now: Date, calendar: Calendar) async -> [String: TrackerOutcome] { [:] }
    }

    private let folder = FileManager.default.temporaryDirectory.appending(path: "tokenrail-\(UUID().uuidString)")
    private var file: URL { folder.appending(path: "settings.json") }

    private func model(_ start: Preferences = Preferences()) throws -> AppModel {
        try SettingsStore(url: file).save(start)
        return AppModel(store: SettingsStore(url: file), secrets: EphemeralSecretStore(), logStore: LogUsageStore(roots: [:], indexURL: nil), live: NoSource())
    }

    /// Waits for a change to apply. However long that takes: other tests keep
    /// the main thread busy.
    private func wait(until isDone: () -> Bool) async throws {
        let limit = Date().addingTimeInterval(20)
        while !isDone(), Date() < limit { try await Task.sleep(for: .milliseconds(30)) }
    }

    @Test func aChangeAppliesByItself() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        model.openSettings()
        model.draft.period = .last7Days
        #expect(model.settings.period != .last7Days) // not on every keystroke
        try await wait { model.settings.period == .last7Days }
        #expect(model.settings.period == .last7Days && SettingsStore(url: file).load().period == .last7Days)
    }

    @Test func closingAppliesTheLastChange() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        model.openSettings()
        model.draft.period = .last30Days
        model.settingsClosed()
        #expect(SettingsStore(url: file).load().period == .last30Days && model.draft == model.settings)
    }

    @Test func aRateSurvivesALookAtAnotherCurrency() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var start = Preferences()
        start.currency = CurrencySettings(code: .eur, perUSD: 0.8765)
        let model = try model(start)
        model.openSettings()
        model.setDraftCurrency(.usd)
        try await wait { model.settings.currency.code == .usd }
        #expect(model.settings.currency.code == .usd)
        model.setDraftCurrency(.eur)
        #expect(model.draft.currency.perUSD == 0.8765)
        model.setDraftCurrency(.gbp)
        #expect(model.draft.currency.perUSD == CurrencyCode.gbp.typicalPerUSD)
    }

    @Test func aChangeThatFailsWhileClosingIsKept() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model()
        model.openSettings()
        // A file where the folder should be: nothing can be written.
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        model.draft.period = .last30Days
        model.settingsClosed()
        model.openSettings()
        #expect(model.settingsError != nil && model.draft.period == .last30Days && model.settings.period != .last30Days)
        // Once it can be written again, closing is enough.
        try FileManager.default.removeItem(at: folder)
        model.settingsClosed()
        #expect(model.settingsError == nil && SettingsStore(url: file).load().period == .last30Days)
    }

    @Test func aHiddenRailStaysHidden() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var start = Preferences()
        start.showsRail = true
        start.autoHide = false
        let model = try model(start)
        #expect(model.isExpanded)
        model.setExpanded(false)
        model.openSettings()
        model.draft.period = .last7Days
        model.settingsClosed()
        #expect(model.settings.period == .last7Days && !model.isExpanded)
        model.draft.autoHide = true
        try await wait { model.settings.autoHide }
        model.draft.autoHide = false
        try await wait { model.isExpanded }
        #expect(model.isExpanded)
    }
}
