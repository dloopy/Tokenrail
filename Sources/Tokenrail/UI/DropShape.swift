import SwiftUI

/// The panel's outline: a neck inside the menu bar and a body hanging from it,
/// joined by concave fillets. Only the body's height opens and closes it. Its
/// width follows from that, so a drop swells before it gets long.
struct DropShape: Shape {
    /// The body's sides when fully open.
    var left: CGFloat
    var right: CGFloat
    var height: CGFloat
    /// The menu bar item. Without one the body stands on its own.
    var neck: ClosedRange<CGFloat>?
    var top: CGFloat
    /// At this height the body has its full width.
    var fullWidthAt: CGFloat

    static let corner: CGFloat = 22
    static let fillet: CGFloat = 11

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(left, right), .init(height, fullWidthAt)) }
        set {
            left = newValue.first.first
            right = newValue.first.second
            height = newValue.second.first
            fullWidthAt = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        guard height > 0.5 else { return neck.map { Path(CGRect(x: $0.lowerBound, y: 0, width: $0.upperBound - $0.lowerBound, height: top)) } ?? Path() }
        let start = neck ?? ((left + right) / 2 - 40)...((left + right) / 2 + 40)
        let grown = min(1, height / max(fullWidthAt, 1))
        let a = start.lowerBound + (left - start.lowerBound) * grown
        let b = start.upperBound + (right - start.upperBound) * grown
        let bottom = top + height

        guard let neck else {
            return Self.rounded([(a, top), (b, top), (b, bottom), (a, bottom)].map { (CGPoint(x: $0.0, y: $0.1), Self.corner) })
        }
        return Self.rounded([
            (CGPoint(x: neck.lowerBound, y: 0), 0), (CGPoint(x: neck.upperBound, y: 0), 0),
            (CGPoint(x: neck.upperBound, y: top), Self.fillet), (CGPoint(x: max(b, neck.upperBound), y: top), Self.corner),
            (CGPoint(x: max(b, neck.upperBound), y: bottom), Self.corner), (CGPoint(x: min(a, neck.lowerBound), y: bottom), Self.corner),
            (CGPoint(x: min(a, neck.lowerBound), y: top), Self.corner), (CGPoint(x: neck.lowerBound, y: top), Self.fillet),
        ])
    }

    /// A polygon with rounded corners, each no larger than its sides allow.
    private static func rounded(_ points: [(CGPoint, CGFloat)]) -> Path {
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        let corners = points.enumerated().filter { n, point in
            distance(point.0, points[(n + 1) % points.count].0) > 0.01
        }.map(\.element)
        var path = Path()
        guard corners.count > 2 else { return path }
        let last = corners[corners.count - 1].0, first = corners[0].0
        path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
        for (n, (point, radius)) in corners.enumerated() {
            let previous = corners[(n + corners.count - 1) % corners.count].0, next = corners[(n + 1) % corners.count].0
            path.addArc(tangent1End: point, tangent2End: next, radius: min(radius, distance(previous, point) / 2, distance(point, next) / 2))
        }
        path.closeSubpath()
        return path
    }
}
