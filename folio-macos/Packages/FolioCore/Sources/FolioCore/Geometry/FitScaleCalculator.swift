import CoreGraphics
import Foundation

/// Pure fit-scale geometry calculator for single-page, continuous, and two-page spread layouts.
/// Ensures Fit Width and Fit Page actually fit the visible viewport with tight outer margins
/// (`<= 8 pt`) and inter-page gaps (`<= 8 pt`).
public enum FitScaleCalculator {
    public static let maxOuterMarginPt: Double = 8.0
    public static let maxInterPageGapPt: Double = 8.0
    public static let defaultOuterMarginPt: Double = 4.0
    public static let defaultInterPageGapPt: Double = 6.0

    /// Returns clamped `(outerMargin, interPageGap)` both strictly `<= 8 pt` for fit-mode layout.
    public static func fitMargins(forPageGapPt pageGapPt: Double) -> (outerMargin: Double, interPageGap: Double) {
        let clampedGap = min(max(pageGapPt, 0.0), maxInterPageGapPt)
        let outer = min(max(clampedGap / 2.0, 2.0), maxOuterMarginPt)
        return (outerMargin: outer, interPageGap: clampedGap)
    }

    /// Computes display-oriented `(width, height)` in PDF points for a page cropBox and rotation.
    public static func displayPageSize(cropBox: CGRect, rotation: Int) -> (width: Double, height: Double) {
        let rot = ((rotation % 360) + 360) % 360
        let w = (rot == 90 || rot == 270) ? Double(cropBox.height) : Double(cropBox.width)
        let h = (rot == 90 || rot == 270) ? Double(cropBox.width) : Double(cropBox.height)
        return (width: max(w, 0), height: max(h, 0))
    }

    /// Computes exact target scale factor for `.fitWidth`, `.fitPage`, or `.custom`.
    ///
    /// - Fit Width:
    ///   `scale = (viewWidth - 2 * outerMargin - interPageGap * (columns - 1)) / sum(pageWidths)`
    /// - Fit Page:
    ///   `scale = min(scaleW, (viewHeight - 2 * outerMargin) / max(pageHeights))`
    ///
    /// Both `outerMargin` and `interPageGap` are clamped to `[0, 8]` pt.
    public static func computeScale(
        mode: ZoomMode,
        customScale: Double = 1.0,
        viewWidth: Double,
        viewHeight: Double,
        pageSizes: [(width: Double, height: Double)],
        outerMargin: Double = defaultOuterMarginPt,
        interPageGap: Double = defaultInterPageGapPt
    ) -> Double {
        if mode == .custom {
            return ZoomSteps.clamp(customScale)
        }
        guard viewWidth > 40.0, viewHeight > 40.0 else { return 1.0 }
        let validPages = pageSizes.filter { $0.width > 0.0 && $0.height > 0.0 }
        guard !validPages.isEmpty else { return 1.0 }

        let columns = validPages.count
        let clampedOuter = min(max(outerMargin, 0.0), maxOuterMarginPt)
        let clampedGap = min(max(interPageGap, 0.0), maxInterPageGapPt)

        let sumWidths = validPages.reduce(0.0) { $0 + $1.width }
        let maxHeight = validPages.map(\.height).max() ?? 1.0

        let availW = max(viewWidth - 2.0 * clampedOuter - clampedGap * Double(columns - 1), 50.0)
        let availH = max(viewHeight - 2.0 * clampedOuter, 50.0)

        let scaleW = availW / sumWidths
        let scaleH = availH / maxHeight

        let raw: Double
        switch mode {
        case .fitWidth:
            raw = scaleW
        case .fitPage:
            raw = min(scaleW, scaleH)
        case .custom:
            raw = customScale
        }
        return ZoomSteps.clamp(raw)
    }
}
