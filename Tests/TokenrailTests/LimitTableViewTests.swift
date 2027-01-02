import AppKit
import SwiftUI
import Testing
@testable import TokenrailCore
@testable import Tokenrail

@Suite("Clicking the table of limits", .serialized)
@MainActor
struct LimitTableViewTests {
    private final class Picks { var all: [String] = [] }

    @Test("A cell picks its limit, a name its source")
    func picks() throws {
        _ = NSApplication.shared
        let now = Date()
        func reading(_ id: String, _ quotas: [QuotaUsage]) -> TrackerReading {
            TrackerReading(
                id: id, title: id, provider: .anthropic, accent: .coral, spent: 0, budget: 1, tokens: .zero, hasTokenCounts: true,
                series: [], sourceLabel: "", isEstimate: true, state: .ready, quotas: quotas
            )
        }
        func limit(_ name: String, _ minutes: Int?) -> QuotaUsage {
            QuotaUsage(name: name, used: 0.3, resetsAt: now.addingTimeInterval(3_600), windowMinutes: minutes)
        }
        let table = LimitTable([
            reading("one", [limit("5-hour limit", 300), limit("Weekly limit", 10_080)]), reading("two", [limit("Model", nil)]),
        ], currency: .eur, period: .today, now: now)
        let picks = Picks()
        let size = CGSize(width: 320, height: 110)
        let view = LimitTableView(table: table, selected: ("one", "Weekly limit")) { picks.all.append("\($0.id) \($1?.name ?? "-")") }
            .frame(width: size.width, height: size.height, alignment: .top)
        let window = SnapshotMode.window(view, size: size)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        // Header, then two rows. Measured from the top.
        for (x, y) in [(160.0, 35.0), (270, 35), (40, 35), (160, 75)] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: size.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ))
                window.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
        }
        #expect(picks.all == ["one 5-hour limit", "one Weekly limit", "one -", "two -"])
    }
}
