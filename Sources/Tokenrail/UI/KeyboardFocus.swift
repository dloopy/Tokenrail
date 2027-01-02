import AppKit
import SwiftUI

/// Whether someone is moving through the controls with the Tab key.
///
/// With "Keyboard navigation" on in macOS, a window gives its first control the
/// focus as soon as it opens, and a click doesn't take it away. The system would
/// draw a box around it all that time. So the app draws its own ring, and only
/// while it tells you something: from a press of Tab until the next click.
@MainActor
@Observable
final class KeyboardFocus {
    static let shared = KeyboardFocus()
    private(set) var isVisible = false
    @ObservationIgnored private var monitor: Any?

    private static let tabKey: UInt16 = 48

    /// Call when a window comes up: nobody has pressed anything in it yet.
    func windowOpened() {
        isVisible = false
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated { KeyboardFocus.shared.handle(event) }
            return event
        }
    }

    func handle(_ event: NSEvent) {
        let now = event.type == .keyDown ? isVisible || event.keyCode == Self.tabKey : false
        if now != isVisible { isVisible = now }
    }
}

/// Goes on the control itself: macOS doesn't tell a button's style about focus.
private struct FocusRing: ViewModifier {
    let radius: CGFloat
    /// Between the control and the ring.
    let gap: CGFloat
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content.focused($isFocused).scrolledTo(when: isFocused).overlay {
            if isFocused, KeyboardFocus.shared.isVisible {
                RoundedRectangle(cornerRadius: radius + gap, style: .circular)
                    .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                    .padding(-gap)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// SwiftUI doesn't scroll to what Tab leads to.
private struct ScrolledTo: ViewModifier {
    let isFocused: Bool
    @Namespace private var id
    @Environment(\.scrollToFocus) private var scroll

    func body(content: Content) -> some View {
        content.id(id).onChange(of: isFocused) {
            if isFocused, KeyboardFocus.shared.isVisible { scroll?(id) }
        }
    }
}

extension EnvironmentValues {
    /// Set by a scroll view around the controls.
    @Entry var scrollToFocus: (@MainActor (Namespace.ID) -> Void)?
}

extension View {
    func scrolledTo(when isFocused: Bool) -> some View { modifier(ScrolledTo(isFocused: isFocused)) }
    func focusRing(radius: CGFloat, gap: CGFloat = 3) -> some View { modifier(FocusRing(radius: radius, gap: gap)) }
}

/// A capsule with a word on it. All of it can be clicked, and all of it gives.
struct CapsuleButtonStyle: ButtonStyle {
    var isProminent = true
    var height: CGFloat = 28
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height > 30 ? 13 : 12, weight: .semibold))
            .foregroundStyle(isProminent ? .black : Theme.primaryText)
            .padding(.horizontal, height > 30 ? 14 : 12)
            .frame(height: height)
            .background(Capsule().fill(.white.opacity(isProminent ? (isHovered ? 0.88 : 1) : (isHovered ? 0.14 : 0.09))))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(Theme.animation(Theme.press, reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(Theme.fade, value: isHovered)
            .onHover { isHovered = $0 }
    }
}
