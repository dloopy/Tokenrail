import AppKit
import SwiftUI
import TokenrailCore

/// Menu-bar-less agent app (LSUIElement): the rail on the screen edge plus a
/// status item that keeps the most urgent limit in sight.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel!
    private var edge: EdgeController!
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private let notifier = Notifier()
    private let glanceItem = NSMenuItem()
    private lazy var toggleItem = item("Show Rail", #selector(toggleRail), key: "t", modifiers: [.control, .option])
    private var isMenuOpen = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = SecureFile.supportDirectory()
        let logStore = LogUsageStore(
            roots: LogUsageStore.defaultRoots(),
            indexURL: support.appending(path: "usage-index.plist")
        )
        model = AppModel(store: SettingsStore(), secrets: KeychainSecretStore(), logStore: logStore)
        edge = EdgeController(model: model)

        model.onSettingsApplied = { [weak self] old, new in
            self?.apply(old: old, new: new)
        }

        model.onReadingsUpdated = { [weak self] in self?.readingsUpdated() }
        notifier.onOpen = { [weak self] in
            guard let model = self?.model, !model.isSticky else { return }
            model.toggleSticky()
        }

        StatusLineInstaller.forgetIfRemoved()
        installEditMenu()
        installStatusItem()
        configureHotKey(enabled: model.settings.hotKeyEnabled)
        if model.settings.launchAtLogin != LoginItem.isEnabled { LoginItem.set(model.settings.launchAtLogin) }

        edge.start()
        model.start()
        if wantsAlerts(model.settings) { notifier.requestPermission() }
        observeSettingsSheet()
    }

    private func apply(old: Preferences, new: Preferences) {
        if old.hotKeyEnabled != new.hotKeyEnabled { configureHotKey(enabled: new.hotKeyEnabled) }
        if old.launchAtLogin != new.launchAtLogin, let error = LoginItem.set(new.launchAtLogin) {
            model.loginItemFailed(error)
        }
        if wantsAlerts(new), !wantsAlerts(old) { notifier.requestPermission() }
        updateStatusButton()
    }

    /// Demo and manual numbers aren't worth interrupting anyone for.
    private func wantsAlerts(_ settings: Preferences) -> Bool {
        settings.alertStyle != .off && settings.dataMode == .live
    }

    private func readingsUpdated() {
        updateStatusButton()
        if isMenuOpen { updateGlance() }
        if wantsAlerts(model.shown) { notifier.update(model.readings) }
    }

    private func configureHotKey(enabled: Bool) {
        if enabled {
            if hotKey == nil {
                let key = HotKey { [weak self] in self?.model.toggleSticky() }
                let isFree = key.register()
                hotKey = isFree ? key : nil
                model.isHotKeyTaken = !isFree
            }
        } else {
            hotKey?.unregister()
            hotKey = nil
            model.isHotKeyTaken = false
        }
    }

    /// Make the panel key while the sheet is open so its fields accept typing.
    private func observeSettingsSheet() {
        withObservationTracking {
            _ = model.isSettingsOpen
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.model.isSettingsOpen { self.edge.settingsDidOpen() } else { self.edge.settingsDidClose() }
                self.edge.track()
                self.observeSettingsSheet()
            }
        }
    }

    /// Never seen, as this app has no menu bar of its own, but it's what makes
    /// ⌘C, ⌘V, ⌘A and ⌘Z work in text fields.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let holder = NSMenuItem()
        holder.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem()) // the first slot is always the app's own
        main.addItem(holder)
        NSApp.mainMenu = main
    }

    // MARK: Status item

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        updateStatusButton()

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(glanceItem)
        menu.addItem(.separator())
        menu.addItem(toggleItem)
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(item("Refresh Now", #selector(refreshNow), key: "r"))
        menu.addItem(.separator())
        menu.addItem(item("Quit Tokenrail", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        statusItem.menu = menu
    }

    /// The ring fills to the most urgent limit, with its number beside it.
    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        let shown = model.shown
        let summary = model.settings.menuBarDetail && shown.dataMode == .live
            ? MenuBarSummary.make(model.readings, currency: shown.currency.code, period: shown.period)
            : nil
        button.image = Self.statusImage(fraction: summary?.fraction ?? 0.75)
        button.title = summary.map { " " + $0.text } ?? ""
        button.toolTip = summary?.detail
        button.setAccessibilityLabel(summary.map { "Tokenrail. \($0.detail)" } ?? "Tokenrail")
    }

    /// Built on opening, so countdowns are current, and again when the refresh
    /// it starts has landed.
    func menuNeedsUpdate(_ menu: NSMenu) {
        updateGlance()
        toggleItem.title = model.isHeldOpen ? "Hide Rail" : "Show Rail"
        if model.settings.dataMode == .live { model.refresh() }
    }

    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }
    func menuDidClose(_ menu: NSMenu) { isMenuOpen = false }

    private func updateGlance() {
        let view = GlanceView(readings: model.readings, currency: model.shown.currency.code, period: model.shown.period)
        let host: NSHostingView<GlanceView>
        if let current = glanceItem.view as? NSHostingView<GlanceView> {
            host = current
            host.rootView = view
        } else {
            host = NSHostingView(rootView: view)
            glanceItem.view = host
        }
        host.setFrameSize(host.fittingSize)
    }

    private func item(_ title: String, _ action: Selector, key: String, modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target ?? self
        return item
    }

    @objc private func toggleRail() { model.toggleSticky() }
    @objc private func openSettings() { model.openSettings() }
    @objc private func refreshNow() { model.reloadEverything() }

    /// Template glyph: a ring filled clockwise from the top.
    private static func statusImage(fraction: Double) -> NSImage {
        let sweep = 360 * CGFloat(min(max(fraction, 0), 1))
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let centre = NSPoint(x: rect.midX, y: rect.midY)
            let track = NSBezierPath()
            track.appendArc(withCenter: centre, radius: 6.5, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.6
            NSColor.black.withAlphaComponent(0.35).setStroke()
            track.stroke()
            guard sweep > 0 else { return true }
            let arc = NSBezierPath()
            arc.appendArc(withCenter: centre, radius: 6.5, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
            arc.lineWidth = 2.4
            arc.lineCapStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

// Fast path for the Claude Code status line tap: runs on every status line
// refresh, so it must not touch AppKit, and gives up after 3 s no matter what.
if CommandLine.arguments.contains("--claude-statusline-tap") {
    alarm(3)
    ClaudeStatusLine.runTap()
    exit(0)
}
// `Tokenrail --claude-statusline install|uninstall|status`
if let flag = CommandLine.arguments.firstIndex(of: "--claude-statusline") {
    let action = CommandLine.arguments.indices.contains(flag + 1) ? CommandLine.arguments[flag + 1] : "status"
    exit(StatusLineCommand.run(action))
}

let app = NSApplication.shared
if let flag = CommandLine.arguments.firstIndex(of: "--snapshot") {
    let path = CommandLine.arguments.indices.contains(flag + 1) ? CommandLine.arguments[flag + 1] : "docs/images"
    MainActor.assumeIsolated { SnapshotMode.run(outputDirectory: URL(fileURLWithPath: path)) }
    exit(0)
}
if CommandLine.arguments.contains("--diagnose") {
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        await Diagnostics.run(arguments: CommandLine.arguments)
        done.signal()
    }
    done.wait()
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
