import SwiftUI
import TokenrailCore

/// What the panel shows and where. Written by `DropController`.
@MainActor
@Observable
final class DropState {
    enum Mode: Equatable {
        case closed
        /// A warning, for a few seconds.
        case note(Note)
        case open
    }

    struct Note: Equatable {
        var text: String
        /// Who could take over, and its logo.
        var alternative: String?
        var provider: Provider?
    }

    var mode = Mode.closed
    /// The source whose details show. `nil` follows the sentence.
    var selectedID: String? { willSet { inspected = nil } }
    /// The limit to chart, per source, if not the one its number is about.
    var charted: [String: String] = [:] { willSet { inspected = nil } }
    /// The moment pointed at on the chart. The projects below follow it.
    var inspected: Date?
    /// The next chart to come up gets the arrow keys.
    var chartTakesKeyboard = true
    /// In the panel's own coordinates.
    var bodyX: CGFloat = 0
    var neck: ClosedRange<CGFloat>?
    var barHeight: CGFloat = 33
    var bodyHeight: CGFloat = 0
    /// What the content needs, and what the screen has room for. Beyond that
    /// it scrolls.
    var contentHeight: CGFloat = 0
    var maxBodyHeight: CGFloat = .infinity
    var visibleHeight: CGFloat { min(contentHeight, maxBodyHeight) }
    /// The body's height once it has settled.
    var settledHeight: CGFloat = 1
    /// What the menu bar item says, drawn again on the neck that covers it.
    var itemText = ""
    var itemFraction = 0.0
    var isItemMeasured = true
    /// A note is narrower than the panel, by this much on either side.
    var inset: CGFloat = 0

    static let bodyWidth: CGFloat = 348
    /// Without a neck the body floats a little below the bar.
    var top: CGFloat { neck == nil ? barHeight + 6 : barHeight }
}

/// The whole panel: outline, neck and whatever it holds.
struct DropView: View {
    let model: AppModel
    @Bindable var state: DropState
    var onClose: () -> Void = {}
    var onOpen: () -> Void = {}
    var onSettings: () -> Void = {}
    var onResize: (CGFloat) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = outline
        ZStack(alignment: .topLeading) {
            shape.fill(Theme.surface)
                .overlay(shape.stroke(Theme.hairline, lineWidth: 1).mask(Rectangle().padding(.top, state.barHeight)))
                .shadow(color: .black.opacity(state.mode == .closed && !reduceMotion ? 0 : 0.34), radius: 22, y: 12)
                .contentShape(shape)
                .onTapGesture { if case .note = state.mode { onOpen() } }

            // Not a Group: that would hand the clipping to each case as it comes
            // in, already at its final size.
            ZStack(alignment: .top) {
                switch state.mode {
                case .closed:
                    EmptyView()
                case .note(let note):
                    NoteContent(note: note)
                        .frame(width: DropState.bodyWidth)
                        .allowsHitTesting(false)
                        .transition(content)
                case .open:
                    Group {
                        if state.contentHeight > state.maxBodyHeight {
                            ScrollView { openContent }.frame(height: state.maxBodyHeight)
                        } else {
                            openContent
                        }
                    }
                    .transition(content)
                }
            }
            .frame(width: DropState.bodyWidth, alignment: .top)
            .offset(x: state.bodyX, y: state.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(shape)

            if let neck = state.neck {
                HStack(spacing: 5) {
                    ItemRing(fraction: state.itemFraction, isMeasured: state.isItemMeasured)
                    Text(state.itemText).font(.system(size: NSFont.systemFontSize)).monospacedDigit().fixedSize()
                }
                .foregroundStyle(.white)
                .frame(width: neck.upperBound - neck.lowerBound, height: state.barHeight)
                .contentShape(Rectangle())
                .onTapGesture { if state.mode == .open { onClose() } else { onOpen() } }
                .offset(x: neck.lowerBound)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The neck covers the menu bar item, so it goes as the body arrives.
        .animation(state.mode == .closed ? .easeOut(duration: 0.1).delay(reduceMotion ? 0 : 0.12) : .easeOut(duration: reduceMotion ? 0.16 : 0.05)) {
            $0.opacity(state.mode == .closed ? 0 : 1)
        }
        .environment(\.colorScheme, .dark)
        .focusEffectDisabled() // see KeyboardFocus
    }

    private var openContent: some View {
        DropContent(model: model, state: state, onSettings: onSettings)
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geo in
                Color.clear.onChange(of: geo.size.height) { _, height in onResize(height) }
            })
    }

    private var outline: DropShape {
        DropShape(
            left: state.bodyX + state.inset, right: state.bodyX + DropState.bodyWidth - state.inset, height: state.bodyHeight,
            neck: state.neck, top: state.top, fullWidthAt: min(150, state.settledHeight * 0.45)
        )
    }

    private var content: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.16).delay(reduceMotion ? 0 : 0.07)),
            removal: .opacity.animation(.easeOut(duration: 0.09))
        )
    }
}

/// What's wrong and, under it, what you can do about it.
struct NoteContent: View {
    let note: DropState.Note

    var body: some View {
        VStack(spacing: 4) {
            Text(note.text)
                .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.primaryText)
                .lineLimit(2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let alternative = note.alternative {
                HStack(spacing: 5) {
                    if let provider = note.provider { ProviderGlyph(provider: provider, tint: Theme.secondaryText).frame(width: 11, height: 11) }
                    Text(alternative).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 15)
    }
}

/// The menu bar ring, as `AppDelegate` draws it for the item itself.
private struct ItemRing: View {
    let fraction: Double
    let isMeasured: Bool

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(isMeasured ? 0.35 : 0.8), style: StrokeStyle(lineWidth: 1.6, dash: isMeasured ? [] : [2, 2.2]))
            Circle().trim(from: 0, to: isMeasured ? min(max(fraction, 0), 1) : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .frame(width: 18, height: 18)
    }
}

// MARK: - Content

/// The answer first, then every source, and one of them in detail: its limits
/// and where its spend went.
struct DropContent: View {
    let model: AppModel
    @Bindable var state: DropState
    var clock = WallClock.current
    var onSettings: () -> Void = {}

    static let padding: CGFloat = 20

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in content(now: Date()) }
            .frame(width: DropState.bodyWidth)
    }

    private func content(now: Date) -> some View {
        let shown = model.shown, readings = model.readings
        let line = Headline.make(readings, currency: shown.currency.code, period: shown.period, now: now, clock: clock)
        let id = state.selectedID ?? line.sourceID
        let selected = readings.first { $0.id == id } ?? readings.first

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                // A little smaller rather than a last word on its own line.
                ViewThatFits(in: .horizontal) {
                    ForEach([19, 17.5], id: \.self) { Text(line.text).font(.system(size: $0, weight: .semibold)).lineLimit(1) }
                    Text(line.text).font(.system(size: 19, weight: .semibold))
                }
                .kerning(-0.2).foregroundStyle(Theme.primaryText)
                .accessibilityAddTraits(.isHeader)
                let detail = shown.dataMode == .live ? line.detail : "\(shown.dataMode == .demo ? "These are sample numbers" : "From the token mix you entered"). Turn on real usage in Settings."
                if !detail.isEmpty { Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondaryText) }
            }
            .fixedSize(horizontal: false, vertical: true)

            if readings.count > 1 {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(readings) { reading in
                        SourceButton(reading: reading, quota: reading.numberedQuota(preferring: state.charted[reading.id], now: now), currency: shown.currency.code, isSelected: reading.id == selected?.id, isCrowded: readings.count > 3) {
                            state.chartTakesKeyboard = false
                            state.selectedID = reading.id
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true) // all as tall as the tallest
                .padding(.horizontal, -8)
                .padding(.top, 16)
            }

            if let selected {
                SourceDetail(reading: selected, currency: shown.currency.code, period: shown.period, now: now, clock: clock, trail: model.trail, state: state)
                    .padding(.top, 14)
            }

            if model.settings.showsMoveNotice, !model.settings.showsRail {
                PanelDivider()
                Text("Tokenrail now lives in the menu bar, so the rail on the screen edge is off. You can turn it back on in Settings.")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            PanelDivider()
            HStack {
                Button("Settings…", action: onSettings).buttonStyle(QuietButtonStyle()).focusRing(radius: 5, gap: 4)
                Spacer()
                if model.settings.hotKeyEnabled, !model.isHotKeyTaken {
                    Text("⌃⌥T opens this from anywhere").foregroundStyle(Theme.tertiaryText)
                }
            }
            .font(.system(size: 12))
            .padding(.top, -3)
        }
        .padding(.horizontal, Self.padding)
        .padding(.top, 18)
        .padding(.bottom, 13)
    }
}

private struct PanelDivider: View {
    var body: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.vertical, 12) }
}

private struct QuietButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isHovered || configuration.isPressed ? Theme.primaryText : Theme.secondaryText)
            .contentShape(Rectangle().inset(by: -6))
            .onHover { isHovered = $0 }
    }
}

private struct SourceButton: View {
    let reading: TrackerReading
    /// The limit its number is about.
    let quota: QuotaUsage?
    let currency: CurrencyCode
    let isSelected: Bool
    /// Four or five of them: smaller rings and names.
    let isCrowded: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                LimitRings(reading: reading, size: isCrowded ? 46 : 62, emphasised: quota?.name)
                VStack(spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(number).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.primaryText)
                            .contentTransition(.numericText())
                        // Which of its two rings that is. No room with four.
                        if reading.hasLevel, !isCrowded, reading.quotas.count > 1, let label = quota?.windowLabel {
                            Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(height: 18) // also when a long number had to shrink
                    // One size for all of them: a name that doesn't fit wraps or is cut.
                    Text(reading.title).font(.system(size: isCrowded ? 10.5 : 11)).foregroundStyle(Theme.secondaryText)
                        .lineLimit(2).multilineTextAlignment(.center)
                }
            }
            .padding(.vertical, 9).padding(.horizontal, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(isSelected ? 0.085 : isHovered ? 0.045 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.96))
        .focusRing(radius: 14, gap: 0)
        .onHover { isHovered = $0 }
        .help(reading.title)
        .accessibilityLabel(reading.spokenSummary(currency: currency))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var number: String {
        guard reading.hasLevel else { return reading.state.isLoading ? "…" : "—" }
        if reading.isQuota { return quota?.percentText ?? "—" }
        return Format.money(reading.spent, currency: currency)
    }
}

/// One source: its limits, one of them as a chart, and where its spend went.
private struct SourceDetail: View {
    let reading: TrackerReading
    let currency: CurrencyCode
    let period: UsagePeriod
    let now: Date
    let clock: WallClock
    let trail: LimitTrail
    @Bindable var state: DropState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let maxLimits = 4

    var body: some View {
        let charted = reading.chartedQuota(preferring: state.charted[reading.id], now: now)
        let chart = charted.flatMap { LimitChart.make($0, points: trail.points(source: reading.id, limit: $0.name), now: now) }
        let limits = reading.limits(showing: charted?.name, atMost: Self.maxLimits)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                ForEach(limits) { quota in
                    LimitRow(
                        quota: quota, chart: quota.name == charted?.name ? chart : nil, accent: reading.accent, now: now, clock: clock,
                        inspected: $state.inspected, takesKeyboard: state.chartTakesKeyboard,
                        // Nothing to choose from with a single chart.
                        onChart: quota.isChartable(now: now) && quota.name != charted?.name ? { show(quota) } : nil
                    )
                }
                if reading.quotas.count > limits.count {
                    Text("\(reading.quotas.count - limits.count) more").font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                }
                if let note { Text(note).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true) }
            }
            if reading.hasCost, reading.state == .ready {
                if !limits.isEmpty { PanelDivider() }
                SpendSection(reading: reading, chart: chart, inspected: state.inspected, currency: currency, period: period, clock: clock)
            }
        }
    }

    private func show(_ quota: QuotaUsage) {
        Haptics.tick()
        state.chartTakesKeyboard = true // the button that had it goes
        withAnimation(Theme.animation(Theme.drop, reduceMotion: reduceMotion)) { state.charted[reading.id] = quota.name }
    }

    private var note: String? {
        switch reading.state {
        case .failed(let why): why
        case .loading: "Reading your usage…"
        case .ready: nil
        }
    }
}

/// A limit as a bar. Click it and it unfolds into its chart, where it is,
/// while the one that was open folds.
private struct LimitRow: View {
    let quota: QuotaUsage
    let chart: LimitChart?
    let accent: Accent
    let now: Date
    let clock: WallClock
    @Binding var inspected: Date?
    let takesKeyboard: Bool
    let onChart: (() -> Void)?
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 7) {
            PanelRow(name: quota.name, value: quota.percentText, note: status)
            ZStack(alignment: .top) {
                if let chart {
                    LimitChartView(chart: chart, name: quota.name, accent: accent, isMinimum: quota.certainty == .atLeast, clock: clock, takesKeyboard: takesKeyboard, asked: $inspected)
                        .transition(.opacity)
                } else {
                    bar.transition(.opacity)
                }
            }
            .frame(height: chart == nil ? 4 : LimitChartView.height, alignment: .top)
            // The chart's labels and dot reach a little outside it.
            .clipShape(Rectangle().inset(by: -6))
        }
        // On top, so that the row stays the same view and can unfold.
        .overlay {
            if let onChart {
                Button(action: onChart) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .focusRing(radius: 8, gap: 0)
                    .padding(-6)
                    .onHover { isHovered = $0 }
                    .onDisappear { isHovered = false }
                    .help("Show over time")
                    .accessibilityLabel("Show \(QuotaUsage.phrase(quota.name)) over time")
            }
        }
    }

    private var bar: some View {
        Capsule().fill(isHovered ? .white.opacity(0.2) : Theme.track).frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(accent.tip).frame(width: quota.isKnown ? geo.size.width * quota.used : 0)
                }
            }
            .animation(Theme.animation(Theme.ringFill, reduceMotion: reduceMotion), value: quota.used)
            .animation(Theme.fade, value: isHovered)
    }

    private var status: String {
        if let chart { return chart.end.timeIntervalSince(now) < 60 ? "resets now" : "\(Format.countdown(to: chart.end, now: now)) to reset" }
        return switch quota.certainty {
        case .assumed: "should have reset"
        case .unknown: "used since the last reading"
        case .current, .atLeast: quota.resetsAt.map { "resets \(clock.brief($0, now: now))" } ?? ""
        }
    }
}

/// Where the spend went, in the same stretch of time as the chart above it, or
/// in the part of it that's pointed at.
private struct SpendSection: View {
    let reading: TrackerReading
    let chart: LimitChart?
    let inspected: Date?
    let currency: CurrencyCode
    let period: UsagePeriod
    let clock: WallClock
    private static let maxProjects = 3

    var body: some View {
        let stretch = inspected.flatMap { chart?.stretch(at: $0) }
        let all = chart.map { ReadingBuilder.projects(of: reading, in: DateInterval(start: $0.start, end: $0.end), now: $0.now, limit: Self.maxProjects) }
            ?? ReadingBuilder.projects([reading], limit: Self.maxProjects)
        let part = stretch.map { ReadingBuilder.projects(of: reading, in: $0, now: chart?.now ?? Date(), limit: Self.maxProjects) }
        // Used, but not here.
        let isElsewhere = all.isEmpty && !reading.isCatchingUp && (chart?.measured.last?.used ?? 0) > 0.005
        VStack(alignment: .leading, spacing: 6) {
            if !all.isEmpty || isElsewhere {
                HStack {
                    Text("Where it went").fontWeight(.semibold).foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 8)
                    Text(span(stretch)).monospacedDigit().foregroundStyle(Theme.secondaryText)
                }
                // Keeps the room of the whole list, so that nothing jumps.
                ZStack(alignment: .topLeading) {
                    list(all).opacity(part == nil ? 1 : 0).accessibilityHidden(part != nil)
                    if let part, !isElsewhere {
                        if part.isEmpty { Text("Nothing recorded on this Mac").foregroundStyle(Theme.secondaryText) } else { list(part) }
                    }
                    if isElsewhere {
                        Text("No \(reading.title) activity recorded on this Mac. It may have been used elsewhere.")
                            .foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.bottom, 5)
            }
            PanelRow(name: reading.isQuota ? "At API prices" : "Spent", value: Format.money(reading.spent, currency: currency), note: period.title, isQuiet: reading.isQuota)
        }
        .font(.system(size: 13))
    }

    private func list(_ projects: [ProjectLine]) -> some View {
        VStack(spacing: 6) { ForEach(projects) { ProjectRow(project: $0, currency: currency, size: 13) } }
            .foregroundStyle(Theme.primaryText)
    }

    private func span(_ stretch: DateInterval?) -> String {
        guard let chart else { return period.title }
        guard let stretch else { return "since \(clock.brief(chart.start, now: chart.now))" }
        let end = stretch.end < chart.now ? clock.brief(stretch.end, now: chart.now) : "now"
        return "\(clock.brief(stretch.start, now: chart.now)) – \(end)"
    }
}

/// "Weekly limit 45% ······ resets Sun 07:00".
private struct PanelRow: View {
    let name: String
    let value: String
    let note: String
    var isQuiet = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).fontWeight(isQuiet ? .regular : .semibold).foregroundStyle(isQuiet ? Theme.secondaryText : Theme.primaryText)
            Text(value).monospacedDigit().foregroundStyle(Theme.primaryText)
            Spacer(minLength: 8)
            Text(note).monospacedDigit().foregroundStyle(Theme.secondaryText)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

extension TrackerReading.State {
    var isLoading: Bool { if case .loading = self { true } else { false } }
}

/// "website ······ €6.10  55%", in the panel and in Settings.
struct ProjectRow: View {
    let project: ProjectLine
    let currency: CurrencyCode
    let size: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            Text(project.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Format.money(project.spent, currency: currency)).opacity(0.7)
            Text(Format.percent(project.share)).frame(width: 38, alignment: .trailing)
        }
        .font(.system(size: size))
        .monospacedDigit()
        .opacity(project.isRest ? 0.7 : 1)
        .accessibilityElement(children: .combine)
    }
}
