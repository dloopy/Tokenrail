import SwiftUI
import TokenrailCore

/// Content of the card that extrudes from the rail.
///
/// Every number says what it's measured against: the context line spells out
/// what the ring's percentage means, plan limits come with their reset time,
/// and the period chip in the header switches between today, 7 and 30 days.
struct DetailCard: View {
    let reading: TrackerReading
    /// The settings the reading was made with.
    let shown: Preferences
    let isPinned: Bool
    let onPin: () -> Void
    let onCyclePeriod: () -> Void

    /// One row under the headline: a plan limit or a model's spend.
    struct Line: Identifiable, Equatable {
        var id: String
        var name: String
        var value: String
        /// Bar fill, 0 … 1.
        var fill: Double
        /// Quiet suffix after the name, e.g. "↻ 3d 4h".
        var detail: String?
        var isPlaceholder = false
    }

    static let contextHeight: CGFloat = 18

    /// Rows under the headline, shared with `RailLayout` so the outline is
    /// exactly as tall as the content. Plan limits first (tightest wins the
    /// ring), then models by spend with the tail folded into "N other models".
    static func lines(for reading: TrackerReading, shown: Preferences) -> [Line] {
        guard reading.state == .ready else { return [] }
        let currency = shown.currency.code
        let limit = RailLayout.maxCardRows
        var lines: [Line] = reading.quotas.prefix(3).map { quota in
            Line(
                id: "quota:" + quota.name, name: quota.name, value: quota.percentText, fill: quota.isKnown ? quota.used : 0,
                detail: quota.certainty == .assumed ? "should have reset" : quota.isKnown
                    ? quota.resetsAt.map { "↻ " + Format.countdown(to: $0) }
                    : quota.observedAt.map { "last read \(Format.age(of: $0))" }
            )
        }
        guard reading.hasCost, shown.dataMode == .live else { return lines }

        let room = max(1, limit - lines.count)
        var models = reading.models
        if models.count > room {
            let tail = models[(room - 1)...]
            models = Array(models.prefix(room - 1))
            models.append(ModelLine(
                id: "other", name: "\(tail.count) other models",
                spent: tail.reduce(0) { $0 + $1.spent }, share: tail.reduce(0) { $0 + $1.share },
                tokens: tail.reduce(0) { $0 + $1.tokens }
            ))
        }
        lines += models.map {
            Line(id: $0.id, name: $0.name, value: Format.money($0.spent, currency: currency), fill: $0.share)
        }
        if models.isEmpty {
            lines.append(Line(id: "empty", name: "No model usage in this period", value: "", fill: 0, isPlaceholder: true))
        }
        return lines
    }

    /// What the ring's percentage means, in a few words.
    static func context(for reading: TrackerReading, shown: Preferences) -> String? {
        guard shown.dataMode == .live, reading.state == .ready else { return nil }
        if reading.isQuota {
            // Where the limit is heading beats explaining the ring.
            if let quota = reading.quotas.mostUrgent(), let pace = quota.paceText(withReset: false) {
                return reading.quotas.count > 1 ? "\(quota.shortName): \(pace.prefix(1).lowercased())\(pace.dropFirst())" : pace
            }
            if reading.bindingQuota == nil, reading.hasCost { return "No reading since you last used it" }
            // "44%+" needs explaining more than the ring does.
            if let quota = reading.bindingQuota, quota.certainty == .atLeast, let seen = quota.observedAt {
                return "At least this much, read \(Format.age(of: seen))"
            }
            return reading.quotas.count > 1 ? "Ring shows the tightest limit" : nil
        }
        guard reading.hasCost else { return nil }
        let share = Format.percent(reading.budgetFraction)
        switch reading.budgetBasis {
        case .typicalDay: return "Ring: \(share) of a typical \(shown.period.noun)"
        case .fixed: return "Ring: \(share) of your budget"
        }
    }

    /// Card height for `reading`; `RailLayout` uses it for the outline.
    static func height(for reading: TrackerReading, shown: Preferences) -> CGFloat {
        let rows = lines(for: reading, shown: shown).count
        let context = Self.context(for: reading, shown: shown) == nil ? 0 : contextHeight
        return RailLayout.cardHeight(rows: rows) + context
    }

    private var currency: CurrencyCode { shown.currency.code }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(reading.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                PeriodChip(period: shown.period, action: onCyclePeriod)
                PinButton(isPinned: isPinned, action: onPin)
            }

            Spacer(minLength: 6)

            switch reading.state {
            case .ready:
                HStack(alignment: .firstTextBaseline, spacing: 22) { metrics }

                if let context = Self.context(for: reading, shown: shown) {
                    Text(context)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(reading.quotas.contains { $0.isAtRisk() } ? Theme.warning : Theme.tertiaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(height: Self.contextHeight, alignment: .bottomLeading)
                }

                let lines = Self.lines(for: reading, shown: shown)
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
                    if progress != nil {
                        Text("First run reads your local history once")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
            case .failed(let why):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Unavailable")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Theme.primaryText)
                    Text(why)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warning)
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

    /// The two headline figures. Plan-limited sources lead with the limit
    /// that's closest to stopping you; money sources with what you spent.
    @ViewBuilder
    private var metrics: some View {
        if let quota = reading.bindingQuota {
            Metric(value: quota.percentText, caption: Self.shortQuotaName(quota.name), number: quota.used)
            if reading.hasCost {
                Metric(value: Format.money(reading.spent, currency: currency), caption: "At API prices", number: reading.spent)
            } else if let reset = quota.resetsAt {
                Metric(value: Format.countdown(to: reset), caption: "Until reset", number: reset.timeIntervalSinceReferenceDate)
            }
        } else if reading.isQuota {
            Metric(value: "—", caption: "Limits unknown", number: 0)
            if reading.hasCost {
                Metric(value: Format.money(reading.spent, currency: currency), caption: "At API prices", number: reading.spent)
            }
        } else {
            Metric(value: Format.money(reading.spent, currency: currency), caption: "Spent", number: reading.spent)
            switch reading.budgetBasis {
            case .typicalDay:
                Metric(value: Format.money(reading.budget, currency: currency), caption: "Typical \(shown.period.noun)", number: reading.budget)
            case .fixed:
                if reading.isOverBudget {
                    Metric(value: Format.money(reading.overBy, currency: currency), caption: "Over budget", number: reading.overBy, tint: reading.accent.tip)
                } else {
                    Metric(value: Format.money(reading.left, currency: currency), caption: "Left", number: reading.left)
                }
            }
        }
    }

    /// Quota names can be long model names; captions get a short form.
    static func shortQuotaName(_ name: String) -> String {
        name.count <= 16 ? name : "Quota used"
    }
}

/// "Today ⌄": click to step through Today → 7 days → 30 days. The whole rail
/// follows, so you can compare without opening Settings.
private struct PeriodChip: View {
    let period: UsagePeriod
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(period.shortTitle)
                    .contentTransition(.interpolate)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .opacity(0.7)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.7))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(.white.opacity(hovering ? 0.12 : 0.07)))
        }
        .buttonStyle(PressScaleStyle(scale: 0.9))
        .onHover { hovering = $0 }
        .animation(Theme.fade, value: hovering)
        .help("Switch period")
        .accessibilityLabel("Period: \(period.title). Click to change")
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
        if line.isPlaceholder {
            Text(line.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.tertiaryText)
                .frame(maxWidth: .infinity, minHeight: RailLayout.cardRowHeight, maxHeight: RailLayout.cardRowHeight, alignment: .topLeading)
        } else {
            row
        }
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(line.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(rank == 0 ? Theme.primaryText : Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let detail = line.detail {
                    Text(detail)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.tertiaryText)
                        .lineLimit(1)
                }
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
        .animation(Theme.fade, value: hovering)
        .help(isPinned ? "Unpin" : "Keep this card open")
        .accessibilityLabel(isPinned ? "Unpin card" : "Pin card")
    }
}

/// Smoothed area sparkline that draws itself in from the left.
struct Sparkline: View {
    let values: [Double]
    let accent: Accent
    @State private var progress: CGFloat = SnapshotMode.isActive ? 1 : 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .onAppear {
            withAnimation(Theme.animation(.easeOut(duration: 0.7).delay(0.15), reduceMotion: reduceMotion)) { progress = 1 }
        }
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
