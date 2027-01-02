import SwiftUI
import TokenrailCore

/// Segmented control with a sliding, springy selection pill.
struct PillPicker<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String

    @Namespace private var namespace
    @State private var hovered: Value?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    guard !selected else { return }
                    Haptics.tick()
                    withAnimation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion)) { selection = option }
                } label: {
                    Text(label(option))
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.primaryText : (hovered == option ? Theme.primaryText.opacity(0.8) : Theme.secondaryText))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color.white.opacity(0.13))
                                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
                                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                                    .matchedGeometryEffect(id: "pill", in: namespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle(scale: 0.96))
                .focusRing(radius: 11, gap: 0)
                .onHover { hovered = $0 ? option : (hovered == option ? nil : hovered) }
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.055)))
        .animation(Theme.fade, value: hovered)
    }
}

/// Compact switch matching the sheet's monochrome palette.
struct PillToggleStyle: ToggleStyle {
    /// Without, the label is only spoken. `labelsHidden` doesn't reach a
    /// custom style.
    var showsLabel = true

    func makeBody(configuration: Configuration) -> some View {
        Button {
            Haptics.tick()
            withAnimation(Theme.animation(Theme.snappy)) { configuration.isOn.toggle() }
        } label: {
            HStack {
                if showsLabel {
                    configuration.label
                    Spacer()
                }
                Capsule()
                    .fill(configuration.isOn ? Color.white : Color.white.opacity(0.12))
                    .frame(width: 36, height: 21)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Theme.surface : Color.white.opacity(0.85))
                            .padding(3)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusRing(radius: showsLabel ? 6 : 10.5, gap: showsLabel ? 5 : 3)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

/// Section caption: "Show on the rings".
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "▸ Token usage and unit prices" with a rotating chevron and a smooth reveal.
struct Disclosure<Content: View>: View {
    let title: String
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().overlay(Theme.hairline)
            Button {
                withAnimation(Theme.animation(Theme.morph, reduceMotion: reduceMotion)) { isOpen.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "triangle.fill")
                        .font(.system(size: 7))
                        .rotationEffect(.degrees(isOpen ? 180 : 90))
                        .foregroundStyle(Theme.primaryText)
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.primaryText)
                    Spacer()
                }
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusRing(radius: 8, gap: 0)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")

            if isOpen {
                content()
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
    }
}

/// Behind a text field. Says which one you're typing in.
struct FieldBackground: View {
    let radius: CGFloat
    let fill: Double
    let isFocused: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.white.opacity(isFocused ? fill + 0.03 : fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(isFocused ? 0.35 : 0), lineWidth: 1))
            .animation(Theme.fade, value: isFocused)
    }
}

/// Dark numeric field with a unit suffix.
struct NumberField: View {
    let title: String
    @Binding var value: Double
    var suffix: String = ""
    var fractionDigits: Int = 2
    /// What's being typed. `nil` shows the value.
    @State private var typed: String?
    @FocusState private var isFocused: Bool

    /// The value follows every keystroke that makes a number.
    private var text: Binding<String> {
        Binding {
            typed ?? Format.editable(value, fractionDigits: fractionDigits)
        } set: { new in
            guard isFocused else { return }
            typed = new
            if let number = Format.number(from: new, wholeOnly: fractionDigits == 0) { value = number }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.tertiaryText)
            HStack(spacing: 4) {
                TextField(title, text: text)
                    .focused($isFocused)
                    .onChange(of: isFocused) { typed = nil }
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.primaryText)
                    .labelsHidden()
                if !suffix.isEmpty {
                    Text(suffix)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(FieldBackground(radius: 9, fill: 0.06, isFocused: isFocused))
            // Around the text too, not just on it.
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .scrolledTo(when: isFocused)
        }
    }
}

/// Integer token field ("Input / day").
struct TokenField: View {
    let title: String
    @Binding var value: Int64

    var body: some View {
        NumberField(
            title: title,
            value: Binding(get: { Double(value) }, set: { value = Int64(max(0, min($0.isFinite ? $0 : 0, 1e13))) }),
            fractionDigits: 0
        )
    }
}
