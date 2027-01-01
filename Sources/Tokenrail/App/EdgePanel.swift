import AppKit
import SwiftUI
import TokenrailCore

/// Borderless, non-activating, transparent panel hugging the right screen
/// edge. It floats over every Space and full-screen app, never steals focus
/// on hover, and becomes key only while the settings sheet needs typing.
final class EdgePanel: NSPanel {
    var allowsKey: () -> Bool = { false }

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }

    override var canBecomeKey: Bool { allowsKey() }
    override var canBecomeMain: Bool { false }
}

/// Clicks land on the first try even though the panel is never key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the panel and decides, from the pointer position alone, when the rail
/// wakes, which ring is hovered, when to collapse, and where clicks may land.
///
/// Hit-testing uses `RailLayout`, the same geometry the view draws with. The
/// panel ignores mouse events everywhere except the visible slab, so the
/// transparent area never blocks the apps underneath.
@MainActor
final class EdgeController {
    private let model: AppModel
    let panel = EdgePanel()
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var poll: Timer?
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    private var observers: [any NSObjectProtocol] = []

    static let panelWidth: CGFloat = 640
    static let dwell: TimeInterval = 0.09
    static let grace: TimeInterval = 0.45

    init(model: AppModel) {
        self.model = model
        let host = FirstMouseHostingView(rootView: SidebarView(model: model))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.allowsKey = { [weak model] in
            MainActor.assumeIsolated { model?.isSettingsOpen ?? false }
        }
    }

    func start() {
        reposition()
        panel.orderFrontRegardless()

        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.track() }
            return event
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reposition()
                self?.model.reload()
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.orderFrontRegardless() }
        })
        track()
    }

    /// Full height of the screen's usable area, flush with its right edge.
    /// Prefers the built-in display, since that's where the rail lives on a laptop.
    func reposition() {
        let screen = NSScreen.screens.first { $0.isBuiltIn } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.maxX - Self.panelWidth, y: visible.minY, width: Self.panelWidth, height: visible.height)
        panel.setFrame(frame, display: true)
    }

    /// Called on every pointer event and on a 30 Hz poll while open.
    func track() {
        let mouse = NSEvent.mouseLocation
        let frame = panel.frame
        let local = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
        let layout = model.layout(for: frame.size)
        let inside = interactiveRects(layout).contains { $0.contains(local) }

        panel.ignoresMouseEvents = !(inside || model.isDragging)

        if model.isSettingsOpen || model.isDragging {
            cancelCollapse()
            return
        }

        if model.isExpanded {
            if inside {
                cancelCollapse()
                if let index = layout.ringIndex(at: local), model.readings.indices.contains(index) {
                    model.hover(model.readings[index].id)
                } else if layout.cardRect(model.activeCardIndex ?? -1).contains(local) {
                    // Keep the current card while the pointer is on it.
                } else if !layout.railRect().contains(local) {
                    model.hover(nil)
                }
            } else {
                if model.hoveredID != nil { model.hover(nil) }
                scheduleCollapse()
            }
        } else if layout.hotZone.contains(local), NSEvent.pressedMouseButtons == 0 {
            // Not while dragging: that's someone scrolling, selecting or
            // resizing a window at the edge.
            scheduleExpand()
        } else {
            expandWork?.cancel()
        }
        updatePolling()
    }

    private func interactiveRects(_ layout: RailLayout) -> [CGRect] {
        if model.isSettingsOpen {
            return [layout.settingsRect.insetBy(dx: -4, dy: -4), layout.gearRect().insetBy(dx: -6, dy: -6)]
        }
        guard model.isExpanded else { return [] }
        let span = layout.railSpan(withCardAt: model.activeCardIndex)
        var rail = layout.railRect()
        rail.origin.y = span.top - RailLayout.edgeFillet
        rail.size.height = span.bottom - span.top + RailLayout.edgeFillet * 2
        var rects = [rail.insetBy(dx: -10, dy: 0), layout.gearRect(withCardAt: model.activeCardIndex).insetBy(dx: -8, dy: -8)]
        if let index = model.activeCardIndex { rects.append(layout.cardRect(index).insetBy(dx: -8, dy: -4)) }
        return rects
    }

    private func scheduleExpand() {
        guard expandWork == nil || expandWork?.isCancelled == true else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.expandWork = nil
                let mouse = NSEvent.mouseLocation
                guard mouse.x >= self.panel.frame.maxX - 4, NSEvent.pressedMouseButtons == 0 else { return }
                self.model.setExpanded(true)
                self.updatePolling()
            }
        }
        expandWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dwell, execute: work)
    }

    private func scheduleCollapse() {
        guard model.settings.autoHide, !model.isSticky, model.settings.pinnedTrackerID == nil else { return }
        guard collapseWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.collapseWork = nil
                self.model.setExpanded(false)
                self.track()
            }
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.grace, execute: work)
    }

    private func cancelCollapse() {
        collapseWork?.cancel()
        collapseWork = nil
    }

    /// Mouse-moved events stop arriving in some states (another app's modal
    /// tracking loop, Mission Control); a light poll while open keeps hover
    /// and collapse honest. Idle when collapsed.
    private func updatePolling() {
        let needs = model.isExpanded || model.isSettingsOpen
        if needs, poll == nil {
            let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.track() }
            }
            timer.tolerance = 0.01
            RunLoop.main.add(timer, forMode: .common)
            poll = timer
        } else if !needs, let timer = poll {
            timer.invalidate()
            poll = nil
        }
    }

    func settingsDidOpen() {
        panel.ignoresMouseEvents = false
        panel.makeKey()
        updatePolling()
    }

    /// Gives typing back to the app underneath. AppKit only does that when the
    /// key window leaves the screen.
    func settingsDidClose() {
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }
}

extension NSScreen {
    var isBuiltIn: Bool {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }
}
