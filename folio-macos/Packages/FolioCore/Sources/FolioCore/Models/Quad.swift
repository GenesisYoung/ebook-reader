import CoreGraphics
import Foundation

/// Section 3.4: 8-number quadrilateral in Acrobat-compatible PDF /QuadPoints order:
/// [x1, y1, x2, y2, x3, y3, x4, y4]
///  top-left, top-right, bottom-left, bottom-right
/// in unrotated PDF page user space (bottom-left origin, y pointing up).
public struct Quad: Equatable, Hashable, Sendable {
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double
    public var x3: Double
    public var y3: Double
    public var x4: Double
    public var y4: Double

    public init(
        x1: Double, y1: Double,
        x2: Double, y2: Double,
        x3: Double, y3: Double,
        x4: Double, y4: Double
    ) {
        self.x1 = x1; self.y1 = y1
        self.x2 = x2; self.y2 = y2
        self.x3 = x3; self.y3 = y3
        self.x4 = x4; self.y4 = y4
    }

    /// Creates an axis-aligned quad from a PDF user-space CGRect (bottom-left origin, y up).
    public init(rect: CGRect) {
        let minX = Double(rect.minX)
        let maxX = Double(rect.maxX)
        let minY = Double(rect.minY)
        let maxY = Double(rect.maxY)
        // top-left, top-right, bottom-left, bottom-right
        self.init(
            x1: minX, y1: maxY,
            x2: maxX, y2: maxY,
            x3: minX, y3: minY,
            x4: maxX, y4: minY
        )
    }

    public init?(values: [Double]) {
        guard values.count == 8 else { return nil }
        self.init(
            x1: values[0], y1: values[1],
            x2: values[2], y2: values[3],
            x3: values[4], y3: values[5],
            x4: values[6], y4: values[7]
        )
    }

    public var values: [Double] {
        [x1, y1, x2, y2, x3, y3, x4, y4]
    }

    public var topLeft: CGPoint { CGPoint(x: x1, y: y1) }
    public var topRight: CGPoint { CGPoint(x: x2, y: y2) }
    public var bottomLeft: CGPoint { CGPoint(x: x3, y: y3) }
    public var bottomRight: CGPoint { CGPoint(x: x4, y: y4) }

    public var boundingRect: CGRect {
        let minX = min(min(x1, x2), min(x3, x4))
        let maxX = max(max(x1, x2), max(x3, x4))
        let minY = min(min(y1, y2), min(y3, y4))
        let maxY = max(max(y1, y2), max(y3, y4))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Top edge Y in PDF user space (larger Y = higher on the page).
    public var topEdgeY: Double {
        max(y1, y2)
    }

    public func roundedTo3Decimals() -> Quad {
        Quad(
            x1: x1.roundedTo3Decimals(), y1: y1.roundedTo3Decimals(),
            x2: x2.roundedTo3Decimals(), y2: y2.roundedTo3Decimals(),
            x3: x3.roundedTo3Decimals(), y3: y3.roundedTo3Decimals(),
            x4: x4.roundedTo3Decimals(), y4: y4.roundedTo3Decimals()
        )
    }

    /// Four polygon corners in drawing order (top-left -> top-right -> bottom-right -> bottom-left).
    public var polygonPoints: [CGPoint] {
        [topLeft, topRight, bottomRight, bottomLeft]
    }
}

extension Quad: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let arr = try container.decode([Double].self)
        guard let q = Quad(values: arr) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Quad must contain exactly 8 numbers, got \(arr.count)"
            )
        }
        self = q
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(roundedTo3Decimals().values)
    }
}
