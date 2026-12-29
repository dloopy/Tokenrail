import SwiftUI
import TokenrailCore

/// Summary at the top of the menu bar menu: every plan limit with where it's
/// heading, then which projects the spend went to. Uses the menu's own
/// colours, so it follows light and dark appearance.
struct GlanceView: View {
    static let width: CGFloat = 300
    static let maxProjects = 5

    let readings: [TrackerReading]
    let currency: CurrencyCode
    let period: UsagePeriod
    var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(readings) { source($0) }
            let projects = ReadingBuilder.projects(readings, limit: Self.maxProjects)
            if !projects.isEmpty {
                Divider()
                projectList(projects)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(width: Self.width, alignment: .leading)
    }

    private func source(_ reading: TrackerReading) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                ProviderGlyph(provider: reading.provider, tint: .primary).frame(width: 12, height: 12)
                Text(reading.title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                if reading.state == .ready, reading.hasCost {
                    Text(Format.money(reading.spent, currency: currency))
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            switch reading.state {
            case .ready:
                ForEach(reading.quotas) { limit($0, accent: reading.accent) }
            case .loading(let progress):
                ForEach(reading.quotas) { limit($0, accent: reading.accent) }
                note(progress == nil ? "Loading…" : "Reading local logs…")
            case .failed(let why):
                note(why)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func limit(_ quota: QuotaUsage, accent: Accent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(quota.name)
                Spacer(minLength: 8)
                Text(quota.percentText).monospacedDigit().fontWeight(.semibold)
            }
            .font(.system(size: 12))
            bar(quota.isKnown ? quota.used : 0, color: accent.colors[0])
            if let text = quota.statusText(now: now) {
                note(text, warns: quota.isAtRisk(now: now))
            }
        }
    }

    private func projectList(_ projects: [ProjectLine]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Where it went").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(period.title).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(projects) { ProjectRow(project: $0, currency: currency, size: 12) }
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String, warns: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11, weight: warns ? .semibold : .regular))
            .foregroundStyle(warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
    }

    private func bar(_ fraction: Double, color: Color) -> some View {
        Capsule().fill(.primary.opacity(0.1))
            .overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: (Self.width - 28) * min(max(fraction, 0), 1))
            }
            .frame(height: 4)
    }
}

/// "website ······ €6.10  55%", in the menu and in Settings.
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
