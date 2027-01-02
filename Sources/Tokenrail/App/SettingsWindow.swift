import AppKit
import SwiftUI

/// Escape closes it, as ⌘W does.
private final class EscapableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// Settings in a window of its own, whatever else of the app is showing.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?

    static let size = NSSize(width: 440, height: 680)

    init(model: AppModel) {
        self.model = model
    }

    func show() {
        let window = window ?? make()
        self.window = window
        if !window.isVisible { KeyboardFocus.shared.windowOpened() }
        // An agent app has to ask for the keyboard.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // In case macOS didn't let it: the window should still be in sight.
        window.orderFrontRegardless()
    }

    private func make() -> NSWindow {
        let window = EscapableWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Tokenrail Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Theme.surface)
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = NSHostingView(rootView: SettingsSheet(model: model).ignoresSafeArea())
        window.setContentSize(Self.size)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) { model.settingsClosed() }
}
