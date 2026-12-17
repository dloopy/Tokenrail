import CoreGraphics

/// Geometry shared by the SwiftUI view (drawing) and the edge controller
/// (hit-testing), so what you see is exactly what responds to the pointer.
///
/// Coordinates are panel-local, origin top-left, y down. The panel's right
/// edge is the screen edge.
struct RailLayout: Equatable {
    static let railWidth: CGFloat = 90
    static let peekWidth: CGFloat = 5
    static let ringDiameter: CGFloat = 56
    static let ringStroke: CGFloat = 5.5
    static let cellHeight: CGFloat = 112
    static let paddingTop: CGFloat = 30
    static let paddingBottom: CGFloat = 16
    static let corner: CGFloat = 28
    static let edgeFillet: CGFloat = 24
    static let cardExtent: CGFloat = 248
    /// Card height without a model breakdown (the reference design).
    static let cardBaseHeight: CGFloat = 122
    static let cardRowHeight: CGFloat = 25
    static let cardRowsGap: CGFloat = 10
    static let maxCardRows = 5
    static let cardCorner: CGFloat = 30
    static let cardFillet: CGFloat = 22
    static let gearDiameter: CGFloat = 54
    static let gearGap: CGFloat = 16
    static let settingsSize = CGSize(width: 408, height: 576)
    static let margin: CGFloat = 14

    var panelSize: CGSize
    var count: Int
    /// 0 … 1, vertical centre of the rail + gear block.
    var position: Double
    /// Height of the card that is out (or last out). Comes from
    /// `DetailCard.height(for:)` so the outline fits the content exactly.
    var cardHeight: CGFloat = RailLayout.cardBaseHeight

    static func cardHeight(rows: Int) -> CGFloat {
        let rows = min(max(rows, 0), maxCardRows)
        return rows == 0 ? cardBaseHeight : cardBaseHeight + cardRowsGap + CGFloat(rows) * cardRowHeight
    }


    var edgeX: CGFloat { panelSize.width }
    var railHeight: CGFloat { Self.paddingTop + CGFloat(max(count, 1)) * Self.cellHeight + Self.paddingBottom }
    private var blockHeight: CGFloat { railHeight + Self.gearGap + Self.gearDiameter }

    var railTop: CGFloat {
        let minTop = Self.edgeFillet + Self.margin + 52 // room for the card stretch
        let maxTop = max(minTop, panelSize.height - blockHeight - Self.margin)
        let centre = CGFloat(position) * panelSize.height
        return min(max(centre - blockHeight / 2, minTop), maxTop)
    }

    var railBottom: CGFloat { railTop + railHeight }

    func railRect(width: CGFloat = RailLayout.railWidth) -> CGRect {
        CGRect(x: edgeX - width, y: railTop, width: width, height: railHeight)
    }

    var railCentreX: CGFloat { edgeX - Self.railWidth / 2 }

    func ringCentre(_ index: Int) -> CGPoint {
        CGPoint(x: railCentreX, y: railTop + Self.paddingTop + CGFloat(index) * Self.cellHeight + Self.ringDiameter / 2)
    }

    func labelCentre(_ index: Int) -> CGPoint {
        let ring = ringCentre(index)
        return CGPoint(x: ring.x, y: ring.y + Self.ringDiameter / 2 + 22)
    }

    /// Hover target for a ring: the full width of the rail, one cell tall.
    func cellRect(_ index: Int) -> CGRect {
        let top = railTop + Self.paddingTop + CGFloat(index) * Self.cellHeight - 8
        return CGRect(x: edgeX - Self.railWidth, y: top, width: Self.railWidth, height: Self.cellHeight)
    }

    /// Vertical centre of the detail card for ring `index`. A card taller
    /// than the reference grows away from the nearer end of the rail (down
    /// from the top ring, up from the bottom one) so it never runs into the
    /// panel edge or the gear.
    func cardCentreY(_ index: Int) -> CGFloat {
        let extra = cardHeight - Self.cardBaseHeight
        let t = count > 1 ? CGFloat(min(max(index, 0), count - 1)) / CGFloat(count - 1) : 0
        return ringCentre(index).y + 8 + extra / 2 * (1 - 2 * t)
    }

    /// Rail span while ring `index`'s card is out. Near the ends the slab
    /// stretches so the card's fillets never collide with its rounded caps,
    /// which reads as the rail flowing toward the card.
    func railSpan(withCardAt index: Int?) -> (top: CGFloat, bottom: CGFloat) {
        guard let index else { return (railTop, railBottom) }
        let half = cardHeight / 2
        let clearance = Self.corner + Self.cardFillet
        let y = cardCentreY(index)
        return (min(railTop, y - half - clearance), max(railBottom, y + half + clearance))
    }

    func cardRect(_ index: Int) -> CGRect {
        let y = cardCentreY(index)
        return CGRect(
            x: edgeX - Self.railWidth - Self.cardExtent, y: y - cardHeight / 2,
            width: Self.cardExtent, height: cardHeight
        )
    }

    var gearCentre: CGPoint {
        CGPoint(x: railCentreX, y: railBottom + Self.gearGap + Self.gearDiameter / 2)
    }

    var gearRect: CGRect {
        CGRect(
            x: gearCentre.x - Self.gearDiameter / 2, y: gearCentre.y - Self.gearDiameter / 2,
            width: Self.gearDiameter, height: Self.gearDiameter
        )
    }

    /// The settings sheet sits to the left of the gear, its bottom-right
    /// corner tucked behind it as in the reference design.
    var settingsRect: CGRect {
        let size = Self.settingsSize
        let maxX = edgeX - 22
        var maxY = gearCentre.y + 6
        maxY = min(max(maxY, size.height + Self.margin), panelSize.height - Self.margin)
        return CGRect(x: maxX - size.width, y: maxY - size.height, width: size.width, height: size.height)
    }

    /// Strip along the screen edge that wakes the rail when the pointer
    /// touches it.
    var hotZone: CGRect {
        CGRect(x: edgeX - 3, y: railTop - 12, width: 3, height: railHeight + 24)
    }

    func ringIndex(at point: CGPoint) -> Int? {
        (0..<count).first { cellRect($0).contains(point) }
    }
}
