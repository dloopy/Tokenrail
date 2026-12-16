import SwiftUI
import TokenrailCore

/// One budget ring: track, gradient sweep with a glowing tip, an overflow lap
/// when over budget, and the provider glyph at the centre.
struct UsageRing: View {
    let reading: TrackerReading
    let isActive: Bool
    let isRevealed: Bool
    let revealDelay: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double

    init(reading: TrackerReading, isActive: Bool, isRevealed: Bool, revealDelay: Double) {
        self.reading = reading
        self.isActive = isActive
        self.isRevealed = isRevealed
        self.revealDelay = revealDelay
        // Snapshots render one frame, so they start at the final value.
        let settled = isRevealed && SnapshotMode.isActive
        _shown = State(initialValue: settled && reading.state == .ready ? reading.fraction : 0)
    }

    private var target: Double {
        switch reading.state {
        case .ready: reading.fraction
        case .loading, .failed: 0
        }
    }

    var body: some View {
        let lineWidth = RailLayout.ringStroke
        let first = min(max(shown, 0), 1)
        let overflow = min(max(shown - 1, 0), 1)
        let colors = reading.accent.colors

        ZStack {
            // Sweep layers start at 12 o'clock.
            ZStack {
                Circle()
                    .stroke(Theme.track, lineWidth: lineWidth)

                if case .loading(let progress) = reading.state {
                    LoadingArc(progress: progress, color: reading.accent.tip, lineWidth: lineWidth)
                }

                Circle()
                    .trim(from: 0, to: max(first, 0.0001))
                    .stroke(
                        AngularGradient(colors: [colors[0], colors[1]], center: .center, startAngle: .degrees(0), endAngle: .degrees(360 * max(first, 0.05))),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .opacity(first > 0.002 ? 1 : 0)

                if overflow > 0 {
                    Circle()
                        .trim(from: 0, to: overflow)
                        .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: lineWidth * 0.55, lineCap: .round))
                        .shadow(color: reading.accent.tip.opacity(0.9), radius: 6)
                }

                // Glowing tip on the leading end of the sweep (drawn at 3
                // o'clock, which the -90° rotation turns into the sweep start).
                if first > 0.02 {
                    Circle()
                        .fill(colors[1])
                        .frame(width: lineWidth * 1.15, height: lineWidth * 1.15)
                        .shadow(color: colors[1].opacity(isActive ? 0.95 : 0.6), radius: isActive ? 7 : 4)
                        .offset(x: RailLayout.ringDiameter / 2)
                        .rotationEffect(.degrees(360 * first))
                }
            }
            .rotationEffect(.degrees(-90))

            ProviderGlyph(provider: reading.provider, spin: isActive && reading.provider == .anthropic)
                .frame(width: 25, height: 25)
                .opacity(isDimmed ? 0.5 : 1)

            if case .failed = reading.state {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Theme.surface, lineWidth: 2))
                    .offset(x: RailLayout.ringDiameter * 0.36, y: -RailLayout.ringDiameter * 0.36)
            }
        }
        .frame(width: RailLayout.ringDiameter, height: RailLayout.ringDiameter)
        .scaleEffect(isActive ? 1.07 : 1)
        .animation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion), value: isActive)
        .onAppear { sync(animated: true) }
        .onChange(of: target) { sync(animated: true) }
        .onChange(of: isRevealed) { sync(animated: true) }
    }

    private var isDimmed: Bool {
        if case .failed = reading.state { return true }
        return false
    }

    private func sync(animated: Bool) {
        let value = isRevealed ? target : 0
        if reduceMotion || !animated {
            shown = value
        } else {
            withAnimation(Theme.ringFill.delay(isRevealed ? revealDelay : 0)) { shown = value }
        }
    }
}

/// Indeterminate (or determinate) arc while data is loading or indexing.
private struct LoadingArc: View {
    let progress: Double?
    let color: Color
    let lineWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let head = progress.map { min(max($0, 0.03), 1) } ?? 0.22
            Circle()
                .trim(from: 0, to: head)
                .stroke(color.opacity(0.55), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(progress == nil && !reduceMotion ? (t * 300).truncatingRemainder(dividingBy: 360) : 0))
        }
    }
}
