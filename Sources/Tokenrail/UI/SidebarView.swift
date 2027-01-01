import SwiftUI
import TokenrailCore

/// Root of the edge panel: slab, rings, card, gear and settings sheet, all
/// positioned from one `RailLayout` so drawing and hit-testing agree.
struct SidebarView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let layout = model.layout(for: geo.size)
            content(layout)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ layout: RailLayout) -> some View {
        let readings = model.readings
        let expanded = model.isExpanded && !model.isSettingsOpen
        let cardIndex = model.activeCardIndex
        let span = layout.railSpan(withCardAt: cardIndex)
        let morph = Theme.animation(Theme.morph, reduceMotion: reduceMotion)
        let slab = RailShape(
            railWidth: model.isSettingsOpen ? 0 : (expanded ? RailLayout.railWidth : RailLayout.peekWidth),
            railTop: span.top,
            railBottom: span.bottom,
            cardExtent: cardIndex == nil ? 0 : RailLayout.cardExtent,
            cardCentreY: layout.cardCentreY(cardIndex ?? model.lastCardIndex),
            cardHeight: layout.cardHeight
        )

        ZStack(alignment: .topLeading) {
            slab
                .fill(
                    LinearGradient(
                        colors: [Theme.surfaceRaised, Theme.surface, Theme.surface],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
                .overlay(slab.stroke(Theme.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(expanded ? 0.5 : 0.25), radius: expanded ? 28 : 8, x: -8, y: 10)
                .animation(morph, value: slab.animatableData)

            peekMeters(layout, readings: readings, visible: !expanded && !model.isSettingsOpen)

            ForEach(Array(readings.enumerated()), id: \.element.id) { index, reading in
                ringCell(reading, index: index, layout: layout, expanded: expanded, isActive: cardIndex == index)
            }

            if let cardIndex, readings.indices.contains(cardIndex) {
                let rect = layout.cardRect(cardIndex)
                DetailCard(
                    reading: readings[cardIndex],
                    shown: model.shown,
                    isPinned: model.settings.pinnedTrackerID == readings[cardIndex].id,
                    onPin: { model.togglePin(readings[cardIndex].id) },
                    onCyclePeriod: { model.cyclePeriod() }
                )
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .id(readings[cardIndex].id)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 18)).animation(morph.delay(0.07)),
                        removal: .opacity.animation(.easeOut(duration: 0.12))
                    )
                )
            }

            GearButton(isOpen: model.isSettingsOpen) {
                if model.isSettingsOpen { model.closeSettings() } else { model.openSettings() }
            }
            .position(layout.gearCentre(withCardAt: cardIndex))
            .scaleEffect(expanded || model.isSettingsOpen ? 1 : 0.3, anchor: .trailing)
            .opacity(expanded || model.isSettingsOpen ? 1 : 0)
            .animation(morph.delay(expanded ? 0.06 : 0), value: expanded || model.isSettingsOpen)
            .zIndex(3)

            if model.isSettingsOpen {
                let rect = layout.settingsRect
                SettingsSheet(model: model)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.86, anchor: .bottomTrailing).combined(with: .opacity),
                            removal: .scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity)
                        )
                    )
                    .zIndex(2)
            }
        }
        .animation(morph, value: model.isSettingsOpen)
        .animation(morph, value: cardIndex)
    }

    // MARK: Rings

    @ViewBuilder
    private func ringCell(_ reading: TrackerReading, index: Int, layout: RailLayout, expanded: Bool, isActive: Bool) -> some View {
        let delay = reduceMotion ? 0 : Double(index) * 0.045
        let reveal = Theme.animation(Theme.morph, reduceMotion: reduceMotion).delay(expanded ? delay + 0.04 : 0)
        let cell = layout.cellRect(index)

        Group {
            UsageRing(reading: reading, isActive: isActive, isHovered: model.hoveredID == reading.id, isRevealed: expanded, revealDelay: delay + 0.1)
                .position(layout.ringCentre(index))

            RingLabel(reading: reading, display: model.settings.ringDisplay, currency: model.shown.currency.code, isActive: isActive)
                .position(layout.labelCentre(index))
        }
        .opacity(expanded ? 1 : 0)
        .scaleEffect(expanded ? 1 : 0.55, anchor: .trailing)
        .blur(radius: expanded || reduceMotion ? 0 : 6)
        .animation(reveal, value: expanded)

        // Click to pin, drag to move the rail along the edge.
        Color.clear
            .contentShape(Rectangle())
            .frame(width: cell.width, height: cell.height)
            .position(x: cell.midX, y: cell.midY)
            .onTapGesture { model.togglePin(reading.id) }
            .gesture(dragGesture(layout))
            .allowsHitTesting(expanded)
            .accessibilityElement()
            .accessibilityLabel(accessibilityLabel(for: reading))
            .accessibilityHint("Click to pin the details")
            .accessibilityAddTraits(.isButton)
    }

    private func accessibilityLabel(for reading: TrackerReading) -> String {
        let code = model.shown.currency.code
        switch reading.state {
        case .ready where reading.isQuota, .loading where reading.hasLevel:
            let limits = reading.quotas.map { quota in
                switch quota.certainty {
                case .current: "\(quota.name) \(Format.percent(quota.used)) used"
                case .atLeast: "\(quota.name) at least \(Format.percent(quota.used)) used"
                case .assumed: "\(quota.name) should have reset"
                case .unknown: "\(quota.name) unknown"
                }
            }
            let money = reading.hasCost && reading.state == .ready ? ["\(Format.money(reading.spent, currency: code)) at API prices"] : []
            return ([reading.title] + limits + money).joined(separator: ", ")
        case .ready:
            return "\(reading.title), \(Format.percent(reading.fraction)) of budget used, "
                + "\(Format.money(reading.spent, currency: code)) spent, \(Format.money(reading.left, currency: code)) left"
        case .loading:
            return "\(reading.title), loading"
        case .failed(let why):
            return "\(reading.title), unavailable: \(why)"
        }
    }

    private func dragGesture(_ layout: RailLayout) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                model.isDragging = true
                let travel = max(layout.panelSize.height, 1)
                // From where the rail is, which can differ from a position
                // saved on a taller screen or with fewer rings.
                let range = layout.positionRange
                let start = min(max(model.settings.railPosition, range.lowerBound), range.upperBound)
                model.dragPosition = min(max(start + Double(value.translation.height / travel), range.lowerBound), range.upperBound)
            }
            .onEnded { _ in
                model.commitDrag(model.dragPosition ?? model.settings.railPosition)
            }
    }

    // MARK: Peek

    /// Collapsed state: hairline meters on the screen edge, one per ring.
    @ViewBuilder
    private func peekMeters(_ layout: RailLayout, readings: [TrackerReading], visible: Bool) -> some View {
        ForEach(Array(readings.enumerated()), id: \.element.id) { index, reading in
            let fraction = reading.hasLevel ? min(max(reading.fraction, 0), 1) : 0
            Capsule()
                .fill(LinearGradient(colors: reading.accent.colors.reversed(), startPoint: .top, endPoint: .bottom))
                .frame(width: 2.5, height: 8 + 30 * fraction)
                .shadow(color: reading.accent.tip.opacity(0.7), radius: 3)
                .position(x: layout.edgeX - RailLayout.peekWidth / 2 - 0.5, y: layout.ringCentre(index).y)
                .opacity(visible ? 1 : 0)
                .animation(Theme.animation(Theme.morph, reduceMotion: reduceMotion).delay(visible ? 0.12 : 0), value: visible)
                .animation(Theme.animation(Theme.ringFill, reduceMotion: reduceMotion), value: fraction)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Ring label

struct RingLabel: View {
    let reading: TrackerReading
    let display: RingDisplay
    let currency: CurrencyCode
    let isActive: Bool

    var body: some View {
        VStack(spacing: 1) {
            Text(primary)
                .font(.system(size: 16, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(reading.isOverBudget ? reading.accent.tip : Theme.primaryText)
                .contentTransition(.numericText(value: reading.spent))
            if let secondary {
                Text(secondary)
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
                    .contentTransition(.numericText())
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: RailLayout.railWidth - 10)
        .opacity(isActive ? 1 : 0.9)
    }

    private var primary: String {
        switch reading.state {
        case .loading: return reading.bindingQuota?.percentText ?? "…"
        case .failed: return "—"
        case .ready: break
        }
        // Quotas have no money or token figures: always show the share used.
        if reading.isQuota { return reading.bindingQuota?.percentText ?? "—" }
        switch display {
        case .percent: return Format.percent(reading.fraction)
        case .moneyAndPercent: return Format.money(reading.spent, currency: currency)
        case .tokens: return reading.hasTokenCounts ? Format.tokens(reading.tokens.total) : "—"
        }
    }

    private var secondary: String? {
        guard reading.state == .ready else { return nil }
        if reading.isQuota { return display == .percent ? nil : "quota" }
        switch display {
        case .percent: return nil
        case .moneyAndPercent: return Format.percent(reading.fraction)
        case .tokens: return "tokens"
        }
    }
}

// MARK: - Gear

struct GearButton: View {
    let isOpen: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Theme.surfaceRaised, Theme.surface], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().stroke(Theme.hairline, lineWidth: 1))
                    .shadow(color: .black.opacity(0.45), radius: 14, x: -4, y: 6)
                Image(systemName: "gearshape")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(.white.opacity(hovering || isOpen ? 1 : 0.85))
                    .rotationEffect(.degrees(reduceMotion ? 0 : (isOpen ? 120 : (hovering ? 45 : 0))))
            }
            .frame(width: RailLayout.gearDiameter, height: RailLayout.gearDiameter)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovering = $0 }
        .animation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion), value: hovering)
        .animation(Theme.animation(Theme.morph, reduceMotion: reduceMotion), value: isOpen)
        .accessibilityLabel(isOpen ? "Close settings" : "Settings")
    }
}

struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.93
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(Theme.animation(Theme.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
