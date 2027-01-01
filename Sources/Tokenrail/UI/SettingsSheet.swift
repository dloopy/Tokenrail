import SwiftUI
import TokenrailCore

/// The sheet that unfolds from the gear: "Sidebar" and "Token costs" tabs.
/// Edits go to `model.draft` and apply on "Save changes".
struct SettingsSheet: View {
    @Bindable var model: AppModel
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 4)

            SnapshotSafeScroll {
                Group {
                    switch model.settingsTab {
                    case .sidebar: SidebarTab(model: model)
                    case .costs: CostsTab(model: model)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 14) // clear of the fade below
                .padding(.bottom, 20)
                .id(model.settingsTab)
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                    .init(color: .black, location: 0.95), .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            )

            SaveButton(state: model.saveState, isEnabled: model.hasUnsavedChanges) { model.saveDraft() }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 26)
                .padding(.trailing, 26) // clear the gear tucked into the corner
        }
        .background(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(LinearGradient(colors: [Theme.surfaceRaised, Theme.surface], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: 36, x: -10, y: 18)
        )
        .onExitCommand { model.closeSettings() }
    }

    private var header: some View {
        HStack(spacing: 18) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                let selected = model.settingsTab == tab
                Button {
                    withAnimation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion)) { model.settingsTab = tab }
                } label: {
                    VStack(spacing: 5) {
                        Text(tab.rawValue)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(selected ? Theme.primaryText : Theme.tertiaryText)
                        ZStack {
                            if selected {
                                Capsule().fill(Color.white).frame(width: 14, height: 3)
                                    .matchedGeometryEffect(id: "tab", in: tabs)
                            }
                        }
                        .frame(height: 3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected, .isHeader] : [.isHeader])
            }
            Spacer()
            CloseButton { model.closeSettings() }
        }
    }
}

// MARK: - Sidebar tab

private struct SidebarTab: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let symbol = model.draft.currency.code.symbol
        VStack(alignment: .leading, spacing: 18) {
            group("Show on the rings") {
                PillPicker(options: RingDisplay.allCases, selection: $model.draft.ringDisplay) {
                    switch $0 {
                    case .percent: "Percent"
                    case .moneyAndPercent: "\(symbol) and %"
                    case .tokens: "Tokens"
                    }
                }
            }
            group("Usage data") {
                PillPicker(options: DataMode.allCases, selection: $model.draft.dataMode) {
                    switch $0 {
                    case .demo: "Demo"
                    case .manual: "Manual"
                    case .live: "Live feed"
                    }
                }
            }
            group(model.draft.dataMode == .demo ? "Demo period" : "Period") {
                PillPicker(options: UsagePeriod.allCases, selection: $model.draft.period) { $0.title }
            }

            Text(explanation)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .animation(Theme.fade, value: model.draft.dataMode)

            if model.draft.dataMode == .live {
                LiveSourcesSection(model: model)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }

            group("Behavior") {
                VStack(spacing: 12) {
                    Toggle(isOn: $model.draft.hotKeyEnabled) { rowLabel("Shortcut ⌃⌥T", model.isHotKeyTaken ? "Another app already uses it" : "Show or hide from anywhere") }
                    if model.draft.dataMode == .live {
                        Toggle(isOn: $model.draft.menuBarDetail) { rowLabel("Usage in the menu bar", "The limit most likely to stop you, or your spend") }
                    }
                    Toggle(isOn: $model.draft.launchAtLogin) { rowLabel("Open at login", nil) }
                    Toggle(isOn: $model.draft.showsRail) { rowLabel("Rail on the screen edge", "Rings that slide out from the right edge") }
                    if model.draft.showsRail {
                        Toggle(isOn: $model.draft.autoHide) { rowLabel("Tuck into the edge", "Reveal by touching the right edge") }
                    }
                }
                .toggleStyle(PillToggleStyle())
            }

            if model.draft.dataMode == .live {
                group("When a limit won’t last") {
                    PillPicker(options: AlertStyle.allCases, selection: $model.draft.alertStyle) {
                        switch $0 {
                        case .drop: "Drop"
                        case .notification: "Notification"
                        case .off: "Off"
                        }
                    }
                    Text(alertExplanation)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .animation(Theme.animation(Theme.morph, reduceMotion: reduceMotion), value: model.draft.dataMode)
    }

    private var alertExplanation: String {
        switch model.draft.alertStyle {
        case .drop: "A line drops from the menu bar for a few seconds, once per limit. When the menu bar is hidden you get a notification."
        case .notification: "A macOS notification, once per limit."
        case .off: "The menu bar still shows when it runs out."
        }
    }

    private var explanation: String {
        let multiplier = Format.multiplier(model.draft.demoRateMultiplier)
        switch model.draft.dataMode {
        case .demo:
            return "Sample token usage with \(multiplier) example rates. Each ring shows the share of its model's token budget used."
        case .manual:
            return "Uses the daily token mix you enter under Token costs, priced at each model's rates."
        case .live:
            return "Reads real usage. Local CLI history and Antigravity quotas stay on this Mac. Admin API keys are kept in your Keychain and only sent to the provider."
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: title)
            content()
        }
    }

    private func rowLabel(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.primaryText)
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
            }
        }
    }
}

/// Connects Claude Code's plan limits through its status line. Applies
/// immediately (it edits Claude Code's settings, not Tokenrail's).
private struct ClaudeLimitsRow: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude plan limits")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(model.claudeTapError == nil ? Theme.tertiaryText : Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(model.claudeTapInstalled ? "Disconnect" : "Connect") {
                model.setClaudeTap(!model.claudeTapInstalled)
            }
            .buttonStyle(PressScaleStyle())
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(model.claudeTapInstalled ? Theme.secondaryText : .black)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(model.claudeTapInstalled ? Color.white.opacity(0.08) : Color.white))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.045)))
        .animation(Theme.animation(Theme.snappy, reduceMotion: reduceMotion), value: model.claudeTapInstalled)
    }

    private var detail: String {
        if let error = model.claudeTapError { return error }
        guard model.claudeTapInstalled else {
            return "Reads your 5-hour and weekly limits from Claude Code's status line. Your status line keeps working."
        }
        guard let seen = model.claudeLimitsSeenAt else { return "Connected. Limits appear after Claude's next reply in a terminal." }
        return "Connected · limits read \(Format.age(of: seen))"
    }
}

private struct LiveSourcesSection: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(text: "Sources")
            VStack(spacing: 8) {
                ForEach($model.draft.trackers) { $tracker in
                    HStack(spacing: 10) {
                        ProviderGlyph(provider: tracker.provider, tint: tracker.accent.tip)
                            .frame(width: 15, height: 15)
                        Text(tracker.provider.displayName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.primaryText)
                        Spacer()
                        if tracker.provider.connectors.count > 1 {
                            Picker("", selection: $tracker.connector) {
                                ForEach(tracker.provider.connectors, id: \.self) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                        } else {
                            Text("Manual").font(.system(size: 12)).foregroundStyle(Theme.tertiaryText)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.045)))
                }
            }

            ForEach(neededKeys, id: \.self) { key in
                KeyRow(model: model, key: key)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }

            if model.draft.trackers.contains(where: { $0.connector == .claudeCodeLogs }) {
                ClaudeLimitsRow(model: model)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }

            if let progress = model.indexProgress {
                HStack(spacing: 8) {
                    ProgressView(value: progress).progressViewStyle(.linear).tint(.white)
                    Text("Indexing \(Int(progress * 100))%")
                        .font(.system(size: 11)).monospacedDigit()
                        .foregroundStyle(Theme.tertiaryText)
                        .contentTransition(.numericText())
                }
            }
        }
        .animation(Theme.animation(Theme.morph, reduceMotion: reduceMotion), value: neededKeys)
    }

    private var neededKeys: [SecretKey] {
        let keys = model.draft.trackers.compactMap(\.connector.secret)
        return SecretKey.allCases.filter(keys.contains)
    }
}

/// Paste-once key field. The stored key is never shown again, only a
/// redacted hint, and it never enters the settings file.
private struct KeyRow: View {
    @Bindable var model: AppModel
    let key: SecretKey
    @State private var entry = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: model.storedKeys[key] == nil ? "key" : "checkmark.seal.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.storedKeys[key] == nil ? Theme.secondaryText : Color.green.opacity(0.85))
                if let hint = model.storedKeys[key] {
                    Text("\(key.label) · \(hint)")
                        .font(.system(size: 12, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Theme.primaryText)
                    Spacer()
                    Button("Remove") { error = model.removeKey(key) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.warning)
                } else {
                    SecureField("\(key.expectedPrefix)…", text: $entry)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit(store)
                    Button("Add", action: store)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(entry.isEmpty ? Theme.tertiaryText : Theme.primaryText)
                        .disabled(entry.isEmpty)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.045)))

            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(Theme.warning)
            }
        }
    }

    private func store() {
        error = model.storeKey(entry, for: key)
        if error == nil { entry = "" } // never keep a stored key in view state
    }
}

// MARK: - Token costs tab

private struct CostsTab: View {
    @Bindable var model: AppModel
    @State private var showUsage = false
    @State private var showRates = false

    var body: some View {
        let code = model.shown.currency.code
        let readings = model.readings
        let totals = ReadingBuilder.totals(readings)

        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 11) {
                GridRow {
                    header("Model")
                    header("Used").gridColumnAlignment(.trailing)
                    header("Spent").gridColumnAlignment(.trailing)
                    header("Left").gridColumnAlignment(.trailing)
                }
                ForEach(readings) { reading in
                    GridRow {
                        HStack(spacing: 8) {
                            ProviderGlyph(provider: reading.provider, tint: reading.accent.tip)
                                .frame(width: 14, height: 14)
                            Text(reading.title).lineLimit(1)
                        }
                        cell(used(reading))
                        if reading.hasCost, reading.state == .ready {
                            cell(Format.money(reading.spent, currency: code))
                            cell(Format.money(reading.left, currency: code))
                        } else {
                            cell("—").foregroundStyle(Theme.tertiaryText)
                            cell(reading.bindingQuota?.resetsAt.map { "↻ " + Format.countdown(to: $0) } ?? "—")
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.primaryText)

                    // Plan limits (used, time to reset), then each model's spend.
                    ForEach(reading.quotas) { quota in
                        subRow(quota.name, used: quota.percentText, spent: "",
                               left: quota.resetsAt.map { "↻ " + Format.countdown(to: $0) } ?? "")
                    }
                    ForEach(reading.models.prefix(6)) { line in
                        subRow(line.name, used: "", spent: Format.money(line.spent, currency: code), left: "")
                    }
                }
                Divider().overlay(Theme.hairline).gridCellColumns(4)
                GridRow {
                    Text("Total").font(.system(size: 14, weight: .semibold))
                    cell(Format.percent(totals.fraction))
                    cell(Format.money(totals.spent, currency: code))
                    cell(Format.money(totals.left, currency: code))
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
            }

            let projects = ReadingBuilder.projects(readings, limit: 8)
            if !projects.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Where it went · \(model.shown.period.title)")
                    ForEach(projects) { ProjectRow(project: $0, currency: code, size: 12.5) }
                }
                .foregroundStyle(Theme.primaryText)
            }

            Text(note)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                Disclosure(title: "Token usage and unit prices", isOpen: $showUsage) { usageDetail(readings) }
                Disclosure(title: "Edit rates and token mix", isOpen: $showRates) { RateEditor(model: model) }
            }
        }
    }

    private func used(_ reading: TrackerReading) -> String {
        guard reading.state == .ready else { return "—" }
        return reading.isQuota ? reading.bindingQuota?.percentText ?? "—" : Format.percent(reading.fraction)
    }

    private var note: String {
        switch model.shown.dataMode {
        case .demo: "Demo estimates use \(Format.multiplier(model.shown.demoRateMultiplier)) example rates by default."
        case .manual: "Manual estimates: your daily token mix × each model's rates."
        case .live: "Used is what each ring shows: the tightest plan limit when the tool reports one (Claude Code, Codex, Antigravity), otherwise spend against your typical day or your budget. Spend from local history is priced at public API rates, so on a subscription it's what the work would have cost, not what you paid."
        }
    }

    private func subRow(_ name: String, used: String, spent: String, left: String) -> some View {
        GridRow {
            Text(name)
                .lineLimit(1)
                .padding(.leading, 22)
            cell(used)
            cell(spent)
            cell(left)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Theme.secondaryText)
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.tertiaryText)
    }

    private func cell(_ text: String) -> some View {
        Text(text).monospacedDigit().contentTransition(.numericText()).gridColumnAlignment(.trailing)
    }

    private func usageDetail(_ readings: [TrackerReading]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(readings) { reading in
                let tracker = model.shown.trackers.first { $0.id == reading.id }
                VStack(alignment: .leading, spacing: 5) {
                    Text(reading.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.primaryText)
                    detailLine("Tokens", reading.hasTokenCounts
                        ? "\(Format.tokens(reading.tokens.input)) in · \(Format.tokens(reading.tokens.output)) out · \(Format.tokens(reading.tokens.cacheRead)) cached · \(Format.tokens(reading.tokens.cacheWrite5m + reading.tokens.cacheWrite1h)) cache writes"
                        : "Not reported by this source")
                    if model.shown.dataMode == .live, tracker?.connector.readsLogs == true {
                        detailLine("Rates", "Published price of each model")
                    } else if let rates = tracker?.rates {
                        detailLine("Rates / 1M", "\(Format.unitPrice(rates.input)) in · \(Format.unitPrice(rates.output)) out · \(Format.unitPrice(rates.cacheRead)) cached")
                    }
                    detailLine("Source", reading.sourceLabel)
                }
            }
        }
    }

    private func detailLine(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).frame(width: 68, alignment: .leading).foregroundStyle(Theme.tertiaryText)
            Text(value).foregroundStyle(Theme.secondaryText).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

private struct RateEditor: View {
    @Bindable var model: AppModel

    var body: some View {
        let symbol = model.draft.currency.code.symbol
        VStack(alignment: .leading, spacing: 16) {
            ForEach($model.draft.trackers) { $tracker in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ProviderGlyph(provider: tracker.provider).frame(width: 13, height: 13)
                        TextField("Name", text: $tracker.name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.primaryText)
                        Toggle("Show", isOn: $tracker.isVisible)
                            .toggleStyle(PillToggleStyle())
                            .labelsHidden()
                            .fixedSize()
                    }
                    if model.draft.dataMode == .live, tracker.connector.readsLogs {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Budget follows my typical day")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.primaryText)
                                Text("Average active day over the last 30 days")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.tertiaryText)
                            }
                            Spacer()
                            Toggle("Budget follows my typical day", isOn: $tracker.autoBudget)
                                .toggleStyle(PillToggleStyle())
                                .labelsHidden()
                                .fixedSize()
                        }
                    }
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            let auto = model.draft.dataMode == .live && tracker.connector.readsLogs && tracker.autoBudget
                            NumberField(title: auto ? "Fallback / day" : "Budget / day", value: $tracker.dailyBudget, suffix: symbol)
                                .opacity(auto ? 0.5 : 1)
                            NumberField(title: "Input / 1M", value: $tracker.rates.input, suffix: "$", fractionDigits: 3)
                            NumberField(title: "Output / 1M", value: $tracker.rates.output, suffix: "$", fractionDigits: 3)
                        }
                        GridRow {
                            NumberField(title: "Cached / 1M", value: $tracker.rates.cacheRead, suffix: "$", fractionDigits: 3)
                            NumberField(title: "Cache write", value: $tracker.rates.cacheWrite5m, suffix: "$", fractionDigits: 3)
                            NumberField(title: "Write 1h", value: $tracker.rates.cacheWrite1h, suffix: "$", fractionDigits: 3)
                        }
                        if model.draft.dataMode == .manual || tracker.connector == .none {
                            GridRow {
                                TokenField(title: "Input / day", value: $tracker.manualDailyTokens.input)
                                TokenField(title: "Output / day", value: $tracker.manualDailyTokens.output)
                                TokenField(title: "Cached / day", value: $tracker.manualDailyTokens.cacheRead)
                            }
                        }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.04)))
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "Currency")
                PillPicker(options: CurrencyCode.allCases, selection: Binding { model.draft.currency.code } set: { model.setDraftCurrency($0) }) { "\($0.symbol) \($0.rawValue)" }
                HStack(spacing: 8) {
                    if model.draft.currency.code != .usd {
                        NumberField(title: "\(model.draft.currency.code.rawValue) per USD", value: $model.draft.currency.perUSD, fractionDigits: 4)
                            .id(model.draft.currency.code) // drops a rate half typed for the previous one
                    }
                    NumberField(title: "Demo rate multiplier", value: $model.draft.demoRateMultiplier, suffix: "×", fractionDigits: 1)
                }
            }
            Text("Models with published prices (Claude and OpenAI in local logs) use those; these rates cover everything else.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// `ImageRenderer` can't draw scroll views, so snapshots lay content out flat.
private struct SnapshotSafeScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if SnapshotMode.isActive {
            VStack(spacing: 0) { content(); Spacer(minLength: 0) }
        } else {
            ScrollView { content() }.scrollIndicators(.never)
        }
    }
}
