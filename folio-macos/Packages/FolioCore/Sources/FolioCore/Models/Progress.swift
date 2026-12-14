import Foundation

public struct ReadingProgress: Codable, Equatable, Hashable, Sendable {
    public var bookId: String
    public var pageIndex: Int
    public var offsetInPage: Double
    public var fraction: Double
    public var deviceId: String
    public var updatedAt: Int64

    public init(
        bookId: String,
        pageIndex: Int,
        offsetInPage: Double = 0.0,
        fraction: Double,
        deviceId: String,
        updatedAt: Int64 = FolioTime.nowMillis()
    ) {
        self.bookId = bookId
        self.pageIndex = max(0, pageIndex)
        self.offsetInPage = Self.clampOffset(offsetInPage)
        self.fraction = min(max(fraction, 0.0), 1.0)
        self.deviceId = deviceId
        self.updatedAt = updatedAt
    }

    public static func clampOffset(_ offset: Double) -> Double {
        if offset.isNaN || offset < 0.0 { return 0.0 }
        if offset >= 1.0 { return 0.999999 }
        return offset
    }

    /// Section 2.2: fraction = (page_index + offset_in_page) / page_count
    public static func computeFraction(pageIndex: Int, offsetInPage: Double, pageCount: Int) -> Double {
        guard pageCount > 0 else { return 0.0 }
        let clampedPage = min(max(pageIndex, 0), pageCount - 1)
        let clampedOffset = clampOffset(offsetInPage)
        let raw = (Double(clampedPage) + clampedOffset) / Double(pageCount)
        return min(max(raw, 0.0), 1.0)
    }

    /// Section 2.2: round(fraction * 100); when the last page is displayed, treat as 100%.
    public static func displayPercentage(pageIndex: Int, offsetInPage: Double, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        if pageIndex >= pageCount - 1 {
            return 100
        }
        let f = computeFraction(pageIndex: pageIndex, offsetInPage: offsetInPage, pageCount: pageCount)
        return min(max(Int((f * 100.0).rounded()), 0), 100)
    }

    /// Section 2.2: finished books (>= 99.5% or last page displayed).
    public static func isFinished(pageIndex: Int, fraction: Double, pageCount: Int) -> Bool {
        guard pageCount > 0 else { return false }
        return pageIndex >= pageCount - 1 || fraction >= 0.995
    }
}
