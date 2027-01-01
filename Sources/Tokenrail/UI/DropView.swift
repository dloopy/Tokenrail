import SwiftUI
import TokenrailCore

/// What the panel shows and where. Written by `DropController`.
@MainActor
@Observable
final class DropState {
    enum Mode: Equatable {
        case closed
        /// One sentence, for a few seconds.
        case note(String)
        case open
    }

    var mode = Mode.closed
    /// The source whose details show. `nil` follows the sentence.
    var selectedID: String?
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
    static let noteHeight: CGFloat = 52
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
                case .note(let text):
                    Text(text)
                        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.primaryText)
                        .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center).padding(.horizontal, 16)
                        .frame(width: DropState.bodyWidth, height: DropState.noteHeight)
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

/// The answer first, then every source, one of them in detail, and where the
/// spend went.
struct DropContent: View {
    let model: AppModel
    @Bindable var state: DropState
    var clock = WallClock.current
    var onSettings: () -> Void = {}

    static let padding: CGFloat = 20
    static let maxProjects = 3

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in content(now: Date()) }
            .frame(width: DropState.bodyWidth)
    }

    private func content(now: Date) -> some View {
        let shown = model.shown, readings = model.readings
        let line = Headline.make(readings, currency: shown.currency.code, period: shown.period, now: now, clock: clock)
        let id = state.selectedID ?? line.sourceID
        let selected = readings.first { $0.id == id } ?? readings.first
        let projects = ReadingBuilder.projects(readings, limit: Self.maxProjects)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                // A little smaller rather than a last word on its own line.
                ViewThatFits(in: .horizontal) {
                    ForEach([19, 17.5], id: \.self) { Text(line.text).font(.system(size: $0, weight: .semibold)).lineLimit(1) }
                    Text(line.text).font(.system(size: 19, weight: .semibold))
                }
                .kerning(-0.2).foregroundStyle(Theme.primaryText)
                .accessibilityAddTraits(.isHeader)
                let detail = shown.dataMode == .live ? line.detail : "\(shown.dataMode == .demo ? "These are sample numbers" : "From the token mix you entered"). Choose Live feed in Settings for real usage."
                if !detail.isEmpty { Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondaryText) }
            }
            .fixedSize(horizontal: false, vertical: true)

            if readings.count > 1 {
                HStack(spacing: 6) {
                    ForEach(readings) { reading in
                        SourceButton(reading: reading, currency: shown.currency.code, now: now, isSelected: reading.id == selected?.id, ring: readings.count > 3 ? 46 : 62) {
                            state.selectedID = reading.id
                        }
                    }
                }
                .padding(.horizontal, -8)
                .padding(.top, 16)
            }

            if let selected {
                SourceDetail(reading: selected, currency: shown.currency.code, period: shown.period, now: now, clock: clock, trail: model.trail)
                    .padding(.top, 14)
            }

            if !projects.isEmpty {
                divider
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Where it went").fontWeight(.semibold).foregroundStyle(Theme.primaryText)
                        Spacer(minLength: 8)
                        Text(shown.period.title).foregroundStyle(Theme.secondaryText)
                    }
                    ForEach(projects) { ProjectRow(project: $0, currency: shown.currency.code, size: 13) }
                        .foregroundStyle(Theme.primaryText)
                }
                .font(.system(size: 13))
            }

            if model.settings.showsMoveNotice, !model.settings.showsRail {
                divider
                Text("Tokenrail now lives in the menu bar, so the rail on the screen edge is off. You can turn it back on in Settings.")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            divider
            HStack {
                Button("Settings…", action: onSettings).buttonStyle(QuietButtonStyle())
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

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.vertical, 12)
    }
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
    let currency: CurrencyCode
    let now: Date
    let isSelected: Bool
    let ring: CGFloat
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                LimitRings(reading: reading, size: ring)
                VStack(spacing: 3) {
                    Text(number).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.primaryText)
                        .contentTransition(.numericText())
                    Text(reading.title).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
                .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.vertical, 9).padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(isSelected ? 0.085 : isHovered ? 0.045 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.96))
        .onHover { isHovered = $0 }
        .help(reading.title)
        .accessibilityLabel(reading.spokenSummary(currency: currency))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The same rule as the menu bar, so the two never disagree.
    private var number: String {
        guard reading.hasLevel else { return reading.state.isLoading ? "…" : "—" }
        if reading.isQuota { return reading.quotas.mostUrgent(now: now)?.percentText ?? "—" }
        return Format.money(reading.spent, currency: currency)
    }
}

/// One source: its charted limit, the others as bars, and its spend.
private struct SourceDetail: View {
    let reading: TrackerReading
    let currency: CurrencyCode
    let period: UsagePeriod
    let now: Date
    let clock: WallClock
    let trail: LimitTrail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let maxBars = 4

    var body: some View {
        let quota = reading.chartedQuota(now: now)
        let chart = quota.flatMap { LimitChart.make($0, points: trail.points(source: reading.id, limit: $0.name), now: now) }
        let bars = reading.bars(besides: chart == nil ? nil : quota?.name)
        VStack(alignment: .leading, spacing: 13) {
            if let quota, let chart {
                VStack(spacing: 7) {
                    row(quota.name, quota.percentText, chart.end.timeIntervalSince(now) < 60 ? "resets now" : "\(Format.countdown(to: chart.end, now: now)) to reset")
                    LimitChartView(chart: chart, name: quota.name, accent: reading.accent, isMinimum: quota.certainty == .atLeast, clock: clock)
                        .id(reading.id + quota.name)
                }
            }
            ForEach(bars.prefix(Self.maxBars)) { bar($0) }
            if bars.count > Self.maxBars {
                Text("\(bars.count - Self.maxBars) more").font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
            }
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true) }
            if reading.hasCost, reading.state == .ready {
                row(reading.isQuota ? "At API prices" : "Spent", Format.money(reading.spent, currency: currency), period.title, isQuiet: reading.isQuota)
            }
        }
    }

    private var note: String? {
        switch reading.state {
        case .failed(let why): why
        case .loading: "Reading your usage…"
        case .ready: nil
        }
    }

    private func bar(_ quota: QuotaUsage) -> some View {
        VStack(spacing: 7) {
            row(quota.name, quota.percentText, status(quota))
            Capsule().fill(Theme.track).frame(height: 4).overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(reading.accent.tip).frame(width: quota.isKnown ? geo.size.width * quota.used : 0)
                }
            }
            .animation(Theme.animation(Theme.ringFill, reduceMotion: reduceMotion), value: quota.used)
        }
    }

    private func status(_ quota: QuotaUsage) -> String {
        switch quota.certainty {
        case .assumed: "should have reset"
        case .unknown: "used since the last reading"
        case .current, .atLeast: quota.resetsAt.map { "resets \(clock.brief($0, now: now))" } ?? ""
        }
    }

    private func row(_ name: String, _ value: String, _ note: String, isQuiet: Bool = false) -> some View {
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
