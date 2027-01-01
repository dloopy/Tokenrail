import Foundation

/// Where the panel goes, in points from the screen's left edge.
public struct DropLayout: Equatable, Sendable {
    public static let margin = 10.0

    public var bodyX: Double
    /// The menu bar item it hangs from. `nil` when that can't be seen: the
    /// panel then opens at the top right, on its own.
    public var neck: ClosedRange<Double>?

    /// - Parameters:
    ///   - item: the menu bar item's extent.
    ///   - notchRight: where the notch ends. macOS keeps items that don't fit
    ///     behind it, without saying so.
    public static func make(
        item: ClosedRange<Double>?, screenWidth: Double, notchRight: Double?, isBarVisible: Bool, bodyWidth: Double
    ) -> DropLayout {
        let furthest = max(screenWidth - bodyWidth - margin, margin)
        guard let item, isBarVisible, item.lowerBound >= notchRight ?? 0, item.upperBound <= screenWidth else {
            return DropLayout(bodyX: furthest, neck: nil)
        }
        let centred = ((item.lowerBound + item.upperBound - bodyWidth) / 2).rounded()
        return DropLayout(bodyX: min(max(centred, margin), furthest), neck: item)
    }
}
