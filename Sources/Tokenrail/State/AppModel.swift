import Foundation
import Observation
import SwiftUI
import TokenrailCore

enum SettingsTab: String, CaseIterable {
    case general = "General"
    case costs = "Token costs"
    case advanced = "Advanced"
}

/// Single source of truth for the UI. Main-actor only; all slow work
/// (log indexing, network) happens in `TokenrailCore` off the main thread.
@MainActor
@Observable
final class AppModel {
    // MARK: Persistent state

    private(set) var settings: Preferences
    /// What the Settings window edits. Applied a moment after each change, so
    /// that typing a number doesn't apply every digit.
    var draft: Preferences {
        didSet {
            guard draft != oldValue else { return }
            settingsError = nil
            applySoon()
        }
    }

    // MARK: Derived data

    private(set) var readings: [TrackerReading] = []
    /// The settings `readings` were made with. After a change they lag behind
    /// `settings` for a moment, so labels that say what the numbers are
    /// (period, currency, source) must come from here.
    private(set) var shown: Preferences
    private(set) var indexProgress: Double?
    private(set) var storedKeys: [SecretKey: String] = [:] // redacted forms only
    /// What the plan limits were earlier in their windows, for the chart.
    private(set) var trail = LimitTrail()
    /// ⌃⌥T couldn't be registered: another app has it.
    var isHotKeyTaken = false

    // MARK: Transient UI state

    var isExpanded = false
    /// Opened from the menu: stays open until dismissed the same way.
    var isSticky = false
    var hoveredID: String?
    private(set) var lastCardIndex: Int = 0
    var isSettingsOpen = false {
        didSet {
            guard !isSettingsOpen else { return }
            settingsError = nil // seen
            applyDraft() // the last change may still be waiting
            // One that fails only now waits, with its message, for the next opening.
            if settingsError == nil { draft = settings }
        }
    }
    var settingsTab: SettingsTab = .general
    /// A setting that couldn't be saved or that macOS refused.
    private(set) var settingsError: String?
    var isDragging = false
    var dragPosition: Double?

    // MARK: Collaborators

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored let secrets: any SecretStore
    @ObservationIgnored private let logStore: LogUsageStore
    @ObservationIgnored private let live: any UsageSource
    @ObservationIgnored private let trailURL: URL?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Counts refreshes. Only the latest one may touch the state.
    @ObservationIgnored private var currentRefresh = 0
    @ObservationIgnored private var isScanning = false
    /// What `readings` were built from.
    @ObservationIgnored private var outcomes: [String: TrackerOutcome] = [:]
    /// Local midnight before `outcomes` were made: "today" is another
    /// question the next day.
    @ObservationIgnored private var outcomesDay = Date.distantPast
    @ObservationIgnored private var billedCache = BilledCache()
    /// On its own, because it can wait for as long as macOS shows a Keychain
    /// prompt, and nothing else should.
    @ObservationIgnored private var billedTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var usedRates: [CurrencyCode: Double] = [:]
    /// Fresh numbers have landed: menu bar and alerts follow.
    @ObservationIgnored var onReadingsUpdated: (() -> Void)?
    @ObservationIgnored var onSettingsOpened: (() -> Void)?
    @ObservationIgnored var onSettingsApplied: ((_ old: Preferences, _ new: Preferences) -> Void)?

    static let refreshInterval: TimeInterval = 60

    /// - Parameters:
    ///   - trailURL: where the chart's readings are kept. `nil` keeps them in memory.
    ///   - live: replaces the real sources in tests.
    init(store: SettingsStore, secrets: any SecretStore, logStore: LogUsageStore, trailURL: URL? = nil, live: (any UsageSource)? = nil) {
        self.store = store
        self.secrets = secrets
        self.logStore = logStore
        self.trailURL = trailURL
        if let trailURL { trail = .load(from: trailURL) }
        self.live = live ?? LiveUsageSource(store: logStore, secrets: secrets)
        let loaded = store.load()
        settings = loaded
        draft = loaded
        shown = loaded
        isExpanded = loaded.showsRail && !loaded.autoHide
        reloadKeyStatus()
        readings = ReadingBuilder.build(settings: loaded, outcomes: [:])
    }

    // MARK: Derived helpers

    var activeCardIndex: Int? {
        guard isExpanded, !isDragging else { return nil }
        let id = hoveredID ?? settings.pinnedTrackerID
        return readings.firstIndex { $0.id == id }
    }

    var railPosition: Double { dragPosition ?? settings.railPosition }

    func layout(for size: CGSize) -> RailLayout {
        let index = activeCardIndex ?? lastCardIndex
        let height = readings.indices.contains(index)
            ? DetailCard.height(for: readings[index], shown: shown)
            : RailLayout.cardBaseHeight
        return RailLayout(panelSize: size, count: max(readings.count, 1), position: railPosition, cardHeight: height)
    }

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

    /// Brings the numbers up to date, unless that's already happening.
    func refresh() {
        if refreshTask == nil { startRefresh() }
    }

    /// Like `refresh`, but starts over: something changed, so a refresh that's
    /// under way would bring the wrong numbers.
    func reload() {
        billedTask?.cancel()
        startRefresh()
    }

    private func startRefresh() {
        refreshTask?.cancel()
        currentRefresh += 1
        let id = currentRefresh, settings = settings
        isScanning = false
        indexProgress = nil
        refreshTask = Task { [weak self] in
            await self?.load(settings, as: id)
            guard let self, self.currentRefresh == id else { return }
            self.refreshTask = nil
        }
        refreshBilled()
    }

    /// Asks every source again, billed figures included.
    func reloadEverything() {
        billedCache.expire()
        reload()
    }

    /// Asks the admin APIs for whatever is due, one request at a time.
    private func refreshBilled() {
        let settings = settings, now = Date(), calendar = Calendar.current
        guard billedTask == nil, settings.dataMode == .live else { return }
        func key(_ tracker: Tracker) -> BilledCache.Key {
            .init(tracker: tracker, period: settings.period, now: now, calendar: calendar)
        }
        let due = settings.visibleTrackers.filter {
            $0.connector.secret != nil && billedCache.outcome(for: key($0), now: now) == nil
        }
        guard !due.isEmpty else { return }
        billedTask = Task { [weak self, live] in
            let answers = await live.outcomes(for: due, period: settings.period, settings: settings, now: now, calendar: calendar)
            guard let self else { return }
            self.billedTask = nil
            // Something changed meanwhile. A cancelled request looks like a
            // network failure, but it isn't one: ask again.
            guard !Task.isCancelled else { return self.refreshBilled() }
            for tracker in due {
                if let answer = answers[tracker.id] { self.billedCache.record(answer, for: key(tracker), now: Date()) }
            }
            self.publish(self.outcomes, for: self.shown, as: self.currentRefresh, now: self.outcomesDay)
        }
    }

    private func load(_ settings: Preferences, as id: Int) async {
        let trackers = settings.visibleTrackers
        let now = Date(), calendar = Calendar.current
        func outcomes(_ source: any UsageSource, _ trackers: [Tracker]) async -> [String: TrackerOutcome] {
            await source.outcomes(for: trackers, period: settings.period, settings: settings, now: now, calendar: calendar)
        }

        switch settings.dataMode {
        case .demo: return publish(await outcomes(DemoUsageSource(), trackers), for: settings, as: id, now: now)
        case .manual: return publish(await outcomes(ManualUsageSource(), trackers), for: settings, as: id, now: now)
        case .live: break
        }

        // Fast sources first, so that a slow one never holds them up.
        let logged = trackers.filter(\.connector.readsLogs)
        let other = trackers.filter { !$0.connector.readsLogs && $0.connector.secret == nil }
        var result = carriedOver(to: settings, now: now)

        if !logged.isEmpty {
            // The index saved last time is ready at once, and plan limits
            // don't need one. Show those, then read what the logs have added.
            await logStore.load()
            if logged.contains(where: { result[$0.id] == nil }) {
                result.merge(await outcomes(live, logged)) { $1 }
            }
            publish(result, for: settings, as: id, now: now)

            guard currentRefresh == id else { return }
            isScanning = true
            await logStore.refresh(now: now) { [weak self] progress in
                Task { @MainActor in self?.showProgress(progress, of: logged, as: id) }
            }
            guard currentRefresh == id else { return }
            isScanning = false
            indexProgress = nil
            result.merge(await outcomes(live, logged)) { $1 }
        }
        publish(result, for: settings, as: id, now: now)

        if !other.isEmpty {
            result.merge(await outcomes(live, other)) { $1 }
            publish(result, for: settings, as: id, now: now)
        }
    }

    /// Earlier outcomes that still answer the same question, so rings keep
    /// their numbers during a refresh.
    private func carriedOver(to settings: Preferences, now: Date) -> [String: TrackerOutcome] {
        guard shown.dataMode == .live else { return [:] }
        let before = Dictionary(shown.trackers.map { ($0.id, $0.connector) }, uniquingKeysWith: { $1 })
        let isSameSpan = shown.period == settings.period && Calendar.current.isDate(now, inSameDayAs: outcomesDay)
        let valid = settings.visibleTrackers.filter {
            // Plan quotas are about now, whatever the period.
            before[$0.id] == $0.connector && (isSameSpan || $0.connector == .antigravity)
        }
        return outcomes.filter { id, _ in valid.contains { $0.id == id } }
    }

    /// Billed figures come from their cache, whoever publishes.
    private func publish(_ outcomes: [String: TrackerOutcome], for settings: Preferences, as id: Int, now: Date) {
        guard currentRefresh == id else { return }
        var outcomes = outcomes
        if settings.dataMode == .live {
            for tracker in settings.visibleTrackers where tracker.connector.secret != nil {
                let key = BilledCache.Key(tracker: tracker, period: settings.period, now: now, calendar: .current)
                if let billed = billedCache.outcome(for: key, now: Date()) { outcomes[tracker.id] = billed }
            }
        }
        self.outcomes = outcomes
        outcomesDay = Calendar.current.startOfDay(for: now)
        let fresh = ReadingBuilder.build(settings: settings, outcomes: outcomes)
        if fresh != readings || shown != settings {
            withAnimation(Theme.animation(Theme.morph)) {
                readings = fresh
                shown = settings
            }
        }
        if settings.dataMode == .live { remember(fresh) }
        onReadingsUpdated?()
    }

    private func remember(_ readings: [TrackerReading]) {
        var next = trail
        next.record(readings)
        guard next != trail else { return }
        trail = next
        if let trailURL { next.save(to: trailURL) }
    }

    /// Only the very first index takes long enough to replace the numbers.
    private func showProgress(_ progress: LogUsageStore.Progress, of trackers: [Tracker], as id: Int) {
        guard currentRefresh == id, isScanning else { return }
        indexProgress = progress.fraction < 1 ? progress.fraction : nil
        guard progress.isInitialIndex else { return }
        for index in readings.indices where trackers.contains(where: { $0.id == readings[index].id }) {
            readings[index].state = .loading(progress: progress.fraction)
        }
    }

    /// Fixed outcomes, for offscreen snapshots.
    func loadForSnapshot(_ outcomes: [String: TrackerOutcome], trail: LimitTrail = LimitTrail()) {
        self.trail = trail
        publish(outcomes, for: settings, as: currentRefresh, now: Date())
    }

    func readings(for outcomes: [String: TrackerOutcome]) -> [TrackerReading] {
        ReadingBuilder.build(settings: settings, outcomes: outcomes)
    }

    // MARK: Interactions

    func hover(_ id: String?) {
        guard hoveredID != id else { return }
        if id != nil { Haptics.tick() }
        withAnimation(Theme.animation(Theme.morph)) { hoveredID = id }
        if let id, let index = readings.firstIndex(where: { $0.id == id }) { lastCardIndex = index }
    }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        withAnimation(Theme.animation(Theme.morph)) {
            isExpanded = expanded
            if !expanded { hoveredID = nil }
        }
        if expanded, settings.dataMode == .live { refresh() }
    }

    /// Whether the rail is out to stay, rather than just touched.
    var isHeldOpen: Bool { isExpanded && (isSticky || !settings.autoHide || settings.pinnedTrackerID != nil) }

    func toggleSticky() {
        if isHeldOpen {
            isSticky = false
            setExpanded(false)
        } else {
            isSticky = true
            setExpanded(true)
        }
    }

    func togglePin(_ id: String) {
        var next = settings
        next.pinnedTrackerID = settings.pinnedTrackerID == id ? nil : id
        Haptics.confirm()
        withAnimation(Theme.animation(Theme.snappy)) { persistImmediate(next) }
        if let index = readings.firstIndex(where: { $0.id == id }) { lastCardIndex = index }
    }

    // MARK: Claude Code status line tap

    private(set) var claudeTapInstalled = StatusLineInstaller.isWorking()
    private(set) var claudeTapError: String?
    /// When Claude's limits were last measured, by the tap or by Orca.
    var claudeLimitsSeenAt: Date? {
        let claude = shown.trackers.filter { $0.connector == .claudeCodeLogs }.map(\.id)
        return readings.filter { claude.contains($0.id) }.flatMap(\.quotas).compactMap(\.observedAt).max()
    }

    func setClaudeTap(_ on: Bool) {
        do {
            try StatusLineInstaller.apply(install: on, tapPath: StatusLineCommand.tapPath)
            claudeTapError = nil
            Haptics.confirm()
        } catch {
            claudeTapError = StatusLineCommand.message(for: error)
        }
        claudeTapInstalled = StatusLineInstaller.isWorking()
        reload()
    }

    /// Today → 7 days → 30 days → Today, from the card's period chip.
    func cyclePeriod() {
        let all = UsagePeriod.allCases
        let index = all.firstIndex(of: settings.period) ?? 0
        var next = settings
        next.period = all[(index + 1) % all.count]
        Haptics.tick()
        withAnimation(Theme.animation(Theme.snappy)) { persistImmediate(next) }
        draft.period = next.period
        reload()
    }

    func openSettings(_ tab: SettingsTab? = nil) {
        // Opened again from the menu bar: keep what's being typed.
        if !isSettingsOpen, settingsError == nil { draft = settings }
        if let tab { settingsTab = tab }
        isSettingsOpen = true
        onSettingsOpened?()
    }

    /// Another currency comes with its own rate: the last one used for it, or
    /// a typical one to start from. Looking at dollars doesn't lose your rate.
    func setDraftCurrency(_ code: CurrencyCode) {
        guard code != draft.currency.code else { return }
        usedRates[draft.currency.code] = draft.currency.perUSD
        draft.currency = CurrencySettings(code: code, perUSD: usedRates[code] ?? code.typicalPerUSD)
    }

    func settingsClosed() { isSettingsOpen = false }

    /// The panel has said where the rail went. Once is enough.
    func noticeSeen() {
        guard settings.showsMoveNotice else { return }
        persistImmediate(settings.noticeSeen())
    }

    func commitDrag(_ position: Double) {
        var next = settings
        next.railPosition = min(max(position, 0), 1)
        persistImmediate(next)
        dragPosition = nil
        isDragging = false
    }

    /// Preferences that change outside the window (pin, rail position, notice)
    /// are mirrored into the draft, or its next change would undo them.
    private func persistImmediate(_ next: Preferences) {
        let clean = next.sanitized()
        settings = clean
        draft.pinnedTrackerID = clean.pinnedTrackerID
        draft.railPosition = clean.railPosition
        draft.showsMoveNotice = clean.showsMoveNotice
        try? store.save(clean)
    }

    private func applySoon() {
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.applyDraft()
        }
    }

    /// The draft itself stays as typed: a name may end in a space for now.
    private func applyDraft() {
        applyTask?.cancel()
        let old = settings, clean = draft.sanitized()
        guard clean != old else { return }
        do {
            try store.save(clean)
        } catch {
            settingsError = "Couldn't save this change"
            return
        }
        settings = clean
        // Only when that's what changed: you may have hidden it from the menu.
        if clean.showsRail, !clean.autoHide, !old.showsRail || old.autoHide { setExpanded(true) }
        onSettingsApplied?(old, clean)
        reload()
    }

    /// macOS declined to open the app at login: say so, and don't pretend.
    func loginItemFailed(_ message: String) {
        var next = settings
        next.launchAtLogin = false
        persistImmediate(next)
        draft.launchAtLogin = false
        settingsError = message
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
        billedCache.removeAll()
        reload()
        return nil
    }

    /// Returns an error message on failure.
    func removeKey(_ key: SecretKey) -> String? {
        do {
            try secrets.delete(key)
        } catch {
            return "Keychain didn't remove the key. Delete it in Keychain Access"
        }
        reloadKeyStatus()
        billedCache.removeAll()
        reload()
        return nil
    }

    private func reloadKeyStatus() {
        storedKeys = SecretKey.allCases.reduce(into: [:]) { $0[$1] = secrets.hint($1) }
    }
}
