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
    func makeBody(configuration: Configuration) -> some View {
        Button {
            Haptics.tick()
            withAnimation(Theme.animation(Theme.snappy)) { configuration.isOn.toggle() }
        } label: {
            HStack {
                configuration.label
                Spacer()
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

/// Dark numeric field with a unit suffix.
struct NumberField: View {
    let title: String
    @Binding var value: Double
    var suffix: String = ""
    var fractionDigits: Int = 2
    /// What's being typed. `nil` shows the value.
    @State private var typed: String?
    @FocusState private var isFocused: Bool

    /// The value follows every keystroke that makes a number, so "Save
    /// changes" never misses the field you're still in.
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
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.06)))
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

/// White primary pill that morphs into a check when saved.
struct SaveButton: View {
    let state: SaveState
    let isEnabled: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                switch state {
                case .saved:
                    Label("Saved", systemImage: "checkmark")
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                case .failed(let why):
                    Text(why).transition(.opacity)
                case .idle:
                    Text("Save changes").transition(.opacity)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Color.black)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Capsule().fill(Color.white.opacity(isEnabled || state == .saved ? 1 : 0.35)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle(scale: 0.97))
        .disabled(!isEnabled)
        .keyboardShortcut(.defaultAction)
        .animation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion), value: state)
        .animation(Theme.fade, value: isEnabled)
    }
}

struct CloseButton: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.75))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.14 : 0.08)))
                .rotationEffect(.degrees(hovering && !reduceMotion ? 90 : 0))
        }
        .buttonStyle(PressScaleStyle(scale: 0.88))
        .onHover { hovering = $0 }
        .animation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion), value: hovering)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close settings")
    }
}
