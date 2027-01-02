import SwiftUI
import TokenrailCore

/// Every source's limits, one under the other. Pick one and it's the one shown
/// in full below.
struct LimitTableView: View {
    let table: LimitTable
    /// The source below, and its limit if it has windows.
    let selected: (source: String, limit: String?)?
    let onPick: (TrackerReading, QuotaUsage?) -> Void
    @Namespace private var selection

    /// Room around the text of a cell, for its highlight. The table hangs out of
    /// the panel's margins by as much, so that the text lines up with the rest.
    static let inset: CGFloat = 8
    private static let gap: CGFloat = 2
    private static let glyph: CGFloat = 14
    /// Enough for "Claude Code". A single column leaves more.
    private var nameWidth: CGFloat { table.columns.count > 1 ? 104 : 138 }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !table.columns.isEmpty {
                HStack(spacing: Self.gap) {
                    Color.clear.frame(width: nameWidth, height: 1)
                    ForEach(table.columns, id: \.self) { column in
                        Text(column).lineLimit(1).padding(.leading, Self.inset).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true) // every cell says it
            }
            ForEach(table.rows) { row($0) }
        }
        .padding(.trailing, -Self.inset)
    }

    private func row(_ row: LimitTable.Row) -> some View {
        let isSelected = row.id == selected?.source
        let lines: [[LimitTable.Cell?]] = (row.cells.isEmpty ? [] : [row.cells]) + row.lines.map { [$0] }
        return VStack(spacing: 2) {
            ForEach(lines.indices, id: \.self) { line in
                HStack(spacing: Self.gap) {
                    if line == 0 { name(row.reading, isSelected: isSelected) } else { Color.clear.frame(width: nameWidth, height: 1) }
                    ForEach(lines[line].indices, id: \.self) { index in
                        if let cell = lines[line][index] {
                            LimitCell(
                                cell: cell, accent: row.reading.accent, selection: selection,
                                isSelected: isSelected && (!row.reading.hasWindows || cell.quota?.name == selected?.limit)
                            ) { onPick(row.reading, row.reading.hasWindows ? cell.quota : nil) }
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func name(_ reading: TrackerReading, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            ProviderGlyph(provider: reading.provider, tint: reading.accent.tip.opacity(reading.hasLevel ? 1 : 0.5))
                .frame(width: Self.glyph, height: Self.glyph)
            Text(reading.title).font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSelected ? Theme.primaryText : Theme.secondaryText)
                .lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(width: nameWidth, alignment: .leading).frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { onPick(reading, nil) }
        .help(reading.title)
        .accessibilityHidden(true)
    }
}

private struct LimitCell: View {
    let cell: LimitTable.Cell
    let accent: Accent
    let selection: Namespace.ID
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(cell.value).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.primaryText)
                        .contentTransition(.numericText()).fixedSize()
                    if let label = cell.label { Text(label).font(.system(size: 11)).foregroundStyle(Theme.secondaryText).layoutPriority(1) }
                    note.frame(maxWidth: .infinity, alignment: .trailing)
                }
                .monospacedDigit().lineLimit(1)
                LevelBar(fill: cell.fill, accent: accent)
            }
            .padding(.horizontal, LimitTableView.inset).padding(.top, 6).padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                if isSelected {
                    shape.fill(.white.opacity(0.1)).matchedGeometryEffect(id: "selection", in: selection)
                } else {
                    shape.fill(.white.opacity(isHovered ? 0.05 : 0)).animation(Theme.fade, value: isHovered)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.97))
        .focusRing(radius: 9, gap: 0)
        .onHover { isHovered = $0 }
        .help(cell.spoken)
        .accessibilityLabel(cell.spoken)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// As much of it as there's room for, a little smaller before it's cut off.
    private var note: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(cell.notes, id: \.self) { Text($0).fixedSize() }
            if let last = cell.notes.last { Text(last).minimumScaleFactor(0.8) }
        }
        .font(.system(size: 11, weight: cell.isWarning ? .medium : .regular))
        .foregroundStyle(cell.isWarning ? Theme.warning : Theme.tertiaryText)
    }
}

/// How full a limit is. Dashed when nobody has measured it: an empty bar would
/// say 0%.
struct LevelBar: View {
    let fill: Double?
    let accent: Accent
    var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            if let fill {
                Capsule().fill(.white.opacity(isHovered ? 0.26 : 0.18))
                Capsule().fill(accent.tip).frame(width: fill > 0 ? max(Self.height, geo.size.width * fill) : 0)
                    .animation(Theme.animation(Theme.ringFill, reduceMotion: reduceMotion), value: fill)
            } else {
                Path { $0.move(to: CGPoint(x: 1, y: geo.size.height / 2)); $0.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2)) }
                    .stroke(.white.opacity(isHovered ? 0.5 : 0.32), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 5]))
            }
        }
        .frame(height: Self.height)
        .animation(Theme.fade, value: isHovered)
        .accessibilityHidden(true)
    }
}
