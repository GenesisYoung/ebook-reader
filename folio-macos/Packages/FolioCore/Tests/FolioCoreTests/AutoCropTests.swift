import Foundation
import Testing
@testable import FolioCore

@Suite("AutoCrop Algorithm (Section 2.3.3)")
struct AutoCropTests {
    private static func makeBlankPage(width: Int, height: Int, fill: UInt8 = 255) -> [UInt8] {
        [UInt8](repeating: fill, count: width * height)
    }

    private static func drawRect(
        in gray: inout [UInt8], width: Int, height: Int,
        x0: Int, y0: Int, x1: Int, y1: Int, value: UInt8
    ) {
        let cx0 = max(0, x0), cx1 = min(width, x1)
        let cy0 = max(0, y0), cy1 = min(height, y1)
        for y in cy0..<cy1 {
            let row = y * width
            for x in cx0..<cx1 {
                gray[row + x] = value
            }
        }
    }

    @Test("Detects known margins and applies 2% outward expansion")
    func testKnownMargins() {
        let w = 400, h = 512
        var gray = Self.makeBlankPage(width: w, height: h)
        // Content from x: 15%..85% (60..340), y: 12%..88% (61..451)
        for lineY in stride(from: 62, to: 445, by: 16) {
            Self.drawRect(in: &gray, width: w, height: h, x0: 60, y0: lineY, x1: 340, y1: lineY + 6, value: 30)
        }

        let box = AutoCrop.contentBox(gray: gray, width: w, height: h)
        #expect(box != nil)
        if let box {
            // Expected x ~ 0.15 - 0.02 = 0.13, w ~ 0.70 + 0.04 = 0.74
            #expect(abs(box.x - 0.13) < 0.015)
            #expect(abs(box.w - 0.74) < 0.015)
            #expect(abs(box.y - (62.0 / 512.0 - 0.02)) < 0.015)
        }
    }

    @Test("Strips black scanner borders (<= 8% edge, ink >= 60%) and ignores stray noise")
    func testBlackBorderAndNoise() {
        let w = 400, h = 512
        var gray = Self.makeBlankPage(width: w, height: h)

        // 3% black scanner border on left (12 px) and top (15 px)
        Self.drawRect(in: &gray, width: w, height: h, x0: 0, y0: 0, x1: 12, y1: h, value: 5)
        Self.drawRect(in: &gray, width: w, height: h, x0: 0, y0: 0, x1: w, y1: 15, value: 5)

        // Stray 2-row noise in margin (must be ignored by 3-consecutive rule)
        Self.drawRect(in: &gray, width: w, height: h, x0: 100, y0: 30, x1: 200, y1: 32, value: 20)

        // Real text block at x: 20%..80% (80..320), y: 20%..80% (102..410)
        for lineY in stride(from: 102, to: 405, by: 14) {
            Self.drawRect(in: &gray, width: w, height: h, x0: 80, y0: lineY, x1: 320, y1: lineY + 6, value: 25)
        }

        let box = AutoCrop.contentBox(gray: gray, width: w, height: h)
        #expect(box != nil)
        if let box {
            // Left should be near 0.20 - 0.02 = 0.18 (NOT 0.0 from the black border!)
            #expect(abs(box.x - 0.18) < 0.015)
            // Top should be near 0.20 - 0.02 = 0.18 (NOT 0.0 from border or 0.06 from 2-row noise!)
            #expect(abs(box.y - 0.18) < 0.015)
        }
    }

    @Test("Returns nil for nearly blank pages (area < 20%)")
    func testBlankPageNotCropped() {
        let w = 400, h = 512
        var gray = Self.makeBlankPage(width: w, height: h)
        // Tiny 20x20 dot in center -> area < 20%
        Self.drawRect(in: &gray, width: w, height: h, x0: 190, y0: 246, x1: 210, y1: 266, value: 10)
        #expect(AutoCrop.contentBox(gray: gray, width: w, height: h) == nil)
    }

    @Test("Book-wide aggregation separates odd/even pages and takes 10th percentile outward")
    func testBookWideAggregation() {
        var samples: [AutoCrop.PageSample] = []
        // Odd human pages (even page_index): wider left margin (x ~ 0.14), one outlier at 0.08
        for i in 0..<10 {
            let x = (i == 0) ? 0.08 : 0.14
            samples.append(.init(pageIndex: i * 2, box: CropRect(x: x, y: 0.10, w: 0.74, h: 0.80)))
        }
        // Even human pages (odd page_index): shifted left (x ~ 0.06)
        for i in 0..<10 {
            samples.append(.init(pageIndex: i * 2 + 1, box: CropRect(x: 0.06, y: 0.10, w: 0.74, h: 0.80)))
        }

        let res = AutoCrop.bookBoxes(samples: samples)
        #expect(res.cropOdd != nil)
        #expect(res.cropEven != nil)
        #expect(res.cropOdd!.x > res.cropEven!.x)
        // 10th percentile of [0.08, 0.14, ..., 0.14] (10 items, pos = 0.9) = 0.08*0.1 + 0.14*0.9 = 0.134
        #expect(abs(res.cropOdd!.x - 0.134) < 0.002)
    }

    @Test("samplePageIndices skips first/last 2 pages and caps at 40")
    func testSamplePageIndices() {
        let indices = AutoCrop.samplePageIndices(pageCount: 500)
        #expect(indices.count == 40)
        #expect(indices.first == 2)
        #expect(indices.last == 497)

        let short = AutoCrop.samplePageIndices(pageCount: 3)
        #expect(short == [0, 1, 2])
    }

    @Test("textContentBox detects tight non-white bounds including thin 1px rules and adds 2% padding")
    func testTextContentBox() {
        let w = 400, h = 512
        var gray = Self.makeBlankPage(width: w, height: h)
        // Thin 1px header rule at y = 50 (x: 48..352) + body text down to y = 450
        Self.drawRect(in: &gray, width: w, height: h, x0: 48, y0: 50, x1: 352, y1: 51, value: 80)
        Self.drawRect(in: &gray, width: w, height: h, x0: 56, y0: 80, x1: 344, y1: 450, value: 30)

        let box = AutoCrop.textContentBox(gray: gray, width: w, height: h)
        #expect(box != nil)
        if let box {
            // 48/400 = 0.12 -> -0.02 = 0.10; 352/400 = 0.88 -> +0.02 = 0.90 => w = 0.80
            #expect(abs(box.x - 0.10) < 0.005)
            #expect(abs(box.w - 0.80) < 0.005)
            // 50/512 = 0.0977 -> -0.02 = 0.078 (thin 1px header rule preserved!)
            #expect(abs(box.y - (50.0 / 512.0 - 0.02)) < 0.005)
        }

        // Completely white page returns nil
        let empty = Self.makeBlankPage(width: w, height: h)
        #expect(AutoCrop.textContentBox(gray: empty, width: w, height: h) == nil)
    }

    @Test("bookBoxes union strategy takes exact union separately for odd and even pages")
    func testBookWideUnionAggregation() {
        let samples: [AutoCrop.PageSample] = [
            // Odd pages (even pageIndex: 0, 2, 4)
            .init(pageIndex: 0, box: CropRect(x: 0.12, y: 0.10, w: 0.72, h: 0.78)), // right=0.84, bottom=0.88
            .init(pageIndex: 2, box: CropRect(x: 0.09, y: 0.12, w: 0.76, h: 0.74)), // left=0.09, right=0.85
            .init(pageIndex: 4, box: CropRect(x: 0.11, y: 0.08, w: 0.75, h: 0.82)), // top=0.08, right=0.86, bottom=0.90
            // Even pages (odd pageIndex: 1, 3)
            .init(pageIndex: 1, box: CropRect(x: 0.15, y: 0.11, w: 0.70, h: 0.76)), // right=0.85, bottom=0.87
            .init(pageIndex: 3, box: CropRect(x: 0.14, y: 0.09, w: 0.74, h: 0.80)), // left=0.14, top=0.09, right=0.88, bottom=0.89
        ]

        let res = AutoCrop.bookBoxes(samples: samples, strategy: .union)
        #expect(res.cropOdd != nil)
        #expect(res.cropEven != nil)
        // Odd union: left=0.09, top=0.08, right=0.86 (w=0.77), bottom=0.90 (h=0.82)
        #expect(abs(res.cropOdd!.x - 0.09) < 0.002)
        #expect(abs(res.cropOdd!.y - 0.08) < 0.002)
        #expect(abs(res.cropOdd!.w - 0.77) < 0.002)
        #expect(abs(res.cropOdd!.h - 0.82) < 0.002)
        // Even union: left=0.14, top=0.09, right=0.88 (w=0.74), bottom=0.89 (h=0.80)
        #expect(abs(res.cropEven!.x - 0.14) < 0.002)
        #expect(abs(res.cropEven!.y - 0.09) < 0.002)
        #expect(abs(res.cropEven!.w - 0.74) < 0.002)
        #expect(abs(res.cropEven!.h - 0.80) < 0.002)
    }
}

@Suite("FitScaleCalculator (Fit Width / Fit Page Math)")
struct FitScaleCalculatorTests {
    @Test("Single-page Fit Width uses (viewWidth - 2*outerMargin) / pageWidth")
    func testSinglePageFitWidth() {
        let scale = FitScaleCalculator.computeScale(
            mode: .fitWidth,
            viewWidth: 1200,
            viewHeight: 800,
            pageSizes: [(width: 600, height: 800)],
            outerMargin: 4,
            interPageGap: 6
        )
        // (1200 - 8) / 600 = 1192 / 600 = 1.986666...
        #expect(abs(scale - (1192.0 / 600.0)) < 0.0001)
    }

    @Test("Two-page spread Fit Width uses (viewWidth - 2*outerMargin - interPageGap) / (wL + wR)")
    func testTwoPageSpreadFitWidthAsymmetric() {
        let scale = FitScaleCalculator.computeScale(
            mode: .fitWidth,
            viewWidth: 1400,
            viewHeight: 900,
            pageSizes: [(width: 462.0, height: 615.0), (width: 464.0, height: 615.0)],
            outerMargin: 4,
            interPageGap: 6
        )
        // (1400 - 8 - 6) / (462 + 464) = 1386 / 926 = 1.49676...
        #expect(abs(scale - (1386.0 / 926.0)) < 0.0001)
    }

    @Test("outerMargin and interPageGap are strictly clamped to <= 8pt")
    func testMarginAndGapClamping() {
        let clamped = FitScaleCalculator.fitMargins(forPageGapPt: 24.0)
        #expect(clamped.outerMargin <= 8.0)
        #expect(clamped.interPageGap <= 8.0)

        let scale = FitScaleCalculator.computeScale(
            mode: .fitWidth,
            viewWidth: 1200,
            viewHeight: 800,
            pageSizes: [(width: 500, height: 700), (width: 500, height: 700)],
            outerMargin: 30,
            interPageGap: 30
        )
        // Clamped to outer=8, gap=8 => (1200 - 16 - 8) / 1000 = 1.176
        #expect(abs(scale - 1.176) < 0.0001)
    }

    @Test("Fit Page picks min(scaleW, scaleH) for both height- and width-constrained viewports")
    func testFitPageBothConstraints() {
        // Height-constrained: wide 1600x700 viewport, two 500x800 pages
        let heightConstrained = FitScaleCalculator.computeScale(
            mode: .fitPage,
            viewWidth: 1600,
            viewHeight: 700,
            pageSizes: [(width: 500, height: 800), (width: 500, height: 800)],
            outerMargin: 4,
            interPageGap: 6
        )
        // scaleW = (1600 - 14)/1000 = 1.586, scaleH = (700 - 8)/800 = 0.865
        #expect(abs(heightConstrained - (692.0 / 800.0)) < 0.0001)

        // Width-constrained: narrow 800x1200 viewport, two 500x700 pages
        let widthConstrained = FitScaleCalculator.computeScale(
            mode: .fitPage,
            viewWidth: 800,
            viewHeight: 1200,
            pageSizes: [(width: 500, height: 700), (width: 500, height: 700)],
            outerMargin: 4,
            interPageGap: 6
        )
        // scaleW = (800 - 14)/1000 = 0.786, scaleH = (1200 - 8)/700 = 1.703
        #expect(abs(widthConstrained - (786.0 / 1000.0)) < 0.0001)
    }

    @Test("displayPageSize swaps width and height for 90/270 rotations")
    func testDisplayPageSizeRotation() {
        let box = CGRect(x: 10, y: 20, width: 612, height: 792)
        let r0 = FitScaleCalculator.displayPageSize(cropBox: box, rotation: 0)
        let r90 = FitScaleCalculator.displayPageSize(cropBox: box, rotation: 90)
        let r270 = FitScaleCalculator.displayPageSize(cropBox: box, rotation: 270)
        #expect(r0.width == 612 && r0.height == 792)
        #expect(r90.width == 792 && r90.height == 612)
        #expect(r270.width == 792 && r270.height == 612)
    }

    @Test("Cropped spread Fit Width scale is >= 1.15x uncropped Fit-to-window scale")
    func testCroppedSpreadTextGainOverUncroppedFitPage() {
        // US Letter 612x792 in a 1400x880 window (Preview Fit-to-window baseline vs Folio Fit Width + Auto-Crop)
        let uncroppedFitPage = FitScaleCalculator.computeScale(
            mode: .fitPage,
            viewWidth: 1400,
            viewHeight: 880,
            pageSizes: [(width: 612, height: 792), (width: 612, height: 792)],
            outerMargin: 8,
            interPageGap: 8
        )
        // Typical textbook crop (76% width, 78% height)
        let croppedFitWidth = FitScaleCalculator.computeScale(
            mode: .fitWidth,
            viewWidth: 1400,
            viewHeight: 880,
            pageSizes: [(width: 612 * 0.76, height: 792 * 0.78), (width: 612 * 0.76, height: 792 * 0.78)],
            outerMargin: 4,
            interPageGap: 6
        )
        #expect(croppedFitWidth / uncroppedFitPage >= 1.15)
    }
}
