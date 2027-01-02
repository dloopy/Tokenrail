import AppKit
import SwiftUI
import TokenrailCore

/// Sits above the menu bar, so the panel can hang from its item. Takes the
/// keyboard while open, without bringing this app to the front.
final class DropPanel: NSPanel {
    var onCancel: () -> Void = {}
    /// A right-click at this point, counted from the top left. `true` if it was for the menu.
    var onMenu: (CGPoint) -> Bool = { _ in false }
    var takesKeyboard = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        title = "Tokenrail"
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }
    /// AppKit would push it below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { onCancel() }

    override func sendEvent(_ event: NSEvent) {
        let isMenuClick = event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control)
        if isMenuClick, onMenu(CGPoint(x: event.locationInWindow.x, y: frame.height - event.locationInWindow.y)) { return }
        super.sendEvent(event)
    }
}

/// Opens the panel under the menu bar item, closes it, and lets a warning
/// drop out for a moment. Nothing exists on screen in between.
@MainActor
final class DropController {
    private let model: AppModel
    private let item: NSStatusItem
    private let state = DropState()
    private var panel: DropPanel?
    private var host: NSHostingView<DropView>?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var monitors: [Any] = []
    private var noteTimer: Timer?
    private var hideWork: DispatchWorkItem?
    private struct Warning {
        var note: DropState.Note
        /// Says it some other way, if it can't be seen here after all.
        var fallback: () -> Void
    }
    /// Warnings that came while something else was showing.
    private var next: [Warning] = []
    var onSettings: () -> Void = {}
    /// A right-click on the neck, which covers the menu bar item.
    var onMenu: () -> Void = {}

    /// Around the body, for its shadow.
    private static let margin: CGFloat = 48
    static let noteDuration: TimeInterval = 5
    /// Without any input for this long, nobody may be looking.
    private static let awayAfter: TimeInterval = 120

    init(model: AppModel, item: NSStatusItem) {
        self.model = model
        self.item = item
    }

    var isOpen: Bool { state.mode == .open }

    // MARK: Opening and closing

    func toggle() {
        if isOpen { close() } else { open() }
    }

    func open() {
        guard !isOpen, let panel = show() else { return }
        stopNote()
        if model.settings.dataMode == .live { model.refresh() }
        state.selectedID = nil
        state.charted = [:]
        state.chartTakesKeyboard = true
        KeyboardFocus.shared.windowOpened()
        panel.takesKeyboard = true
        state.contentHeight = measure()
        let height = state.visibleHeight
        if state.mode == .closed { state.settledHeight = height }
        move(Theme.drop) {
            state.settledHeight = height // from a note, the body only grows
            state.mode = .open
            state.bodyHeight = height
            state.inset = 0
        }
        panel.makeKeyAndOrderFront(nil)
        letClicksThrough()
        watchForLeaving(panel)
    }

    func close() {
        guard state.mode != .closed else { return }
        stopNote()
        stopWatching()
        if isOpen { model.noticeSeen() }
        giveKeyboardBack()
        move(Theme.dropClose) {
            state.mode = .closed
            if !Self.reducesMotion { state.bodyHeight = 0 }
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state.mode == .closed else { return }
                self.panel?.orderOut(nil)
                self.state.bodyHeight = 0
                self.tellNext()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
    }

    /// With Reduce Motion everything is in place at once and only fades, which
    /// the views see to.
    private func move(_ animation: Animation, _ change: () -> Void) {
        if Self.reducesMotion { change() } else { withAnimation(animation, change) }
    }

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// One sentence for a few seconds, or `fallback` when nobody would see it.
    func tell(_ alert: LimitAlerts.Alert, else fallback: @escaping () -> Void) {
        // Open already, with this on top of it.
        if isOpen, Self.isWatched {
            let shown = model.shown
            let line = Headline.make(model.readings, currency: shown.currency.code, period: shown.period)
            if line.isWarning, line.sourceID == alert.sourceID, line.limit == alert.limit { return }
        }
        let other = alert.alternative
        next.append(Warning(note: DropState.Note(
            text: alert.line, alternative: other?.text, provider: model.readings.first { $0.id == other?.sourceID }?.provider
        ), fallback: fallback))
        // After whatever is showing now.
        if state.mode == .closed, hideWork == nil { tellNext() }
    }

    private func tellNext() {
        hideWork = nil
        guard !next.isEmpty else { return }
        guard Self.isWatched, place()?.neck != nil, let panel = show() else {
            let unseen = next
            next = []
            return unseen.forEach { $0.fallback() }
        }
        let note = next.removeFirst().note, size = Self.size(of: note)
        panel.takesKeyboard = false
        panel.ignoresMouseEvents = true
        state.settledHeight = size.height
        state.inset = size.inset
        panel.orderFrontRegardless()
        showNote(note)
    }

    /// Someone is probably at the screen: it's on, unlocked, and the Mac was
    /// used a moment ago.
    private static var isWatched: Bool {
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0,
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool != false,
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              let anyInput = CGEventType(rawValue: ~0)
        else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < awayAfter
    }

    private func showNote(_ note: DropState.Note) {
        let size = Self.size(of: note)
        move(Theme.drop) {
            state.mode = .note(note)
            state.settledHeight = size.height
            state.bodyHeight = size.height
            state.inset = size.inset
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: [note.text, note.alternative].compactMap(\.self).joined(separator: " "), .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        var left = Self.noteDuration
        stopNote()
        // Only the note itself catches clicks. The pointer on it holds it.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.letClicksThrough()
                if panel.ignoresMouseEvents { left -= 0.1 }
                guard left <= 0 else { return }
                if self.next.isEmpty { self.close() } else { self.showNote(self.next.removeFirst().note) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        noteTimer = timer
    }

    /// The numbers, and with them the item's width, have changed.
    func update(text: String, fraction: Double, isMeasured: Bool) {
        state.itemText = text
        state.itemFraction = fraction
        state.isItemMeasured = isMeasured
        guard state.mode != .closed else { return }
        // The item takes its new width on the next pass of the run loop.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.mode != .closed, let place = self.place() else { return }
            // The menu bar has slid away meanwhile. Stay, rather than jump to
            // the corner.
            guard place.neck != nil || self.state.neck == nil else { return }
            self.move(to: place)
        }
    }

    // MARK: Placement

    private struct Place {
        var screen: NSScreen
        var barHeight: CGFloat
        var bodyX: CGFloat
        var neck: ClosedRange<CGFloat>?
    }

    private func place() -> Place? {
        let window = item.button?.window
        guard let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        let frame = window.map { $0.frame.minX - screen.frame.minX...max($0.frame.maxX, $0.frame.minX) - screen.frame.minX }
        let notch = screen.safeAreaInsets.top > 0 ? screen.auxiliaryTopRightArea.map { $0.minX - screen.frame.minX } : nil
        let layout = DropLayout.make(
            item: frame.map { Double($0.lowerBound)...Double($0.upperBound) }, screenWidth: screen.frame.width,
            notchRight: notch.map { Double($0) }, isBarVisible: Self.isMenuBarVisible(on: screen), bodyWidth: DropState.bodyWidth
        )
        let bar = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        return Place(screen: screen, barHeight: bar, bodyX: layout.bodyX, neck: layout.neck.map { CGFloat($0.lowerBound)...CGFloat($0.upperBound) })
    }

    /// In a full-screen app the menu bar slides away, and nothing says so: on a
    /// Mac with a notch even the bar's own window stays. Its items do go.
    private static func isMenuBarVisible(on screen: NSScreen) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
              let main = NSScreen.screens.first
        else { return true }
        // Quartz counts down from the top of the main screen.
        let top = main.frame.maxY - screen.frame.maxY
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { return false }
            return abs(bounds.minY - top) < 2 && bounds.midX > screen.frame.minX && bounds.midX < screen.frame.maxX
        }
    }

    /// Puts the (still empty) panel in place.
    private func show() -> DropPanel? {
        guard let place = place() else { return nil }
        hideWork?.cancel()
        hideWork = nil
        let panel = panel ?? DropPanel()
        let view = DropView(
            model: model, state: state,
            onClose: { [weak self] in self?.close() },
            onOpen: { [weak self] in self?.open() },
            onSettings: { [weak self] in
                self?.close()
                self?.onSettings()
            },
            onResize: { [weak self] in self?.resize($0) }
        )
        if let host {
            host.rootView = view
        } else {
            let host = FirstMouseHostingView(rootView: view)
            host.sizingOptions = []
            panel.contentView = host
            self.host = host
        }
        panel.onCancel = { [weak self] in self?.close() }
        panel.onMenu = { [weak self] point in
            guard let self, self.neckFrame?.contains(point) == true else { return false }
            self.onMenu()
            return true
        }
        self.panel = panel
        move(to: place)
        host?.layoutSubtreeIfNeeded()
        return panel
    }

    private func move(to place: Place) {
        guard let panel else { return }
        let screen = place.screen.frame
        let left = min(place.bodyX, place.neck?.lowerBound ?? .infinity) - Self.margin
        let right = max(place.bodyX + DropState.bodyWidth, place.neck?.upperBound ?? 0) + Self.margin
        let height = screen.height
        // Whole points, or the edges blur.
        let x = left.rounded(.down)
        panel.setFrame(NSRect(x: screen.minX + x, y: screen.maxY - height, width: (right - x).rounded(.up), height: height), display: true)
        state.barHeight = place.barHeight
        state.maxBodyHeight = height - place.barHeight - Self.margin
        state.bodyX = place.bodyX - x
        state.neck = place.neck.map { $0.lowerBound - x...$0.upperBound - x }
    }

    private func measure() -> CGFloat {
        let probe = NSHostingView(rootView: DropContent(model: model, state: state).fixedSize(horizontal: false, vertical: true))
        return probe.fittingSize.height
    }

    /// Another source, or fresh numbers, need more or less room.
    private func resize(_ height: CGFloat) {
        guard isOpen, abs(height - state.contentHeight) > 0.5 else { return }
        move(Theme.drop) {
            state.contentHeight = height
            state.settledHeight = state.visibleHeight
            state.bodyHeight = state.visibleHeight
        }
    }

    // MARK: Leaving

    /// A click anywhere else, another window taking the keyboard or another
    /// Space: like a menu, it goes.
    private func watchForLeaving(_ panel: DropPanel) {
        stopWatching()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in MainActor.assumeIsolated { self?.letClicksThrough() } },
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.letClicksThrough() }
                return event
            },
        ].compactMap(\.self)
        let leave: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (center, center.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main, using: leave)),
            (center, center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: leave)),
            (workspace, workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: leave)),
        ]
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }

    // MARK: Note

    private func stopNote() {
        noteTimer?.invalidate()
        noteTimer = nil
    }

    /// A note is as tall as its text, and no wider than it needs to be.
    static func size(of note: DropState.Note) -> (height: CGFloat, inset: CGFloat) {
        let room = CGSize(width: DropState.bodyWidth, height: .greatestFiniteMagnitude)
        let size = NSHostingController(rootView: NoteContent(note: note)).sizeThatFits(in: room)
        return (size.height.rounded(.up), max(0, (DropState.bodyWidth - max(size.width, 180)) / 2))
    }

    // MARK: Pointer and keyboard

    /// The window is larger than what it shows. Around that, clicks belong to
    /// whatever is underneath.
    private func letClicksThrough() {
        guard let panel, state.mode != .closed else { return }
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x - panel.frame.minX, y: panel.frame.maxY - mouse.y)
        let body = CGRect(
            x: state.bodyX + state.inset, y: state.top,
            width: DropState.bodyWidth - state.inset * 2, height: state.bodyHeight
        )
        panel.ignoresMouseEvents = !(body.contains(point) || neckFrame?.contains(point) == true)
    }

    private var neckFrame: CGRect? {
        state.neck.map { CGRect(x: $0.lowerBound, y: 0, width: $0.upperBound - $0.lowerBound, height: state.barHeight) }
    }

    /// Typing goes to the app in front again at once, not when the movement
    /// ends. AppKit only does that when the key window leaves the screen.
    private func giveKeyboardBack() {
        guard let panel else { return }
        panel.takesKeyboard = false
        panel.ignoresMouseEvents = true
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }
}
