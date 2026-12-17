import SwiftUI
import TokenrailCore

/// Content of the card that extrudes from the rail: title, spent / left (or
/// quota used / time to reset), a per-model breakdown, provenance and a
/// sparkline for the period.
struct DetailCard: View {
    let reading: TrackerReading
    let currency: CurrencyCode
    let isPinned: Bool
    let onPin: () -> Void

    /// One row of the per-model breakdown.
    struct Line: Identifiable, Equatable {
        var id: String
        var name: String
        var value: String
        /// Bar fill, 0 … 1.
        var fill: Double
    }

    /// Breakdown rows, shared with `RailLayout` so the card's outline is
    /// exactly as tall as its content. Money: largest models first, the tail
    /// folded into "Other". Quotas: tightest first.
    static func lines(for reading: TrackerReading, currency: CurrencyCode) -> [Line] {
        guard reading.state == .ready else { return [] }
        let limit = RailLayout.maxCardRows
        if reading.isQuota {
            return reading.quotas.prefix(limit).map {
                Line(id: $0.name, name: $0.name, value: Format.percent($0.used), fill: $0.used)
            }
        }
        var models = reading.models
        if models.count > limit {
            let tail = models[(limit - 1)...]
            models = Array(models.prefix(limit - 1))
            models.append(ModelLine(
                id: "other", name: "\(tail.count) other models",
                spent: tail.reduce(0) { $0 + $1.spent }, share: tail.reduce(0) { $0 + $1.share },
                tokens: tail.reduce(0) { $0 + $1.tokens }
            ))
        }
        return models.map {
            Line(id: $0.id, name: $0.name, value: Format.money($0.spent, currency: currency), fill: $0.share)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(reading.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                PinButton(isPinned: isPinned, action: onPin)
            }

            Spacer(minLength: 6)

            switch reading.state {
            case .ready:
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    if reading.isQuota {
                        Metric(value: Format.percent(reading.fraction), caption: "Quota used", number: reading.fraction)
                        if let reset = reading.bindingQuota?.resetsAt {
                            Metric(value: Format.countdown(to: reset), caption: "Until reset", number: reset.timeIntervalSinceReferenceDate)
                        }
                    } else {
                        Metric(value: Format.money(reading.spent, currency: currency), caption: "Spent", number: reading.spent)
                        if reading.isOverBudget {
                            Metric(value: Format.money(reading.overBy, currency: currency), caption: "Over", number: reading.overBy, tint: reading.accent.tip)
                        } else {
                            Metric(value: Format.money(reading.left, currency: currency), caption: "Left", number: reading.left)
                        }
                    }
                }

                let lines = Self.lines(for: reading, currency: currency)
                if !lines.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            BreakdownRow(line: line, accent: reading.accent, rank: index)
                        }
                    }
                    .padding(.top, RailLayout.cardRowsGap)
                }
            case .loading(let progress):
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress.map { "Indexing logs · \(Int($0 * 100))%" } ?? "Loading…")
                        .font(.system(size: 17, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.primaryText)
                        .contentTransition(.numericText())
                    Text("First run reads your local history once")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiaryText)
                }
            case .failed(let why):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Unavailable")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Theme.primaryText)
                    Text(why)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.orange.opacity(0.9))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 6)

            HStack(alignment: .bottom, spacing: 8) {
                Text(reading.sourceLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if reading.series.count > 1 {
                    Sparkline(values: reading.series, accent: reading.accent)
                        .frame(width: 58, height: 16)
                }
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 16)
        .padding(.vertical, 16)
        .accessibilityElement(children: .combine)
    }
}

/// "Claude Opus 5.5 ········ €5.82" over a hairline bar showing its share.
/// Bars grow in one after another when the card opens.
private struct BreakdownRow: View {
    let line: DetailCard.Line
    let accent: Accent
    let rank: Int
    @State private var grown = SnapshotMode.isActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(line.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(rank == 0 ? Theme.primaryText : Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(line.value)
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.primaryText)
                    .contentTransition(.numericText())
            }
            GeometryReader { geo in
                let fill = CGFloat(min(max(line.fill, 0), 1))
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.07))
                    Capsule()
                        .fill(LinearGradient(colors: accent.colors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(fill > 0 ? 3 : 0, geo.size.width * fill * (grown ? 1 : 0)))
                        .opacity(1 - Double(rank) * 0.16)
                }
            }
            .frame(height: 3)
        }
        .frame(height: RailLayout.cardRowHeight, alignment: .top)
        .onAppear {
            guard !grown else { return }
            withAnimation(Theme.animation(Theme.morph, reduceMotion: reduceMotion).delay(0.12 + Double(rank) * 0.05)) { grown = true }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Metric: View {
    let value: String
    let caption: String
    let number: Double
    var tint: Color = Theme.primaryText

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.system(size: 27, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText(value: number))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

private struct PinButton: View {
    let isPinned: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isPinned ? .white : .white.opacity(hovering ? 0.9 : 0.5))
                .rotationEffect(.degrees(isPinned || reduceMotion ? 0 : 40))
                .frame(width: 26, height: 26)
                .background(Circle().fill(.white.opacity(isPinned ? 0.14 : (hovering ? 0.08 : 0))))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressScaleStyle(scale: 0.85))
        .onHover { hovering = $0 }
        .animation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion), value: isPinned)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(isPinned ? "Unpin" : "Keep this card open")
        .accessibilityLabel(isPinned ? "Unpin card" : "Pin card")
    }
}

/// Smoothed area sparkline that draws itself in from the left.
struct Sparkline: View {
    let values: [Double]
    let accent: Accent
    @State private var progress: CGFloat = SnapshotMode.isActive ? 1 : 0

    var body: some View {
        let peak = max(values.max() ?? 0, 0.000_001)
        let points = values.enumerated().map { index, value in
            CGPoint(x: CGFloat(index) / CGFloat(max(values.count - 1, 1)), y: 1 - CGFloat(value / peak))
        }
        GeometryReader { geo in
            let scaled = points.map { CGPoint(x: $0.x * geo.size.width, y: 1 + $0.y * (geo.size.height - 2)) }
            ZStack {
                smooth(scaled, closeTo: geo.size.height)
                    .fill(LinearGradient(colors: [accent.tip.opacity(0.35), accent.tip.opacity(0)], startPoint: .top, endPoint: .bottom))
                smooth(scaled, closeTo: nil)
                    .trim(from: 0, to: progress)
                    .stroke(accent.tip, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            }
            .mask(Rectangle().scaleEffect(x: progress, y: 1, anchor: .leading))
        }
        .onAppear { withAnimation(.easeOut(duration: 0.7).delay(0.15)) { progress = 1 } }
        .accessibilityHidden(true)
    }

    private func smooth(_ points: [CGPoint], closeTo baseline: CGFloat?) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in 1..<points.count {
            let previous = points[i - 1]
            let current = points[i]
            let mid = (previous.x + current.x) / 2
            path.addCurve(to: current, control1: CGPoint(x: mid, y: previous.y), control2: CGPoint(x: mid, y: current.y))
        }
        if let baseline, let last = points.last {
            path.addLine(to: CGPoint(x: last.x, y: baseline))
            path.addLine(to: CGPoint(x: first.x, y: baseline))
            path.closeSubpath()
        }
        return path
    }
}
