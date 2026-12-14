import AppKit
import CoreImage
import FolioCore

/// Section 2.4 & 4.6 Core Image theme filter factory and color utilities.
public final class ThemeRenderer: @unchecked Sendable {
    public static let shared = ThemeRenderer()

    private let lock = NSLock()
    private var cachedDarkInvertCubeData: Data?
    private var cachedMetalKernel: CIColorKernel?
    private var attemptedMetalLoad = false

    private init() {}

    public func nsBackgroundColor(for theme: EffectiveTheme) -> NSColor {
        let rgb = ThemeMath.uiBackground(for: theme)
        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1.0)
    }

    public func nsPlaceholderPageColor(for theme: EffectiveTheme, darkPageMode: DarkPageMode) -> NSColor {
        let rgb = ThemeMath.pagePlaceholderColor(for: theme, darkPageMode: darkPageMode)
        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1.0)
    }

    /// Returns the Core Image contentFilters array to apply to `PDFView.documentView` (Section 4.6).
    public func contentFilters(for theme: EffectiveTheme, darkPageMode: DarkPageMode) -> [CIFilter] {
        switch theme {
        case .light:
            return []
        case .sepia:
            return [makeSepiaFilter()].compactMap { $0 }
        case .dark:
            switch darkPageMode {
            case .invert:
                return [makeDarkInvertFilter()].compactMap { $0 }
            case .dim:
                return [makeDarkDimFilter()].compactMap { $0 }
            case .off:
                return []
            }
        }
    }

    /// Section 4.6: Sepia CIColorMatrix multiplying by #F4ECD8 (0.957, 0.925, 0.847).
    private func makeSepiaFilter() -> CIFilter? {
        guard let filter = CIFilter(name: "CIColorMatrix") else { return nil }
        filter.setDefaults()
        filter.setValue(CIVector(x: 0xF4 / 255.0, y: 0, z: 0, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: 0, y: 0xEC / 255.0, z: 0, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0xD8 / 255.0, w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        return filter
    }

    /// Section 4.6: Dark `dim` CIColorMatrix multiplying by (0.62, 0.589, 0.527).
    private func makeDarkDimFilter() -> CIFilter? {
        guard let filter = CIFilter(name: "CIColorMatrix") else { return nil }
        filter.setDefaults()
        filter.setValue(CIVector(x: 0.62, y: 0, z: 0, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: 0, y: 0.62 * 0.95, z: 0, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0.62 * 0.85, w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        return filter
    }

    /// Section 4.6 + DEC-002: Uses compiled Metal CIColorKernel if bundled, otherwise 64³ GPU `CIColorCubeWithColorSpace`.
    private func makeDarkInvertFilter() -> CIFilter? {
        if let kernel = loadCompiledMetalKernelIfAvailable() {
            return MetalInvertLightnessFilter(kernel: kernel)
        }

        let dim = 64
        let cubeData: Data
        lock.lock()
        if let cached = cachedDarkInvertCubeData {
            cubeData = cached
        } else {
            let built = ThemeMath.makeDarkInvertColorCubeData(dimension: dim)
            cachedDarkInvertCubeData = built
            cubeData = built
        }
        lock.unlock()

        guard let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        filter.setValue(dim, forKey: "inputCubeDimension")
        filter.setValue(cubeData, forKey: "inputCubeData")
        filter.setValue(CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), forKey: "inputColorSpace")
        return filter
    }

    private func loadCompiledMetalKernelIfAvailable() -> CIColorKernel? {
        lock.lock()
        defer { lock.unlock() }
        if attemptedMetalLoad {
            return cachedMetalKernel
        }
        attemptedMetalLoad = true
        if let url = Bundle.main.url(forResource: "FolioInvert", withExtension: "ci.metallib"),
           let data = try? Data(contentsOf: url),
           let kernel = try? CIColorKernel(functionName: "folioInvertLightness", fromMetalLibraryData: data) {
            cachedMetalKernel = kernel
        }
        return cachedMetalKernel
    }

    /// Pre-inverts a highlight color when dark `invert` contentFilter is active so it renders close to original hue (Section 4.6).
    public func highlightDrawColor(
        for color: HighlightColor,
        theme: EffectiveTheme,
        darkPageMode: DarkPageMode
    ) -> (color: NSColor, blendMode: CGBlendMode) {
        let base = color.rgb
        if theme == .dark {
            let rgb: FolioCore.RGBColor
            if darkPageMode == .invert {
                rgb = ThemeMath.invertLightnessRaw(FolioCore.RGBColor(r: base.r, g: base.g, b: base.b))
            } else {
                rgb = FolioCore.RGBColor(r: base.r, g: base.g, b: base.b)
            }
            return (
                NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: HighlightColor.darkAlpha),
                .normal
            )
        } else {
            return (
                NSColor(srgbRed: base.r, green: base.g, blue: base.b, alpha: HighlightColor.lightAlpha),
                .multiply
            )
        }
    }
}

private final class MetalInvertLightnessFilter: CIFilter {
    private let kernel: CIColorKernel
    @objc dynamic var inputImage: CIImage?

    init(kernel: CIColorKernel) {
        self.kernel = kernel
        super.init()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override var outputImage: CIImage? {
        guard let input = inputImage else { return nil }
        return kernel.apply(
            extent: input.extent,
            arguments: [input, Float(ThemeMath.darkLo), Float(ThemeMath.darkHi)]
        )
    }
}
