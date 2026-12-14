import Foundation

public struct RGBColor: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(u8R: UInt8, g: UInt8, b: UInt8) {
        self.r = Double(u8R) / 255.0
        self.g = Double(g) / 255.0
        self.b = Double(b) / 255.0
    }

    public var u8: (r: UInt8, g: UInt8, b: UInt8) {
        (
            UInt8(min(max((r * 255.0).rounded(), 0), 255)),
            UInt8(min(max((g * 255.0).rounded(), 0), 255)),
            UInt8(min(max((b * 255.0).rounded(), 0), 255))
        )
    }
}

/// Exact Section 2.4 theme color math.
public enum ThemeMath {
    // UI background colors outside the page (Section 2.4)
    public static let lightBackground = RGBColor(u8R: 0xE9, g: 0xE9, b: 0xEB) // #E9E9EB
    public static let sepiaBackground = RGBColor(u8R: 0xE6, g: 0xDC, b: 0xC6) // #E6DCC6
    public static let darkBackground  = RGBColor(u8R: 0x1C, g: 0x1C, b: 0x1E) // #1C1C1E

    // Sepia tint #F4ECD8
    public static let sepiaTint = RGBColor(u8R: 0xF4, g: 0xEC, b: 0xD8)

    // Dark invert mapping bounds
    public static let darkLo: Double = Double(0x1E) / 255.0 // 30 / 255
    public static let darkHi: Double = Double(0xD8) / 255.0 // 216 / 255

    // Dark dim factor and warm tint
    public static let dimFactor: Double = 0.62
    public static let dimWarmTint = RGBColor(r: 1.0, g: 0.95, b: 0.85)

    /// Sepia multiply: out = in * tint / 255
    public static func applySepia(_ c: RGBColor) -> RGBColor {
        RGBColor(
            r: min(max(c.r * sepiaTint.r, 0), 1),
            g: min(max(c.g * sepiaTint.g, 0), 1),
            b: min(max(c.b * sepiaTint.b, 0), 1)
        )
    }

    /// Raw hue-preserving lightness inversion (HSL L -> 1 - L, pure involution).
    /// k = 1 - (max(r,g,b) + min(r,g,b)); c' = clamp(c + k, 0, 1)
    public static func invertLightnessRaw(_ c: RGBColor) -> RGBColor {
        let mx = max(c.r, max(c.g, c.b))
        let mn = min(c.r, min(c.g, c.b))
        let k = 1.0 - (mx + mn)
        return RGBColor(
            r: min(max(c.r + k, 0.0), 1.0),
            g: min(max(c.g + k, 0.0), 1.0),
            b: min(max(c.b + k, 0.0), 1.0)
        )
    }

    /// Full dark `invert` formula from Section 2.4:
    /// c'' = lo + invertLightnessRaw(c) * (hi - lo), lo = 0x1E/255, hi = 0xD8/255
    public static func applyDarkInvert(_ c: RGBColor, lo: Double = darkLo, hi: Double = darkHi) -> RGBColor {
        let inv = invertLightnessRaw(c)
        let span = hi - lo
        return RGBColor(
            r: lo + inv.r * span,
            g: lo + inv.g * span,
            b: lo + inv.b * span
        )
    }

    /// Dark `dim` formula from Section 2.4:
    /// out = in * 0.62 * (1.0, 0.95, 0.85)
    public static func applyDarkDim(_ c: RGBColor) -> RGBColor {
        RGBColor(
            r: min(max(c.r * dimFactor * dimWarmTint.r, 0), 1),
            g: min(max(c.g * dimFactor * dimWarmTint.g, 0), 1),
            b: min(max(c.b * dimFactor * dimWarmTint.b, 0), 1)
        )
    }

    /// Section 4.6 P1 ("Keep images in original colors in dark mode" for text PDFs):
    /// Computes the exact pre-inverted pixel color `p` such that applying the dark `invert`
    /// filter (`lo + invertLightnessRaw(p) * (hi - lo)`) produces `applyDarkDim(c)` clamped to `[lo, hi]`.
    public static func preInvertForDarkImagePreservation(
        _ c: RGBColor,
        lo: Double = darkLo,
        hi: Double = darkHi
    ) -> RGBColor {
        let target = applyDarkDim(c)
        let span = max(hi - lo, 1e-6)
        let u = RGBColor(
            r: min(max((target.r - lo) / span, 0.0), 1.0),
            g: min(max((target.g - lo) / span, 0.0), 1.0),
            b: min(max((target.b - lo) / span, 0.0), 1.0)
        )
        return invertLightnessRaw(u)
    }

    /// Applies Section 2.4 theme pixel transform in-place to an RGBA8 premultiplied (or opaque) buffer.
    public static func transformRGBA8Buffer(
        _ bytes: inout [UInt8],
        theme: EffectiveTheme,
        darkPageMode: DarkPageMode
    ) {
        if theme == .light || (theme == .dark && darkPageMode == .off) {
            return
        }
        let count = bytes.count
        var i = 0
        while i + 3 < count {
            let a = bytes[i + 3]
            if a == 0 { i += 4; continue }
            let af = Double(a) / 255.0
            let r = (a == 255) ? Double(bytes[i]) / 255.0 : min(Double(bytes[i]) / Double(a), 1.0)
            let g = (a == 255) ? Double(bytes[i + 1]) / 255.0 : min(Double(bytes[i + 1]) / Double(a), 1.0)
            let b = (a == 255) ? Double(bytes[i + 2]) / 255.0 : min(Double(bytes[i + 2]) / Double(a), 1.0)
            let out = transformPixel(RGBColor(r: r, g: g, b: b), theme: theme, darkPageMode: darkPageMode)
            bytes[i]     = UInt8(min(max((out.r * af * 255.0).rounded(), 0), 255))
            bytes[i + 1] = UInt8(min(max((out.g * af * 255.0).rounded(), 0), 255))
            bytes[i + 2] = UInt8(min(max((out.b * af * 255.0).rounded(), 0), 255))
            i += 4
        }
    }

    /// Applies `preInvertForDarkImagePreservation` in-place to an RGBA8 premultiplied buffer.
    public static func preInvertRGBA8ForDarkImagePreservation(_ bytes: inout [UInt8]) {
        let count = bytes.count
        var i = 0
        while i + 3 < count {
            let a = bytes[i + 3]
            if a == 0 { i += 4; continue }
            let af = Double(a) / 255.0
            let r = (a == 255) ? Double(bytes[i]) / 255.0 : min(Double(bytes[i]) / Double(a), 1.0)
            let g = (a == 255) ? Double(bytes[i + 1]) / 255.0 : min(Double(bytes[i + 1]) / Double(a), 1.0)
            let b = (a == 255) ? Double(bytes[i + 2]) / 255.0 : min(Double(bytes[i + 2]) / Double(a), 1.0)
            let out = preInvertForDarkImagePreservation(RGBColor(r: r, g: g, b: b))
            bytes[i]     = UInt8(min(max((out.r * af * 255.0).rounded(), 0), 255))
            bytes[i + 1] = UInt8(min(max((out.g * af * 255.0).rounded(), 0), 255))
            bytes[i + 2] = UInt8(min(max((out.b * af * 255.0).rounded(), 0), 255))
            i += 4
        }
    }

    public static func transformPixel(_ c: RGBColor, theme: EffectiveTheme, darkPageMode: DarkPageMode) -> RGBColor {
        switch theme {
        case .light:
            return c
        case .sepia:
            return applySepia(c)
        case .dark:
            switch darkPageMode {
            case .invert: return applyDarkInvert(c)
            case .dim:    return applyDarkDim(c)
            case .off:    return c
            }
        }
    }

    public static func uiBackground(for theme: EffectiveTheme) -> RGBColor {
        switch theme {
        case .light: return lightBackground
        case .sepia: return sepiaBackground
        case .dark:  return darkBackground
        }
    }

    /// Placeholder page color before a page finishes rendering (Section 2.4: `lo` in dark mode, never white flash).
    public static func pagePlaceholderColor(for theme: EffectiveTheme, darkPageMode: DarkPageMode) -> RGBColor {
        switch theme {
        case .light:
            return RGBColor(r: 1, g: 1, b: 1)
        case .sepia:
            return sepiaTint
        case .dark:
            switch darkPageMode {
            case .invert: return RGBColor(r: darkLo, g: darkLo, b: darkLo)
            case .dim:    return applyDarkDim(RGBColor(r: 1, g: 1, b: 1))
            case .off:    return RGBColor(r: 1, g: 1, b: 1)
            }
        }
    }

    /// Generates an RGBA Float32 3D LUT buffer for Core Image's `CIColorCubeWithColorSpace`.
    /// Core Image expects R varying fastest, then G, then B.
    public static func makeDarkInvertColorCubeData(dimension: Int = 64, lo: Double = darkLo, hi: Double = darkHi) -> Data {
        var cube = [Float](repeating: 0, count: dimension * dimension * dimension * 4)
        let denom = Double(dimension - 1)
        var idx = 0
        for b in 0..<dimension {
            let bf = Double(b) / denom
            for g in 0..<dimension {
                let gf = Double(g) / denom
                for r in 0..<dimension {
                    let rf = Double(r) / denom
                    let out = applyDarkInvert(RGBColor(r: rf, g: gf, b: bf), lo: lo, hi: hi)
                    cube[idx]     = Float(out.r)
                    cube[idx + 1] = Float(out.g)
                    cube[idx + 2] = Float(out.b)
                    cube[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
