import SwiftUI

/// The liquid slab: a rail welded to the screen edge with concave fillets,
/// plus an optional card that grows out of its side.
///
/// Every corner is a tangent arc on a polygon, so convex and concave corners
/// fall out of the same code, and every parameter is animatable, so SwiftUI
/// interpolates the outline itself (not a crossfade) when the rail opens, the
/// card extrudes, or the card slides between rings.
struct RailShape: Shape {
    var railWidth: CGFloat
    var railTop: CGFloat
    var railBottom: CGFloat
    var cardExtent: CGFloat
    var cardCentreY: CGFloat
    var cardHeight: CGFloat = RailLayout.cardBaseHeight

    var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>
    > {
        get { .init(.init(railWidth, railTop), .init(.init(railBottom, cardHeight), .init(cardExtent, cardCentreY))) }
        set {
            railWidth = newValue.first.first
            railTop = newValue.first.second
            railBottom = newValue.second.first.first
            cardHeight = newValue.second.first.second
            cardExtent = newValue.second.second.first
            cardCentreY = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let width = max(0, railWidth)
        guard width > 0.5, railBottom - railTop > 1 else { return Path() }

        let edge = rect.maxX
        let left = edge - width
        let top = railTop
        let bottom = railBottom
        let fillet = min(RailLayout.edgeFillet, width * 0.5)
        let corner = min(RailLayout.corner, width * 0.5, (bottom - top) / 2)

        var p = Path()
        p.move(to: CGPoint(x: edge, y: top - fillet))
        p.addArc(tangent1End: CGPoint(x: edge, y: top), tangent2End: CGPoint(x: left, y: top), radius: fillet)
        p.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left, y: bottom), radius: corner)

        if cardExtent > 0.5 {
            // The card swells from a droplet to full height as it extrudes.
            let grow = min(1, cardExtent / (RailLayout.cardExtent * 0.55))
            let height = RailLayout.ringDiameter * 0.7 + (cardHeight - RailLayout.ringDiameter * 0.7) * grow
            let cardFillet = min(RailLayout.cardFillet, cardExtent * 0.5)
            let cardCorner = min(RailLayout.cardCorner, cardExtent * 0.5, height / 2)
            let clearance = corner + cardFillet
            var cardTop = cardCentreY - height / 2
            var cardBottom = cardCentreY + height / 2
            cardTop = max(cardTop, top + clearance)
            cardBottom = min(cardBottom, bottom - clearance)

            if cardBottom - cardTop > cardCorner * 2 {
                let far = left - cardExtent
                p.addArc(tangent1End: CGPoint(x: left, y: cardTop), tangent2End: CGPoint(x: far, y: cardTop), radius: cardFillet)
                p.addArc(tangent1End: CGPoint(x: far, y: cardTop), tangent2End: CGPoint(x: far, y: cardBottom), radius: cardCorner)
                p.addArc(tangent1End: CGPoint(x: far, y: cardBottom), tangent2End: CGPoint(x: left, y: cardBottom), radius: cardCorner)
                p.addArc(tangent1End: CGPoint(x: left, y: cardBottom), tangent2End: CGPoint(x: left, y: bottom), radius: cardFillet)
            }
        }

        p.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: edge, y: bottom), radius: corner)
        p.addArc(tangent1End: CGPoint(x: edge, y: bottom), tangent2End: CGPoint(x: edge, y: bottom + fillet), radius: fillet)
        p.addLine(to: CGPoint(x: edge, y: bottom + fillet))
        p.closeSubpath()
        return p
    }
}
