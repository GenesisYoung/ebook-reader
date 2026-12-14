import CoreGraphics
import Testing
@testable import FolioCore

@Suite("QuadBuilder and CropRect Coordinate Transforms (Sections 3.4 & 3.5)")
struct GeometryTests {
    @Test("QuadBuilder groups characters into lines and outputs Acrobat QuadPoints order")
    func testQuadBuilderLines() {
        let boxes: [CGRect] = [
            // Line 1 at y=626.1..640.5
            CGRect(x: 72.0, y: 626.1, width: 10.0, height: 14.4),
            CGRect(x: 82.0, y: 626.5, width: 10.0, height: 14.0),
            CGRect(x: 513.2, y: 626.1, width: 10.0, height: 14.4),
            // Line 2 at y=608.0..622.4
            CGRect(x: 72.0, y: 608.0, width: 12.0, height: 14.4),
            CGRect(x: 290.0, y: 608.0, width: 11.8, height: 14.4),
        ]
        let quads = QuadBuilder.buildQuads(from: boxes)
        #expect(quads.count == 2)
        #expect(quads[0] == Quad(x1: 72.0, y1: 640.5, x2: 523.2, y2: 640.5, x3: 72.0, y3: 626.1, x4: 523.2, y4: 626.1))
        #expect(quads[1] == Quad(x1: 72.0, y1: 622.4, x2: 301.8, y2: 622.4, x3: 72.0, y3: 608.0, x4: 301.8, y4: 608.0))
    }

    @Test("selected_text normalization joins CJK without spaces and English with single spaces")
    func testSelectedTextNormalization() {
        let english = "  The   principle\nof   locality\r\nstates  "
        #expect(QuadBuilder.normalizeSelectedText(english) == "The principle of locality states")

        let cjk = "计算机系统\n深入理解\n核心原理"
        #expect(QuadBuilder.normalizeSelectedText(cjk) == "计算机系统深入理解核心原理")

        let mixed = "深入理解\nCSAPP\n原理"
        #expect(QuadBuilder.normalizeSelectedText(mixed) == "深入理解 CSAPP 原理")
    }

    @Test("CropRect converts to and from PDF CropBox across all 4 rotations with non-zero origin")
    func testCropRectRotations() {
        let orig = CGRect(x: 100, y: 200, width: 612, height: 792)
        let crop = CropRect(x: 0.10, y: 0.08, w: 0.75, h: 0.82)

        for rot in [0, 90, 180, 270] {
            let pdfRect = crop.toPDFCropBox(originalCropBox: orig, pdfRotation: rot)
            #expect(orig.contains(pdfRect) || abs(pdfRect.minX - orig.minX) < 1e-6)
            let roundTrip = CropRect.fromPDFCropBox(pdfRect, originalCropBox: orig, pdfRotation: rot)
            #expect(abs(roundTrip.x - crop.x) < 1e-9)
            #expect(abs(roundTrip.y - crop.y) < 1e-9)
            #expect(abs(roundTrip.w - crop.w) < 1e-9)
            #expect(abs(roundTrip.h - crop.h) < 1e-9)
        }

        // Verify explicit rotation=0 coordinates: top y=0.08, h=0.82 -> PDF y = 200 + (1 - 0.90)*792 = 279.2
        let r0 = crop.toPDFCropBox(originalCropBox: orig, pdfRotation: 0)
        #expect(abs(r0.minX - 161.2) < 1e-6)
        #expect(abs(r0.minY - 279.2) < 1e-6)
        #expect(abs(r0.width - 459.0) < 1e-6)
        #expect(abs(r0.height - 649.44) < 1e-6)
    }
}
