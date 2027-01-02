import SwiftUI
import TokenrailCore

/// A limit from the start of its window to its reset. Point anywhere, or use
/// the arrow keys, to read its level at that time.
struct LimitChartView: View {
    let chart: LimitChart
    let name: String
    let accent: Accent
    let isMinimum: Bool
    let clock: WallClock
    /// So that the arrow keys work without reaching for it first.
    let takesKeyboard: Bool
    /// The moment pointed at. `nil` is the present, which moves on.
    @Binding var asked: Date?
    @FocusState private var isFocused: Bool

    static let height: CGFloat = 104
    private static let plot: ClosedRange<CGFloat> = 18...84

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let at = asked.map { min(max($0, chart.start), chart.end) } ?? chart.now
            let level = chart.level(at: at)
            ZStack(alignment: .topLeading) {
                lines(width)
                cursor(at, level, width)
                HStack {
                    Text(clock.start(chart.start, now: chart.now))
                    Spacer()
                    Text("resets \(clock.brief(chart.end, now: chart.now))")
                }
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.tertiaryText)
                .frame(height: Self.height, alignment: .bottom)
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): asked = date(at: point.x, width)
                case .ended: asked = nil
                }
            }
        }
        .frame(height: Self.height)
        .focusable()
        .focusRing(radius: 8, gap: 5)
        .focused($isFocused)
        // Never away from where Tab has led.
        .onAppear { if takesKeyboard, !KeyboardFocus.shared.isVisible { isFocused = true } }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onChange(of: isFocused) { if !isFocused { asked = nil } }
        .accessibilityElement()
        .accessibilityLabel("\(name) over time")
        .accessibilityValue(caption(at: asked ?? chart.now))
        .accessibilityAdjustableAction { _ = step($0 == .increment ? 1 : -1) }
    }

    private var window: TimeInterval { chart.end.timeIntervalSince(chart.start) }
    private func x(_ date: Date, _ width: CGFloat) -> CGFloat { width * date.timeIntervalSince(chart.start) / window }
    private func y(_ used: Double) -> CGFloat { Self.plot.upperBound - (Self.plot.upperBound - Self.plot.lowerBound) * min(max(used, 0), 1) }
    private func date(at x: CGFloat, _ width: CGFloat) -> Date? {
        let date = chart.start.addingTimeInterval(window * min(max(x / max(width, 1), 0), 1))
        // Easy to land on: the present is what you come back to.
        return abs(date.timeIntervalSince(chart.now)) < window * 0.012 ? nil : date
    }

    private func step(_ direction: Double) -> KeyPress.Result {
        let step: TimeInterval = window > 86_400 ? 3_600 : 300
        let next = min(max((asked ?? chart.now).addingTimeInterval(direction * step), chart.start), chart.end)
        asked = abs(next.timeIntervalSince(chart.now)) < step / 2 ? nil : next
        return .handled
    }

    private func caption(at date: Date) -> String {
        let level = chart.level(at: date), isNow = date == chart.now
        let when = isNow ? "now " : "\(clock.brief(date, now: chart.now)), "
        if level.isUsedUp { return isNow ? "used up" : when + "used up" }
        guard let used = level.used else { return when + "no forecast yet" }
        // Since the last reading there may have been more.
        if isMinimum, let last = chart.measured.last, date > last.at { return isNow ? "\(Format.percent(used)) or more used" : when + "\(Format.percent(used)) or more" }
        return isNow ? "\(Format.percent(used)) used now" : "\(when)about \(Format.percent(used))"
    }

    private func lines(_ width: CGFloat) -> some View {
        let measuredPoints = chart.measured.map { CGPoint(x: x($0.at, width), y: y($0.used)) }
        return Canvas { context, _ in
            let colour = accent.tip, zero = Self.plot.upperBound, full = Self.plot.lowerBound

            // The stretch the projects below are about.
            if let asked, let stretch = chart.stretch(at: asked) {
                let from = x(stretch.start, width), to = x(min(stretch.end, chart.now), width)
                context.fill(Path(CGRect(x: from, y: full, width: to - from, height: zero - full)), with: .color(.white.opacity(0.09)))
            }
            if let out = chart.runsOutAt, out < chart.end {
                context.fill(Path(CGRect(x: x(out, width), y: full, width: width - x(out, width), height: zero - full)), with: .color(Theme.warning.opacity(0.16)))
            }
            var limit = Path()
            limit.move(to: CGPoint(x: 0, y: full))
            limit.addLine(to: CGPoint(x: width, y: full))
            context.stroke(limit, with: .color(.white.opacity(0.3)), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 4]))
            var base = Path()
            base.move(to: CGPoint(x: 0, y: zero))
            base.addLine(to: CGPoint(x: width, y: zero))
            context.stroke(base, with: .color(.white.opacity(0.14)), lineWidth: 1)

            var measured = Path()
            measured.addLines(measuredPoints)
            if let last = chart.measured.last {
                var area = measured
                area.addLine(to: CGPoint(x: x(last.at, width), y: zero))
                area.closeSubpath()
                context.fill(area, with: .color(colour.opacity(0.16)))
                context.stroke(measured, with: .color(colour), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                if let held = chart.held {
                    var since = Path()
                    since.addLines([CGPoint(x: x(last.at, width), y: y(last.used)), CGPoint(x: x(held.at, width), y: y(held.used))])
                    context.stroke(since, with: .color(colour.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
                }
                if let projected = chart.projected {
                    let from = chart.held ?? last
                    var ahead = Path()
                    ahead.addLines([CGPoint(x: x(from.at, width), y: y(from.used)), CGPoint(x: x(projected.at, width), y: y(projected.used))])
                    context.stroke(ahead, with: .color(colour), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0.5, 6]))
                }
            }
            if let out = chart.runsOutAt, out < chart.end {
                let dot = Path(ellipseIn: CGRect(x: x(out, width) - 4.5, y: full - 4.5, width: 9, height: 9))
                context.fill(dot, with: .color(Theme.surface))
                context.stroke(dot, with: .color(Theme.warning), lineWidth: 2.5)
            }
        }
        .accessibilityHidden(true)
    }

    private func cursor(_ at: Date, _ level: LimitChart.Level, _ width: CGFloat) -> some View {
        let place = x(at, width)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.white.opacity(0.45)).frame(width: 1, height: Self.plot.upperBound - Self.plot.lowerBound + 4)
                .offset(x: place - 0.5, y: Self.plot.lowerBound - 4)
            if let used = level.used {
                Circle().fill(accent.tip).overlay(Circle().stroke(Theme.surface, lineWidth: 2)).frame(width: 10, height: 10)
                    .offset(x: place - 5, y: y(used) - 5)
            }
            Text(caption(at: at))
                .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.primaryText)
                .fixedSize()
                .frame(width: 150, alignment: place < 60 ? .leading : place > width - 60 ? .trailing : .center)
                .offset(x: place < 60 ? 0 : place > width - 60 ? width - 150 : place - 75, y: -2)
        }
    }
}
