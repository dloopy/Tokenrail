import AppKit
import SwiftUI
import Testing
import TokenrailCore
@testable import Tokenrail

@Suite("Keyboard focus", .serialized)
@MainActor
struct KeyboardFocusTests {
    private func key(_ code: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
        )!
    }

    private func click() -> NSEvent {
        NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test("The ring shows from a press of Tab until the next click")
    func ringFollowsTab() {
        let focus = KeyboardFocus()
        #expect(!focus.isVisible)
        focus.handle(key(0)) // typing isn't moving around
        #expect(!focus.isVisible)
        focus.handle(key(48))
        #expect(focus.isVisible)
        focus.handle(key(49)) // space, on what Tab led to
        #expect(focus.isVisible)
        focus.handle(click())
        #expect(!focus.isVisible)
    }

    /// Two pictures of Settings with a control focused: nothing may be drawn
    /// around it until Tab has been pressed.
    @Test("A window opens without a ring", .enabled("buttons only take focus with Keyboard navigation on in macOS") { @MainActor in NSApplication.shared.isFullKeyboardAccessEnabled })
    func opensWithoutRing() throws {
        _ = NSApplication.shared
        KeyboardFocus.shared.windowOpened()
        let button = Button("General") {}.buttonStyle(.plain).focusRing(radius: 6).frame(width: 120, height: 60).background(.black).focusEffectDisabled()
        let window = SnapshotMode.window(button, size: CGSize(width: 120, height: 60))
        defer { window.orderOut(nil) }
        func settled() -> Data? {
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep.tiffRepresentation
        }
        let opened = try #require(settled())
        KeyboardFocus.shared.handle(click())
        #expect(settled() == opened)
        KeyboardFocus.shared.handle(key(48))
        #expect(settled() != opened)
        KeyboardFocus.shared.handle(click())
        #expect(settled() == opened)
    }

    /// A chart can also come up because the numbers changed.
    @Test("A new chart doesn't take the focus from where Tab led")
    func tabKeepsItsPlace() throws {
        _ = NSApplication.shared
        let quota = QuotaUsage(name: "5-hour limit", used: 0.5, resetsAt: Date().addingTimeInterval(7_200), windowMinutes: 300)
        let chart = try #require(LimitChart.make(quota, points: [], now: Date()))
        let state = DropState()
        KeyboardFocus.shared.handle(key(48))
        defer { KeyboardFocus.shared.handle(click()) }
        let view = LimitChartView(chart: chart, name: quota.name, accent: .coral, isMinimum: false, clock: .current, takesKeyboard: true, asked: Binding { state.inspected } set: { state.inspected = $0 })
        let window = SnapshotMode.window(view.focusEffectDisabled(), size: CGSize(width: 400, height: 120))
        defer { window.orderOut(nil) }
        window.makeFirstResponder(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        SnapshotMode.press(.leftArrow, in: window)
        #expect(state.inspected == nil)
    }

    @Test("The arrow keys move along the chart as soon as it's there")
    func arrowsWorkAtOnce() throws {
        _ = NSApplication.shared
        KeyboardFocus.shared.windowOpened()
        let now = Date()
        let quota = QuotaUsage(name: "5-hour limit", used: 0.5, resetsAt: now.addingTimeInterval(7_200), windowMinutes: 300)
        let chart = try #require(LimitChart.make(quota, points: [], now: now))
        let state = DropState()
        let view = HStack {
            Button("First") {}
            LimitChartView(chart: chart, name: quota.name, accent: .coral, isMinimum: false, clock: .current, takesKeyboard: true, asked: Binding { state.inspected } set: { state.inspected = $0 })
        }
        let window = SnapshotMode.window(view, size: CGSize(width: 400, height: 120))
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        SnapshotMode.press(.leftArrow, in: window)
        let asked = try #require(state.inspected)
        #expect(abs(asked.timeIntervalSince(now) + 300) < 1)
        // And Escape still reaches the panel, which closes.
        SnapshotMode.press(.escape, in: window)
        #expect(window.wasCancelled)
    }
}
