import CoreGraphics
import Foundation

/// Section 3.5: Normalized [0,1] crop box relative to the page's CropBox display rectangle
/// AFTER applying PDF /Rotate (origin at top-left, y pointing down; x + w <= 1, y + h <= 1).
public struct CropRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        let cx = min(max(x, 0.0), 1.0)
        let cy = min(max(y, 0.0), 1.0)
        let cw = min(max(w, 0.001), 1.0 - cx)
        let ch = min(max(h, 0.001), 1.0 - cy)
        self.x = cx
        self.y = cy
        self.w = cw
        self.h = ch
    }

    public static let full = CropRect(x: 0, y: 0, w: 1, h: 1)

    public var area: Double { w * h }

    public func roundedTo3Decimals() -> CropRect {
        let rx = x.roundedTo3Decimals()
        let ry = y.roundedTo3Decimals()
        let rw = min(w.roundedTo3Decimals(), (1.0 - rx).roundedTo3Decimals())
        let rh = min(h.roundedTo3Decimals(), (1.0 - ry).roundedTo3Decimals())
        return CropRect(x: rx, y: ry, w: max(rw, 0.001), h: max(rh, 0.001))
    }

    /// Converts this normalized display-space crop box back to an unrotated PDF user-space CGRect
    /// given the page's original CropBox and its PDF `/Rotate` angle (0, 90, 180, 270 clockwise).
    public func toPDFCropBox(originalCropBox: CGRect, pdfRotation: Int) -> CGRect {
        let bx = Double(originalCropBox.origin.x)
        let by = Double(originalCropBox.origin.y)
        let bw = Double(originalCropBox.size.width)
        let bh = Double(originalCropBox.size.height)
        let rot = ((pdfRotation % 360) + 360) % 360

        switch rot {
        case 90:
            // 90 deg CW: display x = v (bottom->top), display y = u (left->right)
            return CGRect(
                x: bx + y * bw,
                y: by + x * bh,
                width: h * bw,
                height: w * bh
            )
        case 180:
            // 180 deg CW: display x = 1 - u, display y = v
            return CGRect(
                x: bx + (1.0 - x - w) * bw,
                y: by + y * bh,
                width: w * bw,
                height: h * bh
            )
        case 270:
            // 270 deg CW (90 CCW): display x = 1 - v, display y = 1 - u
            return CGRect(
                x: bx + (1.0 - y - h) * bw,
                y: by + (1.0 - x - w) * bh,
                width: h * bw,
                height: w * bh
            )
        default:
            // 0 deg: display x = u, display y = 1 - v
            return CGRect(
                x: bx + x * bw,
                y: by + (1.0 - y - h) * bh,
                width: w * bw,
                height: h * bh
            )
        }
    }

    /// Inverse conversion: converts an unrotated PDF CropBox sub-rectangle into normalized display coordinates.
    public static func fromPDFCropBox(_ subRect: CGRect, originalCropBox: CGRect, pdfRotation: Int) -> CropRect {
        guard originalCropBox.width > 0, originalCropBox.height > 0 else { return .full }
        let u0 = Double((subRect.minX - originalCropBox.minX) / originalCropBox.width)
        let uw = Double(subRect.width / originalCropBox.width)
        let v0 = Double((subRect.minY - originalCropBox.minY) / originalCropBox.height)
        let vh = Double(subRect.height / originalCropBox.height)
        let rot = ((pdfRotation % 360) + 360) % 360

        switch rot {
        case 90:
            return CropRect(x: v0, y: u0, w: vh, h: uw)
        case 180:
            return CropRect(x: 1.0 - u0 - uw, y: v0, w: uw, h: vh)
        case 270:
            return CropRect(x: 1.0 - v0 - vh, y: 1.0 - u0 - uw, w: vh, h: uw)
        default:
            return CropRect(x: u0, y: 1.0 - v0 - vh, w: uw, h: vh)
        }
    }
}
