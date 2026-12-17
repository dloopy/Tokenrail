import CoreGraphics
import Foundation

/// A small, strict parser for SVG path data (`d` attribute).
///
/// It supports the full command set (M L H V C S Q T A Z, absolute and
/// relative), compact number syntax such as `.5.5` or `1-2`, and packed arc
/// flags such as `a1 1 0 01.5.5`. It is used to draw vector brand marks
/// without shipping image assets, so they stay crisp at any scale and can be
/// tinted and animated like any other shape.
public enum SVGPath {
    public enum ParseError: Error, Equatable {
        case unexpectedCharacter(Character, offset: Int)
        case missingNumber(offset: Int)
    }

    /// Parses path data into a `CGPath` in the path's own coordinate space.
    public static func parse(_ data: String) throws -> CGPath {
        var scanner = Scanner(Array(data.utf8))
        let path = CGMutablePath()
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: UInt8 = 0
        var command: UInt8 = 0

        while true {
            scanner.skipSeparators()
            guard let byte = scanner.peek() else { break }
            if Scanner.isCommand(byte) {
                command = byte
                scanner.advance()
            } else if command == 0 {
                throw ParseError.unexpectedCharacter(Character(UnicodeScalar(byte)), offset: scanner.offset)
            } else if command == UInt8(ascii: "M") || command == UInt8(ascii: "m") {
                // Implicit repeats after a moveto are linetos.
                command = command == UInt8(ascii: "M") ? UInt8(ascii: "L") : UInt8(ascii: "l")
            } else if command == UInt8(ascii: "Z") || command == UInt8(ascii: "z") {
                throw ParseError.unexpectedCharacter(Character(UnicodeScalar(byte)), offset: scanner.offset)
            }

            let relative = command >= UInt8(ascii: "a")
            let origin = relative ? current : .zero
            func point() throws -> CGPoint {
                let x = try scanner.number()
                let y = try scanner.number()
                return CGPoint(x: origin.x + x, y: origin.y + y)
            }

            switch command | 0x20 { // lower-cased
            case UInt8(ascii: "m"):
                current = try point()
                subpathStart = current
                path.move(to: current)
                lastControl = nil
            case UInt8(ascii: "l"):
                current = try point()
                path.addLine(to: current)
                lastControl = nil
            case UInt8(ascii: "h"):
                current.x = (relative ? current.x : 0) + (try scanner.number())
                path.addLine(to: current)
                lastControl = nil
            case UInt8(ascii: "v"):
                current.y = (relative ? current.y : 0) + (try scanner.number())
                path.addLine(to: current)
                lastControl = nil
            case UInt8(ascii: "c"):
                let c1 = try point(), c2 = try point(), end = try point()
                path.addCurve(to: end, control1: c1, control2: c2)
                lastControl = c2
                current = end
            case UInt8(ascii: "s"):
                let c1 = reflected(lastControl, about: current, if: lastCommand, in: "cCsS")
                let c2 = try point(), end = try point()
                path.addCurve(to: end, control1: c1, control2: c2)
                lastControl = c2
                current = end
            case UInt8(ascii: "q"):
                let c = try point(), end = try point()
                path.addQuadCurve(to: end, control: c)
                lastControl = c
                current = end
            case UInt8(ascii: "t"):
                let c = reflected(lastControl, about: current, if: lastCommand, in: "qQtT")
                let end = try point()
                path.addQuadCurve(to: end, control: c)
                lastControl = c
                current = end
            case UInt8(ascii: "a"):
                let rx = try scanner.number(), ry = try scanner.number()
                let rotation = try scanner.number()
                let largeArc = try scanner.flag(), sweep = try scanner.flag()
                let end = try point()
                addArc(to: path, from: current, to: end, rx: rx, ry: ry,
                       rotation: rotation, largeArc: largeArc, sweep: sweep)
                lastControl = nil
                current = end
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = subpathStart
                lastControl = nil
            default:
                throw ParseError.unexpectedCharacter(Character(UnicodeScalar(command)), offset: scanner.offset)
            }
            lastCommand = command
        }
        return path
    }

    private static func reflected(_ control: CGPoint?, about point: CGPoint, if last: UInt8, in commands: String) -> CGPoint {
        guard let control, commands.utf8.contains(last) else { return point }
        return CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
    }

    /// Converts an SVG endpoint arc to cubic Béziers (SVG 1.1 appendix F.6).
    private static func addArc(to path: CGMutablePath, from p0: CGPoint, to p1: CGPoint,
                               rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat,
                               largeArc: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 0, ry > 0, p0 != p1 else {
            if p0 != p1 { path.addLine(to: p1) }
            return
        }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy

        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            let k = lambda.squareRoot()
            rx *= k
            ry *= k
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coefficient = (max(0, numerator) / denominator).squareRoot()
        if largeArc == sweep { coefficient = -coefficient }
        let cx1 = coefficient * rx * y1 / ry
        let cy1 = -coefficient * ry * x1 / rx
        let cx = cosPhi * cx1 - sinPhi * cy1 + (p0.x + p1.x) / 2
        let cy = sinPhi * cx1 + cosPhi * cy1 + (p0.y + p1.y) / 2

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let step = delta / CGFloat(segments)
        let t = 4 / 3 * tan(step / 4)
        func onEllipse(_ a: CGFloat) -> (CGPoint, CGPoint) {
            let ca = cos(a), sa = sin(a)
            let point = CGPoint(x: cx + rx * ca * cosPhi - ry * sa * sinPhi,
                                y: cy + rx * ca * sinPhi + ry * sa * cosPhi)
            let tangent = CGPoint(x: -rx * sa * cosPhi - ry * ca * sinPhi,
                                  y: -rx * sa * sinPhi + ry * ca * cosPhi)
            return (point, tangent)
        }
        var a = theta1
        var (start, startTangent) = onEllipse(a)
        for index in 0..<segments {
            a += step
            var (end, endTangent) = onEllipse(a)
            if index == segments - 1 { end = p1 }
            path.addCurve(
                to: end,
                control1: CGPoint(x: start.x + t * startTangent.x, y: start.y + t * startTangent.y),
                control2: CGPoint(x: end.x - t * endTangent.x, y: end.y - t * endTangent.y)
            )
            (start, startTangent) = (end, endTangent)
            _ = endTangent
        }
    }

    private struct Scanner {
        let bytes: [UInt8]
        var offset = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        func peek() -> UInt8? { offset < bytes.count ? bytes[offset] : nil }
        mutating func advance() { offset += 1 }

        static func isCommand(_ byte: UInt8) -> Bool {
            "MmLlHhVvCcSsQqTtAaZz".utf8.contains(byte)
        }

        mutating func skipSeparators() {
            while let byte = peek(), byte == 0x20 || byte == 0x2C || (0x09...0x0D).contains(byte) {
                advance()
            }
        }

        mutating func flag() throws -> Bool {
            skipSeparators()
            switch peek() {
            case UInt8(ascii: "0"): advance(); return false
            case UInt8(ascii: "1"): advance(); return true
            default: throw ParseError.missingNumber(offset: offset)
            }
        }

        mutating func number() throws -> CGFloat {
            skipSeparators()
            let start = offset
            if let sign = peek(), sign == UInt8(ascii: "-") || sign == UInt8(ascii: "+") { advance() }
            var digits = 0
            var sawDot = false
            while let byte = peek() {
                if (0x30...0x39).contains(byte) {
                    digits += 1
                } else if byte == UInt8(ascii: "."), !sawDot {
                    sawDot = true
                } else {
                    break
                }
                advance()
            }
            if digits > 0, let e = peek(), e == UInt8(ascii: "e") || e == UInt8(ascii: "E") {
                advance()
                if let sign = peek(), sign == UInt8(ascii: "-") || sign == UInt8(ascii: "+") { advance() }
                while let byte = peek(), (0x30...0x39).contains(byte) { advance() }
            }
            guard digits > 0,
                  let text = String(bytes: bytes[start..<offset], encoding: .ascii),
                  let value = Double(text), value.isFinite
            else { throw ParseError.missingNumber(offset: start) }
            return CGFloat(value)
        }
    }
}
