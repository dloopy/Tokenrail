import AppKit
import SwiftUI
import TokenrailCore

/// Visual constants. The rail is a near-black slab that reads as a physical
/// object on any wallpaper; colour is reserved for the rings.
enum Theme {
    static let surface = Color(red: 0.035, green: 0.035, blue: 0.04)
    static let surfaceRaised = Color(red: 0.075, green: 0.075, blue: 0.085)
    static let hairline = Color.white.opacity(0.07)
    static let track = Color.white.opacity(0.085)
    static let primaryText = Color.white.opacity(0.94)
    static let secondaryText = Color.white.opacity(0.66)
    /// The faintest that still has 4.5:1 contrast on the slab.
    static let tertiaryText = Color.white.opacity(0.5)
    static let warning = Color.orange.opacity(0.9)

    /// Expansion and card morphs. Slightly under-damped for a liquid settle.
    static let morph = Animation.spring(response: 0.42, dampingFraction: 0.78)
    /// The panel under the menu bar. It can be turned around halfway.
    static let drop = Animation.spring(response: 0.34, dampingFraction: 1)
    static let dropClose = Animation.spring(response: 0.2, dampingFraction: 1)
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.7)
    /// Hover highlights and other small fades.
    static let fade = Animation.easeOut(duration: 0.15)
    static let ringFill = Animation.spring(response: 0.9, dampingFraction: 0.86)

    static func animation(_ base: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : base
    }

    /// Outside a view, where there's no environment to read the setting from.
    @MainActor static func animation(_ base: Animation) -> Animation {
        animation(base, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

extension Accent {
    /// Start → end of the ring sweep.
    var colors: [Color] {
        switch self {
        case .violet: [Color(red: 0.42, green: 0.32, blue: 0.95), Color(red: 0.71, green: 0.56, blue: 1.0)]
        case .coral: [Color(red: 0.93, green: 0.22, blue: 0.33), Color(red: 1.0, green: 0.42, blue: 0.45)]
        case .mint: [Color(red: 0.12, green: 0.72, blue: 0.58), Color(red: 0.36, green: 0.95, blue: 0.78)]
        case .amber: [Color(red: 0.95, green: 0.55, blue: 0.12), Color(red: 1.0, green: 0.78, blue: 0.32)]
        case .sky: [Color(red: 0.18, green: 0.52, blue: 0.98), Color(red: 0.42, green: 0.78, blue: 1.0)]
        }
    }

    var tip: Color { colors[1] }
}
