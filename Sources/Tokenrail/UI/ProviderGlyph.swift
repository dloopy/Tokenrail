import SwiftUI
import TokenrailCore

/// The provider's brand mark (see `BrandMark`), white by default. Custom
/// trackers get a neutral dot-in-ring. The Claude burst can spin while its
/// ring is hovered.
struct ProviderGlyph: View {
    let provider: Provider
    var spin: Bool = false
    var tint: Color = .white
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
        let shading = GraphicsContext.Shading.color(tint)
        if let mark = BrandMark(provider: provider) {
            let half = BrandMark.viewBox / 2
            let scale = s / BrandMark.viewBox * mark.opticalScale
            let transform = CGAffineTransform(scaleX: scale, y: scale)
                .translatedBy(x: -half, y: -half)
            context.fill(Path(mark.path).applying(transform), with: shading)
            return
        }
        let dot = Path(ellipseIn: CGRect(x: -s * 0.14, y: -s * 0.14, width: s * 0.28, height: s * 0.28))
        context.fill(dot, with: shading)
        let ring = Path(ellipseIn: CGRect(x: -s * 0.42, y: -s * 0.42, width: s * 0.84, height: s * 0.84))
        context.stroke(ring, with: shading, style: StrokeStyle(lineWidth: s * 0.07))
    }
}
