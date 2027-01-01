import SwiftUI
import TokenrailCore

/// A source in the panel: its shortest limit outside, its longest inside. A
/// dashed ring has no measured level. Sources without limits show spend
/// against their budget.
struct LimitRings: View {
    let reading: TrackerReading
    let size: CGFloat
    /// The limit the number below is about. Its ring stands out.
    var emphasised: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Level: Equatable {
        /// `nil` for one that isn't measured.
        var used: Double?
        var isQuiet = false
    }

    private var levels: [Level] {
        guard reading.hasLevel || !reading.quotas.isEmpty else { return [Level()] }
        guard reading.isQuota else { return [Level(used: min(max(reading.fraction, 0), 1))] }
        let windows = reading.quotas.filter { $0.windowMinutes != nil }.sorted { $0.windowMinutes! < $1.windowMinutes! }
        // Quotas per model have no window in common: only the tightest matters.
        let shown = windows.isEmpty ? [reading.bindingQuota].compactMap(\.self) : windows.count > 1 ? [windows[0], windows[windows.count - 1]] : windows
        guard !shown.isEmpty else { return [Level()] }
        let hasLoud = shown.contains { $0.name == emphasised }
        return shown.map { Level(used: $0.certainty == .current || $0.certainty == .atLeast ? $0.used : nil, isQuiet: hasLoud && $0.name != emphasised) }
    }

    var body: some View {
        let levels = levels
        ZStack {
            ring(levels[0], width: size * 0.08, inset: size * 0.045)
            if levels.count > 1 { ring(levels[1], width: size * 0.05, inset: size * 0.155) }
            ProviderGlyph(provider: reading.provider, tint: .white.opacity(reading.hasLevel ? 0.94 : 0.5))
                .frame(width: size * 0.3, height: size * 0.3)
        }
        .frame(width: size, height: size)
        .animation(Theme.animation(Theme.ringFill, reduceMotion: reduceMotion), value: levels)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ring(_ level: Level, width: CGFloat, inset: CGFloat) -> some View {
        if let used = level.used {
            Circle().inset(by: inset).stroke(Theme.track, lineWidth: width)
            Circle().inset(by: inset)
                .trim(from: 0, to: max(used, 0.0001))
                .stroke(reading.accent.tip.opacity(used <= 0.002 ? 0 : level.isQuiet ? 0.5 : 1), style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        } else {
            Circle().inset(by: inset)
                .stroke(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 5]))
        }
    }
}
