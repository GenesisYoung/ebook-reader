import Foundation

public enum LayoutMode: String, Codable, CaseIterable, Sendable {
    case single
    case spread
    case continuous
}

public enum ZoomMode: String, Codable, CaseIterable, Sendable {
    case fitWidth = "fit_width"
    case fitPage = "fit_page"
    case custom
}

public enum CropMode: String, Codable, CaseIterable, Sendable {
    case none
    case auto
    case manual
}

/// Section 2.3.2 free zoom step sequence (10%–800%).
public enum ZoomSteps {
    public static let percentages: [Int] = [
        10, 25, 33, 50, 67, 75, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400, 500, 600, 800
    ]

    public static let scales: [Double] = percentages.map { Double($0) / 100.0 }
    public static let minScale: Double = 0.1
    public static let maxScale: Double = 8.0

    public static func clamp(_ scale: Double) -> Double {
        min(max(scale, minScale), maxScale)
    }

    public static func nextZoomIn(from currentScale: Double) -> Double {
        let eps = 0.005
        for s in scales where s > currentScale + eps {
            return s
        }
        return maxScale
    }

    public static func nextZoomOut(from currentScale: Double) -> Double {
        let eps = 0.005
        for s in scales.reversed() where s < currentScale - eps {
            return s
        }
        return minScale
    }
}

public struct BookViewState: Codable, Equatable, Hashable, Sendable {
    public var bookId: String
    public var layoutMode: LayoutMode
    public var coverOffset: Bool
    public var zoomMode: ZoomMode
    public var zoomScale: Double
    public var rotation: Int // 0, 90, 180, 270
    public var cropMode: CropMode
    public var cropOdd: CropRect?  // even page_index (pages 1, 3, 5, ...)
    public var cropEven: CropRect? // odd page_index (pages 2, 4, 6, ...)
    public var updatedAt: Int64

    public init(
        bookId: String,
        layoutMode: LayoutMode = .continuous,
        coverOffset: Bool = true,
        zoomMode: ZoomMode = .fitWidth,
        zoomScale: Double = 1.0,
        rotation: Int = 0,
        cropMode: CropMode = .none,
        cropOdd: CropRect? = nil,
        cropEven: CropRect? = nil,
        updatedAt: Int64 = FolioTime.nowMillis()
    ) {
        self.bookId = bookId
        self.layoutMode = layoutMode
        self.coverOffset = coverOffset
        self.zoomMode = zoomMode
        self.zoomScale = ZoomSteps.clamp(zoomScale)
        self.rotation = Self.normalizeRotation(rotation)
        self.cropMode = cropMode
        self.cropOdd = cropOdd
        self.cropEven = cropEven
        self.updatedAt = updatedAt
    }

    public static func normalizeRotation(_ degrees: Int) -> Int {
        let snapped = ((degrees % 360) + 360) % 360
        switch snapped {
        case 90, 180, 270: return snapped
        default: return 0
        }
    }

    /// Returns the active normalized display crop rect for a 0-based page_index (Section 3.5).
    public func activeCropRect(forPageIndex pageIndex: Int) -> CropRect? {
        guard cropMode != .none else { return nil }
        // Section 3.5: crop_odd applies to pages 1, 3, 5... (even page_index);
        // crop_even applies to pages 2, 4, 6... (odd page_index).
        if pageIndex % 2 == 0 {
            return cropOdd ?? cropEven
        } else {
            return cropEven ?? cropOdd
        }
    }
}
