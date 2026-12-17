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
            model.loadSynchronouslyForSnapshot()
            return model
        }

        // Live mode with a fixed, plausible sample: several Claude models, an
        // idle Codex, and Antigravity quotas.
        let now = Date()
        let liveOutcomes: [String: TrackerOutcome] = [
            "openai": .sample(UsageSample(
                tokens: TokenCounts(input: 210_000, output: 31_000, cacheRead: 650_000), costUSD: 1.12,
                models: [ModelUsage(model: "gpt-6.2-sol", costUSD: 0.86), ModelUsage(model: "gpt-6.3-astra", costUSD: 0.26)],
                series: [0, 0, 0.1, 0.3, 0.2, 0.4, 0.12], isEstimate: true, sourceLabel: "Local logs · API-equivalent"
            )),
            "anthropic": .sample(UsageSample(
                tokens: TokenCounts(input: 1_200_000, output: 240_000, cacheWrite5m: 600_000, cacheRead: 7_000_000), costUSD: 3.02,
                models: [
                    ModelUsage(model: "claude-fable-5-2", costUSD: 1.64),
                    ModelUsage(model: "claude-opus-5-5", costUSD: 0.98),
                    ModelUsage(model: "claude-sonnet-5-5", costUSD: 0.31),
                    ModelUsage(model: "claude-haiku-5-5", costUSD: 0.06),
                    ModelUsage(model: "claude-sonnet-4-5", costUSD: 0.03),
                ],
                series: [0.1, 0.3, 0.2, 0.6, 0.9, 0.5, 0.42], isEstimate: true, sourceLabel: "Local logs · API-equivalent"
            )),
            "google": .sample(UsageSample(
                tokens: .zero, costUSD: 0,
                quotas: [
                    QuotaUsage(label: "Gemini 4 Hydrogen", usedFraction: 0.38, resetsAt: now.addingTimeInterval(4 * 86_400 + 5 * 3_600)),
                    QuotaUsage(label: "Gemini 4 Neon", usedFraction: 0.12, resetsAt: now.addingTimeInterval(4 * 86_400 + 5 * 3_600)),
                ],
                isEstimate: false, sourceLabel: "Antigravity · plan quota", hasTokenCounts: false
            )),
        ]
        func liveModel(hover id: String?, configure: (inout Preferences) -> Void = { _ in }) -> AppModel {
            let m = makeModel { $0.autoHide = false; $0.dataMode = .live; configure(&$0) }
            m.loadForSnapshot(liveOutcomes)
            m.isExpanded = true
            if let id { m.hover(id) }
            return m
        }

        let scenes: [(String, AppModel)] = [
            ("live-models", liveModel(hover: "anthropic")),
            ("live-quota", liveModel(hover: "google")),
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

            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.nsImage,
                  let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { continue }
            try? png.write(to: outputDirectory.appending(path: "\(name).png"))
        }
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

        let renderer = ImageRenderer(content: icon)
        renderer.scale = 1
        guard let tiff = renderer.nsImage?.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: url)
    }
}
