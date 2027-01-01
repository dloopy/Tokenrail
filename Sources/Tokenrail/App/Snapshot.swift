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
        let codex = UsageSample(
            tokens: TokenCounts(input: 210_000, output: 31_000, cacheRead: 650_000), costUSD: 1.12,
            models: [ModelUsage(model: "gpt-6.2-sol", costUSD: 0.86), ModelUsage(model: "gpt-6.2-astra", costUSD: 0.26)],
            quotas: [
                QuotaUsage(name: "5-hour limit", used: 0.04, resetsAt: now.addingTimeInterval(2 * 3_600 + 600), windowMinutes: 300),
                QuotaUsage(name: "Weekly limit", used: 0.30, resetsAt: now.addingTimeInterval(3 * 86_400 + 4 * 3_600), windowMinutes: 10_080),
            ],
            series: [0, 0, 0.1, 0.3, 0.2, 0.4, 0.12], isEstimate: true,
            sourceLabel: "Local logs · API prices", typicalDailyUSD: 4.71
        )
        let antigravity = UsageSample(
            tokens: .zero, costUSD: 0,
            quotas: [QuotaUsage(name: "Gemini 4 Hydrogen", used: 0.38, resetsAt: now.addingTimeInterval(4 * 86_400 + 5 * 3_600))],
            isEstimate: false, sourceLabel: "Antigravity · plan quota", hasTokenCounts: false, hasCost: false
        )
        let claudeToday = UsageSample(
            tokens: TokenCounts(input: 1_200_000, output: 240_000, cacheWrite5m: 600_000, cacheRead: 21_000_000), costUSD: 10.99,
            models: [ModelUsage(model: "claude-opus-5-5", costUSD: 10.99)],
            projects: [
                ProjectUsage(name: "website", costUSD: 6.10), ProjectUsage(name: "mobile-app", costUSD: 3.35),
                ProjectUsage(name: "claude-mem (background)", costUSD: 1.54),
            ],
            series: [0, 0, 0, 0, 0, 0, 0, 1.2, 3.1, 4.2, 2.49], isEstimate: true,
            sourceLabel: "Local logs · API prices", typicalDailyUSD: 83.74
        )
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
        func liveModel(hover id: String?, period: UsagePeriod = .today, claude: UsageSample = claudeToday) -> AppModel {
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
        for (name, scheme) in [("menu-dark", ColorScheme.dark), ("menu-light", .light)] {
            render(
                GlanceView(readings: limited.readings, currency: .eur, period: .today, now: now)
                    .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
                    .environment(\.colorScheme, scheme),
                to: outputDirectory.appending(path: "\(name).png")
            )
        }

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
        render(
            GlanceView(readings: stale.readings, currency: .eur, period: .today, now: now)
                .background(Color(white: 0.16)).environment(\.colorScheme, .dark),
            to: outputDirectory.appending(path: "menu-stale.png")
        )

        func single(_ position: Double) -> AppModel {
            let m = makeModel {
                $0.autoHide = false; $0.dataMode = .live; $0.railPosition = position
                for i in $0.trackers.indices { $0.trackers[i].isVisible = $0.trackers[i].id == "anthropic" }
            }
            m.loadForSnapshot(["anthropic": .sample(claudeLimited)])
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
            ("live-costs", {
                let m = liveModel(hover: nil)
                m.openSettings(.costs)
                return m
            }()),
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
            ("peek", makeModel { _ in }),
            ("settings-sidebar", {
                let m = makeModel { _ in }
                m.openSettings(.sidebar)
                return m
            }()),
            ("settings-costs", {
                let m = makeModel { _ in }
                m.openSettings(.costs)
                return m
            }()),
        ]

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

    @MainActor
    private static func render(_ view: some View, scale: CGFloat = 2, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let tiff = renderer.nsImage?.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: url)
    }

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
