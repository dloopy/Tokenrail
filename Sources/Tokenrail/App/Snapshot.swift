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

        let scenes: [(String, AppModel)] = [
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
