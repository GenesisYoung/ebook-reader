import Testing
@testable import FolioCore

@Suite("Theme Pixel Math (Section 2.4)")
struct ThemeMathTests {
    @Test("Dark lightness inversion maps white to 0x1E and black to 0xD8")
    func testDarkInvertEndpoints() {
        let whiteOut = ThemeMath.applyDarkInvert(RGBColor(r: 1, g: 1, b: 1))
        #expect(whiteOut.u8 == (0x1E, 0x1E, 0x1E))

        let blackOut = ThemeMath.applyDarkInvert(RGBColor(r: 0, g: 0, b: 0))
        #expect(blackOut.u8 == (0xD8, 0xD8, 0xD8))
    }

    @Test("Dark lightness inversion preserves hue (red stays red, not cyan)")
    func testDarkInvertPreservesHue() {
        // Pure red (1, 0, 0): max=1, min=0 -> k=0 -> raw stays (1,0,0), mapped to [0x1E, 0xD8] -> (216, 30, 30)
        let pureRed = ThemeMath.applyDarkInvert(RGBColor(r: 1, g: 0, b: 0))
        #expect(pureRed.u8 == (0xD8, 0x1E, 0x1E))

        // Light pink (1.0, 0.7, 0.7): max=1.0, min=0.7 -> k = -0.7 -> raw (0.3, 0.0, 0.0) -> still reddish!
        let lightPink = ThemeMath.applyDarkInvert(RGBColor(r: 1.0, g: 0.7, b: 0.7))
        #expect(lightPink.r > lightPink.g && lightPink.r > lightPink.b)

        // Dark blue (0.05, 0.10, 0.30): max=0.30, min=0.05 -> k = 0.65 -> raw (0.70, 0.75, 0.95) -> still blueish!
        let darkBlue = ThemeMath.applyDarkInvert(RGBColor(r: 0.05, g: 0.10, b: 0.30))
        #expect(darkBlue.b > darkBlue.g && darkBlue.g > darkBlue.r)
    }

    @Test("Raw lightness inversion is an involution")
    func testInvolution() {
        let samples = [
            RGBColor(r: 0.0, g: 0.0, b: 0.0),
            RGBColor(r: 1.0, g: 1.0, b: 1.0),
            RGBColor(r: 0.85, g: 0.25, b: 0.15),
            RGBColor(r: 0.12, g: 0.64, b: 0.91),
            RGBColor(r: 0.50, g: 0.50, b: 0.50),
        ]
        for c in samples {
            let once = ThemeMath.invertLightnessRaw(c)
            let twice = ThemeMath.invertLightnessRaw(once)
            #expect(abs(twice.r - c.r) < 1e-12)
            #expect(abs(twice.g - c.g) < 1e-12)
            #expect(abs(twice.b - c.b) < 1e-12)
        }
    }

    @Test("Sepia multiply and dark dim formulas")
    func testSepiaAndDim() {
        let sepiaWhite = ThemeMath.applySepia(RGBColor(r: 1, g: 1, b: 1))
        #expect(sepiaWhite.u8 == (0xF4, 0xEC, 0xD8))

        let sepiaBlack = ThemeMath.applySepia(RGBColor(r: 0, g: 0, b: 0))
        #expect(sepiaBlack.u8 == (0, 0, 0))

        let dimWhite = ThemeMath.applyDarkDim(RGBColor(r: 1, g: 1, b: 1))
        #expect(abs(dimWhite.r - 0.62) < 1e-9)
        #expect(abs(dimWhite.g - 0.62 * 0.95) < 1e-9)
        #expect(abs(dimWhite.b - 0.62 * 0.85) < 1e-9)
    }

    @Test("Color cube LUT matches exact dark invert formula at grid nodes")
    func testColorCubeLUT() {
        let dim = 16
        let data = ThemeMath.makeDarkInvertColorCubeData(dimension: dim)
        #expect(data.count == dim * dim * dim * 4 * MemoryLayout<Float>.size)

        data.withUnsafeBytes { raw in
            let floats = raw.bindMemory(to: Float.self)
            // First entry (0,0,0) = black -> (0xD8/255)
            #expect(abs(Double(floats[0]) - ThemeMath.darkHi) < 1e-5)
            // Last entry (1,1,1) = white -> (0x1E/255)
            let last = (dim * dim * dim - 1) * 4
            #expect(abs(Double(floats[last]) - ThemeMath.darkLo) < 1e-5)
            #expect(floats[last + 3] == 1.0)
        }
    }

    @Test("Dark image preservation pre-inversion cancels out under dark invert filter to yield dimmed original color")
    func testDarkImagePreservationRoundTrip() {
        let samples = [
            RGBColor(r: 0.9, g: 0.3, b: 0.25),
            RGBColor(r: 0.3, g: 0.7, b: 0.9),
            RGBColor(r: 0.8, g: 0.8, b: 0.8),
            RGBColor(r: 0.4, g: 0.6, b: 0.35),
        ]
        for orig in samples {
            let pre = ThemeMath.preInvertForDarkImagePreservation(orig)
            let final = ThemeMath.applyDarkInvert(pre)
            let expectedDim = ThemeMath.applyDarkDim(orig)
            let clampedExp = RGBColor(
                r: min(max(expectedDim.r, ThemeMath.darkLo), ThemeMath.darkHi),
                g: min(max(expectedDim.g, ThemeMath.darkLo), ThemeMath.darkHi),
                b: min(max(expectedDim.b, ThemeMath.darkLo), ThemeMath.darkHi)
            )
            #expect(abs(final.r - clampedExp.r) < 1e-9)
            #expect(abs(final.g - clampedExp.g) < 1e-9)
            #expect(abs(final.b - clampedExp.b) < 1e-9)
        }
    }

    @Test("RGBA8 buffer theme transform matches per-pixel ThemeMath")
    func testRGBA8BufferTransform() {
        var bytes: [UInt8] = [255, 255, 255, 255, 0, 0, 0, 255]
        ThemeMath.transformRGBA8Buffer(&bytes, theme: .dark, darkPageMode: .invert)
        #expect(bytes[0] == 0x1E && bytes[1] == 0x1E && bytes[2] == 0x1E && bytes[3] == 255)
        #expect(bytes[4] == 0xD8 && bytes[5] == 0xD8 && bytes[6] == 0xD8 && bytes[7] == 255)
    }
}
