import Foundation

/// Pure Swift implementation of the Section 2.3.3 auto-crop algorithm.
/// Input: 8-bit grayscale pixel buffer (row-major, top-to-bottom, long side 512 px, white background).
/// Output: Normalized display-space `CropRect` (Section 3.5).
public enum AutoCrop {
    public static let targetLongSidePx: Int = 512
    public static let minOtsuThreshold: UInt8 = 128
    public static let maxOtsuThreshold: UInt8 = 230
    public static let blackBorderInkRatio: Double = 0.60
    public static let maxBlackBorderFraction: Double = 0.08
    public static let blankLineInkRatio: Double = 0.002 // 0.2%
    public static let consecutiveNonBlankLines: Int = 3
    public static let outwardExpandFraction: Double = 0.02 // 2%
    public static let minContentAreaFraction: Double = 0.20 // 20%
    public static let maxSamplePages: Int = 40

    /// Computes Otsu's binarization threshold clamped to [128, 230].
    public static func otsuThreshold(gray: [UInt8]) -> UInt8 {
        guard !gray.isEmpty else { return minOtsuThreshold }
        var hist = [Int](repeating: 0, count: 256)
        for p in gray {
            hist[Int(p)] += 1
        }
        let total = Double(gray.count)
        var sumAll = 0.0
        for t in 0..<256 {
            sumAll += Double(t * hist[t])
        }

        var sumB = 0.0
        var wB = 0.0
        var maxBetweenVar = -1.0
        var bestT = Int(minOtsuThreshold)

        for t in 0..<256 {
            wB += Double(hist[t])
            if wB == 0 { continue }
            let wF = total - wB
            if wF == 0 { break }

            sumB += Double(t * hist[t])
            let mB = sumB / wB
            let mF = (sumAll - sumB) / wF
            let diff = mB - mF
            let betweenVar = wB * wF * diff * diff
            if betweenVar > maxBetweenVar {
                maxBetweenVar = betweenVar
                bestT = t
            }
        }

        let clamped = min(max(bestT, Int(minOtsuThreshold)), Int(maxOtsuThreshold))
        return UInt8(clamped)
    }

    /// Implements steps 2–7 of Section 2.3.3 for a single grayscale page image.
    /// Returns `nil` if the page is nearly blank (content area < 20%) or invalid.
    public static func contentBox(gray: [UInt8], width: Int, height: Int) -> CropRect? {
        guard width >= 8, height >= 8, gray.count == width * height else { return nil }

        // Step 2: Otsu threshold clamped to [128, 230]; ink = pixel < t
        let threshold = otsuThreshold(gray: gray)

        // Step 3: Remove scanner black borders (ink ratio >= 60%, scanning inward at most 8%)
        let maxTopBottomScan = Int(floor(Double(height) * maxBlackBorderFraction))
        let maxLeftRightScan = Int(floor(Double(width) * maxBlackBorderFraction))

        var topLimit = 0
        while topLimit < maxTopBottomScan {
            let ink = rowInkCount(gray: gray, width: width, row: topLimit, colStart: 0, colEnd: width, threshold: threshold)
            if Double(ink) / Double(width) >= blackBorderInkRatio {
                topLimit += 1
            } else {
                break
            }
        }

        var bottomLimit = height - 1
        var bottomScanned = 0
        while bottomScanned < maxTopBottomScan && bottomLimit > topLimit {
            let ink = rowInkCount(gray: gray, width: width, row: bottomLimit, colStart: 0, colEnd: width, threshold: threshold)
            if Double(ink) / Double(width) >= blackBorderInkRatio {
                bottomLimit -= 1
                bottomScanned += 1
            } else {
                break
            }
        }

        var leftLimit = 0
        while leftLimit < maxLeftRightScan {
            let ink = colInkCount(gray: gray, width: width, col: leftLimit, rowStart: 0, rowEnd: height, threshold: threshold)
            if Double(ink) / Double(height) >= blackBorderInkRatio {
                leftLimit += 1
            } else {
                break
            }
        }

        var rightLimit = width - 1
        var rightScanned = 0
        while rightScanned < maxLeftRightScan && rightLimit > leftLimit {
            let ink = colInkCount(gray: gray, width: width, col: rightLimit, rowStart: 0, rowEnd: height, threshold: threshold)
            if Double(ink) / Double(height) >= blackBorderInkRatio {
                rightLimit -= 1
                rightScanned += 1
            } else {
                break
            }
        }

        guard leftLimit < rightLimit, topLimit < bottomLimit else { return nil }

        let interiorWidth = rightLimit - leftLimit + 1
        let interiorHeight = bottomLimit - topLimit + 1

        // Step 4 & 5: Denoise (row/col ink ratio < 0.2% is blank) and find first 3 consecutive non-blank rows/cols
        var rowNonBlank = [Bool](repeating: false, count: height)
        for r in topLimit...bottomLimit {
            let ink = rowInkCount(gray: gray, width: width, row: r, colStart: leftLimit, colEnd: rightLimit + 1, threshold: threshold)
            rowNonBlank[r] = (Double(ink) / Double(interiorWidth)) >= blankLineInkRatio
        }

        var colNonBlank = [Bool](repeating: false, count: width)
        for c in leftLimit...rightLimit {
            let ink = colInkCount(gray: gray, width: width, col: c, rowStart: topLimit, rowEnd: bottomLimit + 1, threshold: threshold)
            colNonBlank[c] = (Double(ink) / Double(interiorHeight)) >= blankLineInkRatio
        }

        guard
            let contentTop = findFirstRun(in: rowNonBlank, from: topLimit, to: bottomLimit, step: 1, length: consecutiveNonBlankLines),
            let contentBottom = findFirstRun(in: rowNonBlank, from: bottomLimit, to: topLimit, step: -1, length: consecutiveNonBlankLines),
            let contentLeft = findFirstRun(in: colNonBlank, from: leftLimit, to: rightLimit, step: 1, length: consecutiveNonBlankLines),
            let contentRight = findFirstRun(in: colNonBlank, from: rightLimit, to: leftLimit, step: -1, length: consecutiveNonBlankLines),
            contentTop <= contentBottom,
            contentLeft <= contentRight
        else {
            return nil
        }

        // Convert pixel indices to normalized [0, 1]
        let rawLeft = Double(contentLeft) / Double(width)
        let rawRight = Double(contentRight + 1) / Double(width)
        let rawTop = Double(contentTop) / Double(height)
        let rawBottom = Double(contentBottom + 1) / Double(height)

        // Step 6: Expand outward by 2% relative to page width/height and clamp
        let expLeft = max(0.0, rawLeft - outwardExpandFraction)
        let expRight = min(1.0, rawRight + outwardExpandFraction)
        let expTop = max(0.0, rawTop - outwardExpandFraction)
        let expBottom = min(1.0, rawBottom + outwardExpandFraction)

        let w = expRight - expLeft
        let h = expBottom - expTop

        // Step 7: Content box area < 20% -> do not crop
        if w * h < minContentAreaFraction {
            return nil
        }

        return CropRect(x: expLeft, y: expTop, w: w, h: h).roundedTo3Decimals()
    }

    /// Detects the tight non-white content bounding box for clean digital / text PDFs
    /// (without scanner black-border stripping or multi-line denoise that could skip thin rules
    /// or small page numbers), adds `outwardExpandFraction` (~2%) padding on every side,
    /// and clamps to `[0, 1]`. Returns `nil` if the page is blank or nearly blank.
    public static func textContentBox(
        gray: [UInt8],
        width: Int,
        height: Int,
        whiteThreshold: UInt8 = 235
    ) -> CropRect? {
        guard width >= 8, height >= 8, gray.count == width * height else { return nil }

        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1

        for y in 0..<height {
            let rowBase = y * width
            for x in 0..<width {
                if gray[rowBase + x] < whiteThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard minX <= maxX, minY <= maxY else { return nil }

        let rawLeft = Double(minX) / Double(width)
        let rawRight = Double(maxX + 1) / Double(width)
        let rawTop = Double(minY) / Double(height)
        let rawBottom = Double(maxY + 1) / Double(height)

        let expLeft = max(0.0, rawLeft - outwardExpandFraction)
        let expRight = min(1.0, rawRight + outwardExpandFraction)
        let expTop = max(0.0, rawTop - outwardExpandFraction)
        let expBottom = min(1.0, rawBottom + outwardExpandFraction)

        let w = expRight - expLeft
        let h = expBottom - expTop
        if w * h < minContentAreaFraction {
            return nil
        }

        return CropRect(x: expLeft, y: expTop, w: w, h: h).roundedTo3Decimals()
    }

    /// Selects up to 40 evenly distributed page indices across the book,
    /// skipping the first 2 and last 2 pages when `pageCount > 4` (Section 2.3.3 step 8 & DEC-004).
    public static func samplePageIndices(pageCount: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let start: Int
        let end: Int
        if pageCount > 4 {
            start = 2
            end = pageCount - 3
        } else {
            start = 0
            end = pageCount - 1
        }
        let span = end - start + 1
        if span <= maxSamplePages {
            return Array(start...end)
        }
        var indices: [Int] = []
        indices.reserveCapacity(maxSamplePages)
        for i in 0..<maxSamplePages {
            let frac = Double(i) / Double(maxSamplePages - 1)
            let idx = start + Int((frac * Double(span - 1)).rounded())
            if indices.last != idx {
                indices.append(idx)
            }
        }
        return indices
    }

    public struct PageSample: Sendable {
        public var pageIndex: Int
        public var box: CropRect

        public init(pageIndex: Int, box: CropRect) {
            self.pageIndex = pageIndex
            self.box = box
        }
    }

    public struct BookCropResult: Equatable, Sendable {
        /// Applies to pages 1, 3, 5... (even page_index)
        public var cropOdd: CropRect?
        /// Applies to pages 2, 4, 6... (odd page_index)
        public var cropEven: CropRect?

        public init(cropOdd: CropRect?, cropEven: CropRect?) {
            self.cropOdd = cropOdd
            self.cropEven = cropEven
        }
    }

    public enum AggregationStrategy: Sendable {
        /// Section 2.3.3 step 8: 10th percentile outward (robust against occasional skewed scan pages).
        case outward10thPercentile
        /// Union across all sampled pages (guarantees zero clipped text/figures/headers on text PDFs).
        case union
    }

    /// Step 8: Aggregate sampled page boxes separately for odd (even page_index) and even (odd page_index) pages.
    /// Defaults to `.outward10thPercentile` for scanned PDFs; pass `.union` for clean digital/text PDFs.
    public static func bookBoxes(
        samples: [PageSample],
        strategy: AggregationStrategy = .outward10thPercentile
    ) -> BookCropResult {
        let oddSamples = samples.filter { $0.pageIndex % 2 == 0 }.map(\.box)
        let evenSamples = samples.filter { $0.pageIndex % 2 == 1 }.map(\.box)

        let oddBox: CropRect?
        let evenBox: CropRect?
        switch strategy {
        case .outward10thPercentile:
            oddBox = aggregateOutward10thPercentile(oddSamples)
            evenBox = aggregateOutward10thPercentile(evenSamples)
        case .union:
            oddBox = aggregateUnion(oddSamples)
            evenBox = aggregateUnion(evenSamples)
        }
        return BookCropResult(cropOdd: oddBox, cropEven: evenBox)
    }

    private static func aggregateUnion(_ boxes: [CropRect]) -> CropRect? {
        guard !boxes.isEmpty else { return nil }
        var left = 1.0
        var top = 1.0
        var right = 0.0
        var bottom = 0.0
        for b in boxes {
            left = min(left, b.x)
            top = min(top, b.y)
            right = max(right, b.x + b.w)
            bottom = max(bottom, b.y + b.h)
        }
        let w = right - left
        let h = bottom - top
        guard w > 0, h > 0, w * h >= minContentAreaFraction else { return nil }
        return CropRect(x: left, y: top, w: w, h: h).roundedTo3Decimals()
    }

    private static func aggregateOutward10thPercentile(_ boxes: [CropRect]) -> CropRect? {
        guard !boxes.isEmpty else { return nil }
        let lefts = boxes.map(\.x).sorted()
        let tops = boxes.map(\.y).sorted()
        let rights = boxes.map { $0.x + $0.w }.sorted()
        let bottoms = boxes.map { $0.y + $0.h }.sorted()

        let left = percentile(sorted: lefts, p: 0.10)
        let top = percentile(sorted: tops, p: 0.10)
        let right = percentile(sorted: rights, p: 0.90)
        let bottom = percentile(sorted: bottoms, p: 0.90)

        let w = right - left
        let h = bottom - top
        guard w > 0, h > 0, w * h >= minContentAreaFraction else { return nil }
        return CropRect(x: left, y: top, w: w, h: h).roundedTo3Decimals()
    }

    private static func percentile(sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        if sorted.count == 1 { return sorted[0] }
        let pos = p * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = Int(ceil(pos))
        if lo == hi { return sorted[lo] }
        let t = pos - Double(lo)
        return sorted[lo] * (1.0 - t) + sorted[hi] * t
    }

    private static func rowInkCount(
        gray: [UInt8], width: Int, row: Int, colStart: Int, colEnd: Int, threshold: UInt8
    ) -> Int {
        let base = row * width
        var count = 0
        for c in colStart..<colEnd {
            if gray[base + c] < threshold {
                count += 1
            }
        }
        return count
    }

    private static func colInkCount(
        gray: [UInt8], width: Int, col: Int, rowStart: Int, rowEnd: Int, threshold: UInt8
    ) -> Int {
        var count = 0
        for r in rowStart..<rowEnd {
            if gray[r * width + col] < threshold {
                count += 1
            }
        }
        return count
    }

    private static func findFirstRun(
        in flags: [Bool], from start: Int, to end: Int, step: Int, length: Int
    ) -> Int? {
        var run = 0
        var runStart = start
        var i = start
        while (step > 0 && i <= end) || (step < 0 && i >= end) {
            if flags[i] {
                if run == 0 { runStart = i }
                run += 1
                if run >= length {
                    return runStart
                }
            } else {
                run = 0
            }
            i += step
        }
        return nil
    }
}
