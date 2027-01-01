import AppKit
import SwiftUI
import TokenrailCore

/// Agent app (LSUIElement): a status item that keeps the most urgent limit in
/// sight, the panel that hangs from it and, if wanted, the rail on the edge.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var drop: DropController!
    private var settingsWindow: SettingsWindow!
    /// Only while the rail is on.
    private var edge: EdgeController?
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private let notifier = Notifier()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let support = SecureFile.supportDirectory()
        let logStore = LogUsageStore(
            roots: LogUsageStore.defaultRoots(),
            indexURL: support.appending(path: "usage-index.plist")
        )
        model = AppModel(store: SettingsStore(), secrets: KeychainSecretStore(), logStore: logStore, trailURL: support.appending(path: "limit-trail.json"))
        settingsWindow = SettingsWindow(model: model)

        model.onSettingsApplied = { [weak self] old, new in
            self?.apply(old: old, new: new)
        }

        model.onReadingsUpdated = { [weak self] in self?.readingsUpdated() }
        model.onSettingsOpened = { [weak self] in self?.settingsWindow.show() }
        notifier.onOpen = { [weak self] in self?.drop.open() }
        notifier.onDrop = { [weak self] in self?.drop.tell($0, else: $1) }

        StatusLineInstaller.forgetIfRemoved()
        installEditMenu()
        installStatusItem()
        configureHotKey(enabled: model.settings.hotKeyEnabled)
        if model.settings.launchAtLogin != LoginItem.isEnabled { LoginItem.set(model.settings.launchAtLogin) }

        updateRail()
        model.start()
        if wantsAlerts(model.settings) { notifier.requestPermission() }
        observeWaking()
    }

    /// A change made a moment ago may not be saved yet.
    func applicationWillTerminate(_ notification: Notification) { model.settingsClosed() }

    /// The rail's panel and pointer tracking exist only while it's on.
    private func updateRail() {
        if model.settings.showsRail, edge == nil {
            edge = EdgeController(model: model)
            edge?.start()
        } else if !model.settings.showsRail, let edge {
            edge.stop()
            self.edge = nil
            model.isSticky = false
            model.setExpanded(false)
        }
    }

    private func observeWaking() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.reload() }
        }
    }

    private func apply(old: Preferences, new: Preferences) {
        if old.hotKeyEnabled != new.hotKeyEnabled { configureHotKey(enabled: new.hotKeyEnabled) }
        if old.launchAtLogin != new.launchAtLogin, let error = LoginItem.set(new.launchAtLogin) {
            model.loginItemFailed(error)
        }
        if wantsAlerts(new), !wantsAlerts(old) { notifier.requestPermission() }
        updateRail()
        updateStatusButton()
    }

    /// Demo and manual numbers aren't worth interrupting anyone for.
    private func wantsAlerts(_ settings: Preferences) -> Bool {
        settings.alertStyle != .off && settings.dataMode == .live
    }

    private func readingsUpdated() {
        updateStatusButton()
        if wantsAlerts(model.shown) { notifier.update(model.readings, style: model.settings.alertStyle) }
    }

    private func configureHotKey(enabled: Bool) {
        if enabled {
            if hotKey == nil {
                let key = HotKey { [weak self] in self?.drop.toggle() }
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

    /// Never seen, as this app has no menu bar of its own, but it's what makes
    /// ⌘C, ⌘V, ⌘A and ⌘Z work in text fields, and ⌘W in Settings.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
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
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemPressed)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        drop = DropController(model: model, item: statusItem)
        drop.onSettings = { [weak self] in self?.model.openSettings() }
        drop.onMenu = { [weak self] in self?.showMenu() }
        updateStatusButton()
    }

    @objc private func statusItemPressed() {
        let event = NSApp.currentEvent
        guard event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true else { return drop.toggle() }
        showMenu()
    }

    private func showMenu() {
        drop.close()
        // Set only for this click: with a menu, the item never reports one.
        statusItem.menu = contextMenu()
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Refresh Now", #selector(refreshNow), key: "r"))
        if model.settings.showsRail {
            menu.addItem(item(model.isHeldOpen ? "Hide Rail" : "Show Rail", #selector(toggleRail), key: ""))
        }
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Tokenrail", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        return menu
    }

    /// The ring fills to the most urgent limit, with its number beside it.
    /// Dashed while there's nothing real to show.
    private func updateStatusButton() {
        guard let button = statusItem?.button else { return }
        let shown = model.shown
        let summary = shown.dataMode == .live
            ? MenuBarSummary.make(model.readings, currency: shown.currency.code, period: shown.period)
            : nil
        let text = model.settings.menuBarDetail ? summary?.text ?? "" : ""
        let fraction = summary?.fraction ?? 0, isMeasured = summary?.isMeasured ?? false
        button.image = Self.statusImage(fraction: fraction, isMeasured: isMeasured)
        button.title = text.isEmpty ? "" : " " + text
        button.toolTip = summary?.detail
        button.setAccessibilityLabel(summary.map { "Tokenrail. \($0.detail)" } ?? "Tokenrail")
        drop.update(text: text, fraction: fraction, isMeasured: isMeasured)
    }

    private func item(_ title: String, _ action: Selector, key: String, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        return item
    }

    @objc private func toggleRail() { model.toggleSticky() }
    @objc private func openSettings() { model.openSettings() }
    @objc private func refreshNow() { model.reloadEverything() }

    /// Template glyph: a ring filled clockwise from the top, or dashed when its
    /// level is a guess.
    private static func statusImage(fraction: Double, isMeasured: Bool) -> NSImage {
        let sweep = 360 * CGFloat(min(max(fraction, 0), 1))
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let centre = NSPoint(x: rect.midX, y: rect.midY)
            let track = NSBezierPath()
            track.appendArc(withCenter: centre, radius: 6.5, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.6
            if !isMeasured { track.setLineDash([2, 2.2], count: 2, phase: 0) }
            NSColor.black.withAlphaComponent(isMeasured ? 0.35 : 0.8).setStroke()
            track.stroke()
            guard sweep > 0, isMeasured else { return true }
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
