import Foundation
import Observation
import SwiftUI
import TokenrailCore

enum SettingsTab: String, CaseIterable {
    case sidebar = "Sidebar"
    case costs = "Token costs"
}

enum SaveState: Equatable {
    case idle, saved, failed(String)
}

/// Single source of truth for the UI. Main-actor only; all slow work
/// (log indexing, network) happens in `TokenrailCore` off the main thread.
@MainActor
@Observable
final class AppModel {
    // MARK: Persistent state

    private(set) var settings: Preferences
    /// Edited by the settings sheet; applied by "Save changes".
    var draft: Preferences

    // MARK: Derived data

    private(set) var readings: [TrackerReading] = []
    private(set) var indexProgress: Double?
    private(set) var lastUpdated: Date?
    private(set) var storedKeys: [SecretKey: String] = [:] // redacted forms only

    // MARK: Transient UI state

    var isExpanded = false
    /// Opened by the hotkey or menu: stays open until dismissed the same way.
    var isSticky = false
    var hoveredID: String?
    private(set) var lastCardIndex: Int = 0
    var isSettingsOpen = false {
        didSet { if !isSettingsOpen { draft = settings; saveState = .idle } }
    }
    var settingsTab: SettingsTab = .sidebar
    var saveState: SaveState = .idle
    var isDragging = false
    var dragPosition: Double?

    // MARK: Collaborators

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored let secrets: any SecretStore
    @ObservationIgnored private let logStore: LogUsageStore
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var apiCache: [String: (fetched: Date, outcome: TrackerOutcome)] = [:]
    @ObservationIgnored private var ticker: Timer?
    /// Fresh numbers have landed: menu bar and alerts follow.
    @ObservationIgnored var onReadingsUpdated: (() -> Void)?
    @ObservationIgnored var onSettingsApplied: ((_ old: Preferences, _ new: Preferences) -> Void)?

    static let apiTTL: TimeInterval = 10 * 60
    static let refreshInterval: TimeInterval = 60

    init(store: SettingsStore, secrets: any SecretStore, logStore: LogUsageStore) {
        self.store = store
        self.secrets = secrets
        self.logStore = logStore
        let loaded = store.load()
        settings = loaded
        draft = loaded
        isExpanded = !loaded.autoHide
        reloadKeyStatus()
        readings = ReadingBuilder.build(settings: loaded, outcomes: [:])
    }

    // MARK: Derived helpers

    var visibleReadings: [TrackerReading] { readings }

    var activeCardIndex: Int? {
        guard isExpanded, !isSettingsOpen, !isDragging else { return nil }
        let id = hoveredID ?? settings.pinnedTrackerID
        return readings.firstIndex { $0.id == id }
    }

    var railPosition: Double { dragPosition ?? settings.railPosition }

    func layout(for size: CGSize) -> RailLayout {
        let index = activeCardIndex ?? lastCardIndex
        let height = readings.indices.contains(index)
            ? DetailCard.height(for: readings[index], currency: settings.currency.code, period: settings.period, isLive: settings.dataMode == .live)
            : RailLayout.cardBaseHeight
        return RailLayout(panelSize: size, count: max(readings.count, 1), position: railPosition, cardHeight: height)
    }

    var hasUnsavedChanges: Bool { draft.sanitized() != settings }

    // MARK: Lifecycle

    func start() {
        refresh()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        ticker?.tolerance = 10
    }

    // MARK: Refresh pipeline

    func refresh(force: Bool = false) {
        if force { apiCache.removeAll() }
        if refreshTask != nil, !force { return }
        refreshTask?.cancel()
        let settings = settings
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let outcomes = await self.loadOutcomes(settings)
            guard !Task.isCancelled, settings.dataFingerprint == self.settings.dataFingerprint else {
                self.refreshTask = nil
                return
            }
            withAnimation(Theme.morph) {
                self.readings = ReadingBuilder.build(settings: self.settings, outcomes: outcomes)
            }
            self.lastUpdated = Date()
            self.refreshTask = nil
            self.onReadingsUpdated?()
        }
    }

    /// Demo/manual data without the async hop, for offscreen snapshots.
    func loadSynchronouslyForSnapshot() {
        let source: DemoUsageSource? = settings.dataMode == .demo ? DemoUsageSource() : nil
        var outcomes: [String: TrackerOutcome] = [:]
        for tracker in settings.visibleTrackers {
            if let source {
                outcomes[tracker.id] = .sample(source.sample(for: tracker, period: settings.period, settings: settings, now: Date(), calendar: .current))
            }
        }
        readings = ReadingBuilder.build(settings: settings, outcomes: outcomes)
    }

    /// Fixed outcomes, for offscreen snapshots of Live-mode states.
    func loadForSnapshot(_ outcomes: [String: TrackerOutcome]) {
        readings = ReadingBuilder.build(settings: settings, outcomes: outcomes)
    }

    private func loadOutcomes(_ settings: Preferences) async -> [String: TrackerOutcome] {
        let trackers = settings.visibleTrackers
        let now = Date()
        let calendar = Calendar.current
        switch settings.dataMode {
        case .demo:
            return await DemoUsageSource().outcomes(for: trackers, period: settings.period, settings: settings, now: now, calendar: calendar)
        case .manual:
            return await ManualUsageSource().outcomes(for: trackers, period: settings.period, settings: settings, now: now, calendar: calendar)
        case .live:
            return await liveOutcomes(trackers: trackers, settings: settings, now: now, calendar: calendar)
        }
    }

    private func liveOutcomes(trackers: [Tracker], settings: Preferences, now: Date, calendar: Calendar) async -> [String: TrackerOutcome] {
        let source = LiveUsageSource(store: logStore, secrets: secrets)
        let local = trackers.filter { $0.connector.readsLogs }
        let remote = trackers.filter { $0.connector.secret != nil }
        let other = trackers.filter { !$0.connector.readsLogs && $0.connector.secret == nil }

        if !local.isEmpty {
            let firstRun = !(await logStore.hasIndexed)
            if firstRun {
                // Show progress rings while the initial index builds.
                var loading = ReadingBuilder.build(settings: settings, outcomes: [:])
                for i in loading.indices where local.contains(where: { $0.id == loading[i].id }) {
                    loading[i].state = .loading(progress: nil)
                }
                readings = loading
            }
            await logStore.refresh(now: now) { [weak self] progress in
                Task { @MainActor in
                    guard let self else { return }
                    self.indexProgress = progress.fraction >= 1 ? nil : progress.fraction
                    guard progress.isInitialIndex else { return }
                    for i in self.readings.indices where local.contains(where: { $0.id == self.readings[i].id }) {
                        self.readings[i].state = .loading(progress: progress.fraction)
                    }
                }
            }
        }

        var result = await source.outcomes(for: local + other, period: settings.period, settings: settings, now: now, calendar: calendar)

        var stale: [Tracker] = []
        for tracker in remote {
            let key = "\(tracker.id)|\(tracker.connector.rawValue)|\(settings.period.rawValue)"
            if let cached = apiCache[key], now.timeIntervalSince(cached.fetched) < Self.apiTTL {
                result[tracker.id] = cached.outcome
            } else {
                stale.append(tracker)
            }
        }
        if !stale.isEmpty {
            let fresh = await source.outcomes(for: stale, period: settings.period, settings: settings, now: now, calendar: calendar)
            for tracker in stale {
                guard let outcome = fresh[tracker.id] else { continue }
                result[tracker.id] = outcome
                // Failures are cached briefly too, so a bad key doesn't hammer the API.
                apiCache["\(tracker.id)|\(tracker.connector.rawValue)|\(settings.period.rawValue)"] = (now, outcome)
            }
        }
        return result
    }

    // MARK: Interactions

    func hover(_ id: String?) {
        guard hoveredID != id else { return }
        if id != nil { Haptics.tick() }
        withAnimation(Theme.morph) { hoveredID = id }
        if let id, let index = readings.firstIndex(where: { $0.id == id }) { lastCardIndex = index }
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        withAnimation(Theme.morph) {
            isExpanded = expanded
            if !expanded { hoveredID = nil }
        }
        if expanded, settings.dataMode == .live { refresh() }
    }

    func toggleSticky() {
        if isSticky || (isExpanded && !settings.autoHide) {
            isSticky = false
            if settings.autoHide { setExpanded(false) }
        } else {
            isSticky = true
            setExpanded(true)
        }
    }

    func togglePin(_ id: String) {
        var next = settings
        next.pinnedTrackerID = settings.pinnedTrackerID == id ? nil : id
        Haptics.confirm()
        withAnimation(Theme.snappy) { persistImmediate(next) }
        if let index = readings.firstIndex(where: { $0.id == id }) { lastCardIndex = index }
    }

    // MARK: Claude Code status line tap

    private(set) var claudeTapInstalled = StatusLineInstaller.isInstalled()
    private(set) var claudeTapError: String?
    var claudeLimitsSeenAt: Date? {
        ClaudeStatusLine.load().map { Date(timeIntervalSince1970: $0.observedAt) }
    }

    func setClaudeTap(_ on: Bool) {
        do {
            try StatusLineInstaller.apply(install: on, tapPath: StatusLineCommand.tapPath)
            claudeTapError = nil
            Haptics.confirm()
        } catch {
            claudeTapError = "Couldn't update ~/.claude/settings.json. Nothing was changed."
        }
        claudeTapInstalled = StatusLineInstaller.isInstalled()
        refresh(force: true)
    }

    /// Today → 7 days → 30 days → Today, from the card's period chip.
    func cyclePeriod() {
        let all = UsagePeriod.allCases
        let index = all.firstIndex(of: settings.period) ?? 0
        var next = settings
        next.period = all[(index + 1) % all.count]
        Haptics.tick()
        withAnimation(Theme.snappy) { persistImmediate(next) }
        draft.period = next.period
        refresh(force: true)
    }

    func openSettings(_ tab: SettingsTab? = nil) {
        draft = settings
        if let tab { settingsTab = tab }
        withAnimation(Theme.morph) {
            isExpanded = true
            isSettingsOpen = true
        }
    }

    func closeSettings() {
        withAnimation(Theme.morph) { isSettingsOpen = false }
    }

    func commitDrag(_ position: Double) {
        var next = settings
        next.railPosition = min(max(position, 0), 1)
        persistImmediate(next)
        dragPosition = nil
        isDragging = false
    }

    /// Preferences that change outside the sheet (pin, rail position) save at once
    /// and are mirrored into the draft so they never show as unsaved.
    private func persistImmediate(_ next: Preferences) {
        let clean = next.sanitized()
        settings = clean
        draft.pinnedTrackerID = clean.pinnedTrackerID
        draft.railPosition = clean.railPosition
        try? store.save(clean)
    }

    func saveDraft() {
        let old = settings
        let clean = draft.sanitized()
        do {
            try store.save(clean)
        } catch {
            saveState = .failed("Couldn't save settings")
            return
        }
        settings = clean
        draft = clean
        Haptics.confirm()
        withAnimation(Theme.snappy) { saveState = .saved }
        if !clean.autoHide { setExpanded(true) }
        onSettingsApplied?(old, clean)
        refresh(force: true)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, self.saveState == .saved else { return }
            withAnimation(Theme.snappy) { self.saveState = .idle }
        }
    }

    // MARK: Secrets

    /// Validates and stores an admin key. Returns an error message on failure.
    func storeKey(_ raw: String, for key: SecretKey) -> String? {
        guard let valid = key.validate(raw) else {
            return "That doesn't look like an \(key.label.lowercased()) (\(key.expectedPrefix)…)"
        }
        do {
            try secrets.write(valid, for: key)
        } catch {
            return "Keychain refused the key"
        }
        reloadKeyStatus()
        apiCache.removeAll()
        refresh(force: true)
        return nil
    }

    func removeKey(_ key: SecretKey) {
        try? secrets.delete(key)
        reloadKeyStatus()
        apiCache.removeAll()
        refresh(force: true)
    }

    private func reloadKeyStatus() {
        var status: [SecretKey: String] = [:]
        for key in SecretKey.allCases {
            if let value = try? secrets.read(key), !value.isEmpty { status[key] = SecretKey.redacted(value) }
        }
        storedKeys = status
    }
}
