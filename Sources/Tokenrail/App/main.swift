import AppKit
import TokenrailCore

/// Menu-bar-less agent app (LSUIElement): the rail on the screen edge plus a
/// small status item for the things a rail can't do (quit, refresh).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var edge: EdgeController!
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?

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

        installStatusItem()
        configureHotKey(enabled: model.settings.hotKeyEnabled)
        if model.settings.launchAtLogin != LoginItem.isEnabled { LoginItem.set(model.settings.launchAtLogin) }

        edge.start()
        model.start()
        observeSettingsSheet()
    }

    private func apply(old: Preferences, new: Preferences) {
        if old.hotKeyEnabled != new.hotKeyEnabled { configureHotKey(enabled: new.hotKeyEnabled) }
        if old.launchAtLogin != new.launchAtLogin, let error = LoginItem.set(new.launchAtLogin) {
            model.saveState = .failed(error)
        }
    }

    private func configureHotKey(enabled: Bool) {
        if enabled {
            if hotKey == nil {
                hotKey = HotKey { [weak self] in self?.model.toggleSticky() }
                hotKey?.register()
            }
        } else {
            hotKey?.unregister()
            hotKey = nil
        }
    }

    /// Make the panel key while the sheet is open so its fields accept typing.
    private func observeSettingsSheet() {
        withObservationTracking {
            _ = model.isSettingsOpen
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.model.isSettingsOpen { self.edge.settingsDidOpen() } else { self.edge.panel.resignKey() }
                self.edge.track()
                self.observeSettingsSheet()
            }
        }
    }

    // MARK: Status item

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.statusImage()
        statusItem.button?.setAccessibilityLabel("Tokenrail")

        let menu = NSMenu()
        menu.addItem(item("Show Rail", #selector(toggleRail), key: "t", modifiers: [.control, .option]))
        menu.addItem(item("Settings…", #selector(openSettings), key: ","))
        menu.addItem(item("Refresh Now", #selector(refreshNow), key: "r"))
        menu.addItem(.separator())
        menu.addItem(item("Quit Tokenrail", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector, key: String, modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target ?? self
        return item
    }

    @objc private func toggleRail() { model.toggleSticky() }
    @objc private func openSettings() { model.openSettings() }
    @objc private func refreshNow() { model.refresh(force: true) }

    /// Template glyph: a ring at three quarters.
    private static func statusImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let centre = NSPoint(x: rect.midX, y: rect.midY)
            let track = NSBezierPath()
            track.appendArc(withCenter: centre, radius: 6.5, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.6
            NSColor.black.withAlphaComponent(0.35).setStroke()
            track.stroke()
            let arc = NSBezierPath()
            arc.appendArc(withCenter: centre, radius: 6.5, startAngle: 90, endAngle: -180, clockwise: true)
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
