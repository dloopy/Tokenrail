import SwiftUI
import TokenrailCore

/// Original geometric marks per provider family. They nod to each family
/// without reproducing anyone's logo.
struct ProviderGlyph: View {
    let provider: Provider
    var spin: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !spin || reduceMotion)) { timeline in
            let angle = spin && !reduceMotion ? timeline.date.timeIntervalSinceReferenceDate * 40 : 0
            Canvas { context, size in
                let s = min(size.width, size.height)
                let centre = CGPoint(x: size.width / 2, y: size.height / 2)
                context.translateBy(x: centre.x, y: centre.y)
                context.rotate(by: .degrees(angle.truncatingRemainder(dividingBy: 360)))
                draw(in: &context, size: s)
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size s: CGFloat) {
        let shading = GraphicsContext.Shading.color(.white)
        switch provider {
        case .openAI:
            // Rosette: six interlaced loops.
            let stroke = StrokeStyle(lineWidth: s * 0.075, lineCap: .round, lineJoin: .round)
            for i in 0..<6 {
                var loop = Path(roundedRect: CGRect(x: -s * 0.13, y: -s * 0.46, width: s * 0.26, height: s * 0.5), cornerRadius: s * 0.13)
                loop = loop.applying(CGAffineTransform(rotationAngle: CGFloat(i) * .pi / 3))
                context.stroke(loop, with: shading, style: stroke)
            }
        case .anthropic:
            // Burst: twelve rays of alternating length.
            var rays = Path()
            for i in 0..<12 {
                let a = CGFloat(i) * .pi / 6
                let inner = s * 0.1
                let outer = s * (i.isMultiple(of: 2) ? 0.48 : 0.36)
                rays.move(to: CGPoint(x: cos(a) * inner, y: sin(a) * inner))
                rays.addLine(to: CGPoint(x: cos(a) * outer, y: sin(a) * outer))
            }
            context.stroke(rays, with: shading, style: StrokeStyle(lineWidth: s * 0.085, lineCap: .round))
        case .google:
            // Faceted spark: a four-point star with an inner cross.
            var star = Path()
            let r = s * 0.48
            let k = s * 0.1
            star.move(to: CGPoint(x: 0, y: -r))
            star.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: k, y: -k))
            star.addQuadCurve(to: CGPoint(x: 0, y: r), control: CGPoint(x: k, y: k))
            star.addQuadCurve(to: CGPoint(x: -r, y: 0), control: CGPoint(x: -k, y: k))
            star.addQuadCurve(to: CGPoint(x: 0, y: -r), control: CGPoint(x: -k, y: -k))
            let style = StrokeStyle(lineWidth: s * 0.07, lineCap: .round, lineJoin: .round)
            context.stroke(star, with: shading, style: style)
            var cross = Path()
            cross.move(to: CGPoint(x: -r * 0.55, y: -r * 0.55))
            cross.addLine(to: CGPoint(x: r * 0.55, y: r * 0.55))
            cross.move(to: CGPoint(x: r * 0.55, y: -r * 0.55))
            cross.addLine(to: CGPoint(x: -r * 0.55, y: r * 0.55))
            context.stroke(cross, with: shading, style: style)
        case .custom:
            let dot = Path(ellipseIn: CGRect(x: -s * 0.14, y: -s * 0.14, width: s * 0.28, height: s * 0.28))
            context.fill(dot, with: shading)
            let ring = Path(ellipseIn: CGRect(x: -s * 0.42, y: -s * 0.42, width: s * 0.84, height: s * 0.84))
            context.stroke(ring, with: shading, style: StrokeStyle(lineWidth: s * 0.07))
        }
    }
}
