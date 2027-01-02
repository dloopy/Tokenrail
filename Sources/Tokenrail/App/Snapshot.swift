import AppKit
import SwiftUI
import TokenrailCore

/// `Tokenrail --snapshot <dir>` renders the real views offscreen into PNGs
/// (README images, visual regression checks) without touching the screen,
/// the user's settings, or the Keychain.
enum SnapshotMode {
    nonisolated(unsafe) static var isActive = false

    @MainActor
    static func run(outputDirectory: URL) {
        isActive = true
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "tokenrail-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }

        func makeModel(_ configure: (inout Preferences) -> Void) -> AppModel {
            var prefs = Preferences()
            configure(&prefs)
            let store = SettingsStore(url: scratch.appending(path: "settings.json"))
            try? store.save(prefs)
            let model = AppModel(
                store: store,
                secrets: EphemeralSecretStore(),
                logStore: LogUsageStore(roots: [:], indexURL: nil)
            )
            let demo = DemoUsageSource()
            model.loadForSnapshot(Dictionary(uniqueKeysWithValues: prefs.visibleTrackers.map {
                ($0.id, .sample(demo.sample(for: $0, period: prefs.period, settings: prefs, now: Date(), calendar: .current)))
            }))
            return model
        }

        // Live mode with fixed samples shaped like real data: Codex with plan
        // limits, Claude Code measured against a typical day, Antigravity quotas.
        let now = Date()
        func activity(_ slices: [(hoursAgo: Double, project: String, usd: Double)]) -> [ActivitySlice] {
            slices.map { ActivitySlice(quarter: Int32((now.timeIntervalSince1970 - $0.hoursAgo * 3_600) / 900), project: $0.project, spent: $0.usd) }
                .sorted { $0.quarter < $1.quarter }
        }
        var codex = UsageSample(
            tokens: TokenCounts(input: 210_000, output: 31_000, cacheRead: 650_000), costUSD: 1.12,
            models: [ModelUsage(model: "gpt-6.2-sol", costUSD: 0.86), ModelUsage(model: "gpt-6.2-astra", costUSD: 0.26)],
            quotas: [
                QuotaUsage(name: "5-hour limit", used: 0.04, resetsAt: now.addingTimeInterval(2 * 3_600 + 600), windowMinutes: 300),
                QuotaUsage(name: "Weekly limit", used: 0.30, resetsAt: now.addingTimeInterval(3 * 86_400 + 4 * 3_600), windowMinutes: 10_080),
            ],
            series: [0, 0, 0.1, 0.3, 0.2, 0.4, 0.12], isEstimate: true,
            sourceLabel: "Local logs · API prices", typicalDailyUSD: 4.71
        )
        codex.activity = activity([(1, "website", 0.7), (3, "api-server", 0.42), (30, "api-server", 2.1), (50, "website", 0.8)])
        let antigravity = UsageSample(
            tokens: .zero, costUSD: 0,
            quotas: [QuotaUsage(name: "Gemini 4 Hydrogen", used: 0.38, resetsAt: now.addingTimeInterval(4 * 86_400 + 5 * 3_600))],
            isEstimate: false, sourceLabel: "Antigravity · plan quota", hasTokenCounts: false, hasCost: false
        )
        var claudeToday = UsageSample(
            tokens: TokenCounts(input: 1_200_000, output: 240_000, cacheWrite5m: 600_000, cacheRead: 21_000_000), costUSD: 10.99,
            models: [ModelUsage(model: "claude-opus-5-5", costUSD: 10.99)],
            projects: [
                ProjectUsage(name: "website", costUSD: 6.10), ProjectUsage(name: "mobile-app", costUSD: 3.35),
                ProjectUsage(name: "claude-mem (background)", costUSD: 1.54),
            ],
            series: [0, 0, 0, 0, 0, 0, 0, 1.2, 3.1, 4.2, 2.49], isEstimate: true,
            sourceLabel: "Local logs · API prices", typicalDailyUSD: 83.74
        )
        claudeToday.activity = activity([(0.5, "website", 1.4), (1, "mobile-app", 0.9), (1.5, "website", 1.1), (1.6, "claude-mem (background)", 0.2), (2.4, "website", 2.2), (2.6, "mobile-app", 0.3), (30, "design-system", 9), (52, "website", 12), (75, "mobile-app", 6)])
        let claudeWeek = UsageSample(
            tokens: TokenCounts(input: 40_000_000, output: 6_000_000, cacheRead: 1_000_000_000), costUSD: 563.98,
            models: [
                ModelUsage(model: "claude-fable-5-2", costUSD: 363.51),
                ModelUsage(model: "claude-opus-5-5", costUSD: 200.46),
                ModelUsage(model: "claude-haiku-5-5", costUSD: 0.01),
            ],
            series: [60, 95, 120, 70, 88, 120, 11], isEstimate: true,
            sourceLabel: "Local logs · API prices", typicalDailyUSD: 83.74
        )
        let claudeSpend = claudeToday
        func liveModel(hover id: String?, period: UsagePeriod = .today, claude: UsageSample = claudeSpend) -> AppModel {
            let m = makeModel { $0.autoHide = false; $0.dataMode = .live; $0.period = period }
            m.loadForSnapshot(["openai": .sample(codex), "anthropic": .sample(claude), "google": .sample(antigravity)])
            m.isExpanded = true
            if let id { m.hover(id) }
            return m
        }

        // Claude limited and burning fast: the case the pace line exists for.
        var claudeLimited = claudeToday
        claudeLimited.quotas = [
            QuotaUsage(name: "5-hour limit", used: 0.72, resetsAt: now.addingTimeInterval(2 * 3_600), windowMinutes: 300),
            QuotaUsage(name: "Weekly limit", used: 0.45, resetsAt: now.addingTimeInterval(1.75 * 86_400), windowMinutes: 10_080),
        ]
        let limited = liveModel(hover: "anthropic", claude: claudeLimited)
        // The last reading is older than the last use: a minimum, and nothing.
        var claudeStale = claudeToday
        claudeStale.quotas = [
            QuotaUsage(name: "5-hour limit", used: 0, resetsAt: nil, windowMinutes: 300, observedAt: now.addingTimeInterval(-2 * 86_400), certainty: .unknown),
            QuotaUsage(name: "Weekly limit", used: 0.44, resetsAt: now.addingTimeInterval(4.5 * 86_400), windowMinutes: 10_080, observedAt: now.addingTimeInterval(-2 * 86_400), certainty: .atLeast),
        ]
        var claudeUnread = claudeStale
        claudeUnread.quotas[1].certainty = .unknown
        var claudeAssumed = claudeStale
        claudeAssumed.quotas[0].certainty = .assumed
        let stale = liveModel(hover: "anthropic", claude: claudeStale)
        func single(_ position: Double) -> AppModel {
            let m = makeModel {
                $0.autoHide = false; $0.dataMode = .live; $0.railPosition = position
                for i in $0.trackers.indices { $0.trackers[i].isVisible = $0.trackers[i].id == "anthropic" }
            }
            m.loadForSnapshot(["anthropic": .sample(claudeLimited)])
            m.isExpanded = true
            m.hover("anthropic")
            return m
        }

        let scenes: [(String, AppModel)] = [
            ("live-stale", stale),
            ("one-ring", single(0.5)),
            ("one-ring-bottom", single(1)),
            ("live-pace", limited),
            ("live-models", liveModel(hover: "anthropic")),
            ("live-models-7d", liveModel(hover: "anthropic", period: .last7Days, claude: claudeWeek)),
            ("live-quota", liveModel(hover: "google")),
            ("live-unread", liveModel(hover: "anthropic", claude: claudeUnread)),
            ("live-assumed", liveModel(hover: "anthropic", claude: claudeAssumed)),
            ("live-top", liveModel(hover: "openai")),
            ("rail-card", {
                let m = makeModel { $0.autoHide = false }
                m.isExpanded = true
                m.hover("anthropic")
                return m
            }()),
            ("rail", {
                let m = makeModel { $0.autoHide = false; $0.ringDisplay = .moneyAndPercent }
                m.isExpanded = true
                return m
            }()),
            ("rail-top-card", {
                let m = makeModel { $0.autoHide = false }
                m.isExpanded = true
                m.hover("openai")
                return m
            }()),
            ("peek", makeModel { $0.showsRail = true }),
        ]

        // The panel, in every state it can be in.
        func panelModel(
            claude: UsageSample, sources: [String] = ["openai", "anthropic", "google"], mode: DataMode = .live,
            failing: TrackerOutcome? = nil, notice: Bool = false
        ) -> AppModel {
            let m = makeModel { prefs in
                prefs.dataMode = mode
                prefs.showsMoveNotice = notice
                for i in prefs.trackers.indices { prefs.trackers[i].isVisible = sources.contains(prefs.trackers[i].id) }
            }
            guard mode == .live else { return m }
            let outcomes: [String: TrackerOutcome] = ["openai": .sample(codex), "anthropic": failing ?? .sample(claude), "google": .sample(antigravity)]
            m.loadForSnapshot(outcomes, trail: trail(to: m.readings(for: outcomes), now: now))
            return m
        }
        /// Earlier readings on the way to these: work, a break, more work.
        func trail(to readings: [TrackerReading], now: Date) -> LimitTrail {
            var trail = LimitTrail()
            let shape = [0.03, 0.1, 0.24, 0.3, 0.3, 0.31, 0.45, 0.6, 0.72, 0.9, 1]
            for step in shape.indices {
                for reading in readings {
                    for quota in reading.quotas {
                        guard let reset = quota.resetsAt, let minutes = quota.windowMinutes else { continue }
                        let begin = reset.addingTimeInterval(-Double(minutes) * 60)
                        let at = begin.addingTimeInterval(now.timeIntervalSince(begin) * Double(step + 1) / Double(shape.count))
                        var earlier = reading, level = quota
                        level.used *= shape[step]
                        earlier.quotas = [level]
                        trail.record([earlier], now: at)
                    }
                }
            }
            return trail
        }
        var claudeCalm = claudeLimited
        claudeCalm.quotas[0].used = 0.31
        func crowded(_ count: Int) -> AppModel {
            makeModel { prefs in
                prefs.dataMode = .manual
                for n in 4...count {
                    var extra = prefs.trackers[n - 4]
                    extra.id = "extra\(n)"
                    extra.name = "Model \(n)"
                    extra.provider = .custom
                    extra.accent = n == 4 ? .amber : .sky
                    prefs.trackers.append(extra)
                }
            }
        }
        var claudeOut = claudeLimited
        claudeOut.quotas[0].used = 1
        var claudeSpendLimit = claudeCalm
        claudeSpendLimit.quotas.append(QuotaUsage(name: "Monthly spend limit", used: 0.9, resetsAt: now.addingTimeInterval(20 * 86_400), windowMinutes: 43_200))
        var claudeElsewhere = claudeCalm
        claudeElsewhere.activity = []
        claudeElsewhere.costUSD = 0
        let panels: [(String, some View)] = [
            ("panel-calm", panel(panelModel(claude: claudeCalm), now: now)),
            ("panel-risk", panel(panelModel(claude: claudeLimited), now: now)),
            ("panel-risk-light-bar", panel(panelModel(claude: claudeLimited), isLight: true, now: now)),
            ("panel-out", panel(panelModel(claude: claudeOut), now: now)),
            ("panel-assumed", panel(panelModel(claude: claudeAssumed), now: now)),
            ("panel-minimum", panel(panelModel(claude: claudeStale), now: now)),
            ("panel-unread", panel(panelModel(claude: claudeUnread, sources: ["anthropic"]), now: now)),
            ("panel-one-source", panel(panelModel(claude: claudeLimited, sources: ["anthropic"]), now: now)),
            ("panel-money", panel(panelModel(claude: claudeToday, sources: ["anthropic"]), now: now)),
            ("panel-two-sources", panel(panelModel(claude: claudeCalm, sources: ["openai", "anthropic"]), now: now)),
            ("panel-four-sources", panel(crowded(4), now: now)),
            ("panel-five-sources", panel(crowded(5), now: now)),
            ("panel-failed", panel(panelModel(claude: claudeCalm, failing: .failure(.logsMissing("Claude Code"))), now: now)),
            ("panel-nothing", panel(panelModel(claude: claudeCalm, sources: []), now: now)),
            ("panel-demo", panel(panelModel(claude: claudeCalm, mode: .demo), now: now)),
            ("panel-no-item", panel(panelModel(claude: claudeLimited, notice: true), hasNeck: false, now: now)),
            ("panel-note", panel(panelModel(claude: claudeLimited), note: .init(text: "Claude Code runs out around 21:40.", alternative: "Codex has room · 30% used", provider: .openAI), now: now)),
            ("panel-note-long", panel(panelModel(claude: claudeLimited), note: .init(text: "Claude Code is at 90% or more and runs out around Sunday 07:00.", alternative: "Antigravity should have room", provider: .google), now: now)),
            ("panel-note-alone", panel(panelModel(claude: claudeLimited), note: .init(text: "Claude is used up until 22:30."), now: now)),
            ("panel-inspect", panel(panelModel(claude: claudeLimited), now: now) { $0.inspected = now.addingTimeInterval(-2.5 * 3_600) }),
            ("panel-inspect-empty", panel(panelModel(claude: claudeLimited), now: now) { $0.inspected = now.addingTimeInterval(-2 * 3_600) }),
            ("panel-weekly", panel(panelModel(claude: claudeLimited), now: now) { $0.charted = ["anthropic": "Weekly limit"] }),
            ("panel-weekly-day", panel(panelModel(claude: claudeLimited), now: now) {
                $0.charted = ["anthropic": "Weekly limit"]
                $0.inspected = now.addingTimeInterval(-52 * 3_600)
            }),
            ("panel-elsewhere", panel(panelModel(claude: claudeElsewhere), now: now)),
            ("panel-unread-picked", panel(panelModel(claude: claudeStale), now: now) { $0.charted = ["anthropic": "5-hour limit"]; $0.selectedID = "anthropic" }),
            ("panel-spend-limit", panel(panelModel(claude: claudeSpendLimit), now: now) { $0.selectedID = "anthropic" }),
            ("panel-12-hour", panel(panelModel(claude: claudeLimited), clock: WallClock(calendar: .current, locale: Locale(identifier: "en_US")), now: now)),
            ("panel-codex", panel(panelModel(claude: claudeLimited), now: now) { $0.selectedID = "openai" }),
            ("panel-no-limits", panel(panelModel(claude: claudeLimited), now: now) { $0.selectedID = "google" }),
        ]
        for (name, view) in panels { render(view, to: outputDirectory.appending(path: "\(name).png")) }

        let settings: [(String, SettingsTab, AppModel)] = [
            ("settings-general", .general, panelModel(claude: claudeLimited)),
            ("settings-demo", .general, makeModel { _ in }),
            ("settings-costs", .costs, panelModel(claude: claudeLimited)),
            ("settings-costs-demo", .costs, makeModel { _ in }),
            ("settings-costs-mixed", .costs, panelModel(claude: claudeToday)),
            ("settings-advanced", .advanced, panelModel(claude: claudeLimited)),
        ]
        for (name, tab, model) in settings {
            model.settingsTab = tab
            renderWindow(SettingsSheet(model: model), size: SettingsWindow.size, to: outputDirectory.appending(path: "\(name).png"))
        }

        for (name, tab, y) in [("settings-general-end", SettingsTab.general, 10_000), ("settings-costs-scrolled", .costs, 50), ("settings-advanced-end", .advanced, 10_000)] {
            let model = panelModel(claude: claudeLimited)
            model.settingsTab = tab
            renderWindow(SettingsSheet(model: model), size: SettingsWindow.size, to: outputDirectory.appending(path: "\(name).png")) { window in
                guard let scroll = window.contentView.flatMap(scrollView), let page = scroll.documentView else { return }
                scroll.contentView.scroll(to: CGPoint(x: 0, y: min(CGFloat(y), page.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.height)))
            }
        }
        // Moving through the controls with the Tab key.
        for (name, presses) in [("settings-keyboard", 1), ("settings-keyboard-switch", 6), ("settings-keyboard-field", 7), ("settings-keyboard-scrolled", 20)] {
            let model = panelModel(claude: claudeLimited)
            model.settingsTab = name.hasSuffix("field") ? .advanced : .general
            renderWindow(SettingsSheet(model: model), size: SettingsWindow.size, to: outputDirectory.appending(path: "\(name).png")) { window in
                for _ in 0..<presses { press(.tab, in: window) }
            }
        }
        for (name, presses) in [("panel-arrow-keys", 0), ("panel-keyboard", 1), ("panel-keyboard-cell", 4)] {
            let view = panel(panelModel(claude: claudeLimited), now: now)
            renderWindow(view, size: CGSize(width: 460, height: 700), to: outputDirectory.appending(path: "\(name).png")) { window in
                if presses == 0 { for _ in 0..<12 { press(.leftArrow, in: window) } }
                for _ in 0..<presses { press(.tab, in: window) }
            }
        }

        renderIcon(to: outputDirectory.appending(path: "AppIcon-1024.png"))

        for (name, model) in scenes {
            let size = CGSize(width: EdgeController.panelWidth, height: 940)
            let view = ZStack {
                LinearGradient(
                    colors: [Color(red: 0.05, green: 0.16, blue: 0.17), Color(red: 0.03, green: 0.05, blue: 0.07)],
                    startPoint: .bottomLeading, endPoint: .topTrailing
                )
                SidebarView(model: model)
            }
            .frame(width: size.width, height: size.height)
            .transaction { $0.disablesAnimations = true }

            render(view, to: outputDirectory.appending(path: "\(name).png"))
        }
    }

    // MARK: The panel

    /// The panel under a stretch of menu bar, as it sits on the screen.
    @MainActor
    private static func panel(_ model: AppModel, note: DropState.Note? = nil, hasNeck: Bool = true, isLight: Bool = false, clock: WallClock = .current, now: Date, _ change: (DropState) -> Void = { _ in }) -> some View {
        let state = DropState()
        change(state)
        let width: CGFloat = 460
        let summary = model.shown.dataMode == .live
            ? MenuBarSummary.make(model.readings, currency: model.shown.currency.code, period: model.shown.period, now: now) : nil
        state.itemText = summary?.text ?? ""
        state.itemFraction = summary?.fraction ?? 0
        state.isItemMeasured = summary?.isMeasured ?? false
        state.bodyX = (width - DropState.bodyWidth) / 2
        let itemWidth = 40 + (state.itemText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        state.neck = hasNeck ? (width - itemWidth) / 2...(width + itemWidth) / 2 : nil
        let size = note.map(DropController.size)
        let height = size?.height ?? NSHostingView(rootView: DropContent(model: model, state: state, clock: clock).fixedSize(horizontal: false, vertical: true)).fittingSize.height
        state.bodyHeight = height
        state.settledHeight = height
        state.inset = size?.inset ?? 0
        state.mode = note.map { .note($0) } ?? .open
        return ZStack(alignment: .top) {
            LinearGradient(
                colors: isLight ? [Color(white: 0.93), Color(red: 0.78, green: 0.84, blue: 0.88)]
                    : [Color(red: 0.05, green: 0.16, blue: 0.17), Color(red: 0.03, green: 0.05, blue: 0.07)],
                startPoint: .top, endPoint: .bottom
            )
            Rectangle().fill(isLight ? .white.opacity(0.5) : .black.opacity(0.25)).frame(height: state.barHeight)
            DropView(model: model, state: state, clock: clock)
        }
        .frame(width: width, height: state.top + height + 50)
        .transaction { $0.disablesAnimations = true }
    }

    @MainActor
    private static func render(_ view: some View, scale: CGFloat = 2, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let tiff = renderer.nsImage?.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: url)
    }

    /// Believes it has the keyboard, without taking it from anyone.
    final class KeyedWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        /// Escape got through to it.
        private(set) var wasCancelled = false
        override func cancelOperation(_ sender: Any?) { wasCancelled = true }
    }

    /// The view in a real window that stays out of sight.
    @MainActor
    static func window(_ view: some View, size: CGSize) -> KeyedWindow {
        let window = KeyedWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.minimumWindow)))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        window.becomeKey()
        return window
    }

    /// Draws what `ImageRenderer` can't: text fields, menus, scroll views and
    /// what has the keyboard.
    @MainActor
    private static func renderWindow(_ view: some View, size: CGSize, to url: URL, _ use: (NSWindow) -> Void = { _ in }) {
        KeyboardFocus.shared.windowOpened()
        let window = window(view, size: size)
        defer { window.orderOut(nil) }
        settle()
        use(window)
        settle()
        guard let content = window.contentView, let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = size
        content.cacheDisplay(in: content.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    @MainActor
    private static func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first
    }

    enum Key: UInt16 {
        case tab = 48, escape = 53, leftArrow = 123
        var characters: String {
            switch self {
            case .tab: "\t"
            case .escape: "\u{1B}"
            case .leftArrow: "\u{F702}"
            }
        }
    }

    @MainActor
    static func press(_ key: Key, in window: NSWindow) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key == .leftArrow ? [.function, .numericPad] : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.rawValue
        ) else { return }
        KeyboardFocus.shared.handle(event) // the monitor only sees real ones
        window.sendEvent(event)
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }

    @MainActor
    private static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }

    /// 1024 pt app icon: the rail's slab as a squircle with three rings.
    @MainActor
    static func renderIcon(to url: URL) {
        let accents: [Accent] = [.violet, .coral, .mint]
        let fractions = [0.21, 0.73, 0.52]
        let icon = ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.13), Color(white: 0.02)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 230, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 6))
                .frame(width: 824, height: 824)
            VStack(spacing: 34) {
                ForEach(0..<3, id: \.self) { i in
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.1), lineWidth: 30)
                        Circle()
                            .trim(from: 0, to: fractions[i])
                            .stroke(
                                AngularGradient(colors: accents[i].colors, center: .center, startAngle: .zero, endAngle: .degrees(360 * fractions[i])),
                                style: StrokeStyle(lineWidth: 30, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .shadow(color: accents[i].tip.opacity(0.6), radius: 14)
                    }
                    .frame(width: 168, height: 168)
                }
            }
            .offset(x: 170)
        }
        .frame(width: 1024, height: 1024)

        render(icon, scale: 1, to: url)
    }
}
