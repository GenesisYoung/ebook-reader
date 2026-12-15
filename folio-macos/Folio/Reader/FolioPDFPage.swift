import AppKit
import CoreGraphics
import FolioCore
import ObjectiveC
import PDFKit

/// Custom PDFDocumentDelegate so PDFKit instantiates `FolioPDFPage` for every page (Section 4.3).
public final class FolioPDFDocumentDelegate: NSObject, PDFDocumentDelegate {
    public weak var annotationProvider: FolioPageAnnotationProvider?

    public func classForPage() -> AnyClass {
        FolioPDFPage.self
    }
}

public protocol FolioPageAnnotationProvider: AnyObject {
    func highlights(forPageIndex pageIndex: Int) -> [Highlight]
    func noteForHighlight(id: String) -> Note?
    func isBookmarked(pageIndex: Int) -> Bool
    func currentEffectiveTheme() -> EffectiveTheme
    func currentDarkPageMode() -> DarkPageMode
    func shouldPreserveDarkModeImages() -> Bool
    func shouldUseHighContrastOutlines() -> Bool
}

private final class FolioPDFPageState: NSObject {
    var originalCropBox: CGRect?
    var originalPDFRotation: Int?
    weak var annotationProvider: FolioPageAnnotationProvider?
    var pageIndexHint: Int = -1
    var cachedImageRects: [CGRect]?
}

private var folioPDFPageStateKey: UInt8 = 0

/// Section 4.3 & 4.6: PDFPage subclass supporting in-memory CropBox overrides, dark-mode image
/// color preservation (text PDFs), custom highlight drawing (with high-contrast outlines),
/// margin note icons, top-right bookmark badges, and graceful failed-page placeholder.
///
/// NOTE: Deliberately has ZERO Swift stored properties so Swift inherits all of PDFKit's private
/// Objective-C page initializers cleanly; per-page state is held via an associated object (DEC-008).
public final class FolioPDFPage: PDFPage {
    private var state: FolioPDFPageState {
        if let existing = objc_getAssociatedObject(self, &folioPDFPageStateKey) as? FolioPDFPageState {
            return existing
        }
        let created = FolioPDFPageState()
        objc_setAssociatedObject(self, &folioPDFPageStateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    public var originalCropBox: CGRect? {
        state.originalCropBox
    }

    public var originalPDFRotation: Int? {
        state.originalPDFRotation
    }

    public var annotationProvider: FolioPageAnnotationProvider? {
        get { state.annotationProvider }
        set { state.annotationProvider = newValue }
    }

    public var pageIndexHint: Int {
        get { state.pageIndexHint }
        set { state.pageIndexHint = newValue }
    }

    public func ensureOriginalGeometryCaptured() {
        let s = state
        if s.originalCropBox == nil {
            let crop = super.bounds(for: .cropBox)
            s.originalCropBox = crop.isEmpty ? super.bounds(for: .mediaBox) : crop
            s.originalPDFRotation = rotation
        }
    }

    /// Cached image bounding rectangles in PDF user space (Section 4.6).
    public func cachedImageRects() -> [CGRect] {
        let s = state
        if let cached = s.cachedImageRects {
            return cached
        }
        guard let cgPage = pageRef else {
            s.cachedImageRects = []
            return []
        }
        let rects = ScannedDetector.extractImageRects(from: cgPage)
            .filter { !$0.isNull && $0.width >= 8 && $0.height >= 8 }
        s.cachedImageRects = rects
        return rects
    }

    /// Applies a normalized display-space `CropRect` (Section 3.5) in memory only, or restores original CropBox if nil.
    public func applyNormalizedCrop(_ cropRect: CropRect?) {
        ensureOriginalGeometryCaptured()
        guard let origBox = state.originalCropBox, let origRot = state.originalPDFRotation else { return }
        if let cropRect {
            let pdfRect = cropRect.toPDFCropBox(originalCropBox: origBox, pdfRotation: origRot)
            setBounds(pdfRect, for: .cropBox)
        } else {
            setBounds(origBox, for: .cropBox)
        }
    }

    /// Applies an in-app rotation delta (0, 90, 180, 270) on top of the PDF's own `/Rotate`.
    public func applyInAppRotation(_ extraDegrees: Int) {
        ensureOriginalGeometryCaptured()
        let base = state.originalPDFRotation ?? 0
        rotation = (base + extraDegrees) % 360
    }

    /// Computes the PDF-space rect of the margin note icon for a highlight (used for both drawing and hover hit-testing).
    public func noteIconRect(for highlight: Highlight, box: PDFDisplayBox = .cropBox) -> CGRect? {
        guard let firstQuad = highlight.quads.first else { return nil }
        let pageRect = bounds(for: box)
        let iconSize: CGFloat = 12.0
        let x = min(pageRect.maxX - iconSize - 6.0, max(pageRect.minX + 6.0, CGFloat(firstQuad.boundingRect.maxX) + 8.0))
        let y = min(pageRect.maxY - iconSize - 4.0, max(pageRect.minY + 4.0, CGFloat(firstQuad.boundingRect.midY) - iconSize / 2.0))
        return CGRect(x: x, y: y, width: iconSize, height: iconSize)
    }

    public override func draw(with box: PDFDisplayBox, to context: CGContext) {
        // Section 2.13: Graceful fallback if a page has no valid underlying CGPDFPage
        guard pageRef != nil else {
            Self.drawRenderFailurePlaceholder(in: context, rect: bounds(for: box))
            return
        }

        super.draw(with: box, to: context)

        guard let provider = state.annotationProvider else { return }
        let idx: Int
        if state.pageIndexHint >= 0 {
            idx = state.pageIndexHint
        } else if let doc = document {
            idx = doc.index(for: self)
        } else {
            return
        }

        let theme = provider.currentEffectiveTheme()
        let darkMode = provider.currentDarkPageMode()

        // PDFKit passes `context` in display-box coordinates (origin at `(cropBox.minX, cropBox.minY)`
        // and already rotated by `page.rotation`), and restores GState after `super.draw(with:to:)`.
        // Concatenate `self.transform(for: box)` before drawing anything in unrotated PDF user space
        // so crop boxes with non-zero origin and all four rotations map identically to PDF text & annotations.
        let pageHighlights = provider.highlights(forPageIndex: idx)
        let highContrast = provider.shouldUseHighContrastOutlines()
        let needsDarkImages = (theme == .dark && darkMode == .invert && provider.shouldPreserveDarkModeImages())
        let hasNotedHighlights = pageHighlights.contains { hl in
            guard let note = provider.noteForHighlight(id: hl.id) else { return false }
            return !note.body.isEmpty
        }

        if needsDarkImages || (highContrast && !pageHighlights.isEmpty) || hasNotedHighlights {
            context.saveGState()
            context.concatenate(self.transform(for: box))

            // 0. Section 2.4 & 4.6 P1: Keep images in original colors (dimmed) in dark invert mode for text PDFs
            if needsDarkImages {
                drawPreInvertedImageRegions(in: context, box: box)
            }

            // 1. Highlights themselves are rendered natively by PDFKit via `PDFAnnotation(.highlight)`
            //    (HighlightAnnotationFactory). Here we only paint optional High-Contrast 1 px outlines
            //    and margin note indicator icons in the exact same PDF user space.
            if !pageHighlights.isEmpty {
                for hl in pageHighlights {
                    if highContrast {
                        let style = ThemeRenderer.shared.highlightDrawColor(
                            for: hl.color,
                            theme: theme,
                            darkPageMode: darkMode
                        )
                        context.saveGState()
                        context.setBlendMode(.normal)
                        context.setStrokeColor(style.color.withAlphaComponent(0.95).cgColor)
                        context.setLineWidth(1.0)
                        for quad in hl.quads {
                            let pts = quad.polygonPoints
                            guard pts.count == 4 else { continue }
                            context.beginPath()
                            context.move(to: pts[0])
                            context.addLine(to: pts[1])
                            context.addLine(to: pts[2])
                            context.addLine(to: pts[3])
                            context.closePath()
                            context.strokePath()
                        }
                        context.restoreGState()
                    }

                    // Draw margin note indicator icon if this highlight has an attached note (Section 2.7)
                    if let note = provider.noteForHighlight(id: hl.id),
                       !note.body.isEmpty,
                       let iconRect = noteIconRect(for: hl, box: box) {
                        drawNoteMarginIcon(in: context, rect: iconRect, color: hl.color, theme: theme, darkMode: darkMode)
                    }
                }
            }

            context.restoreGState()
        }

        // 2. Draw top-right bookmark ribbon badge in display-box coordinates (always visual top-right
        //    regardless of cropBox origin or rotation).
        if provider.isBookmarked(pageIndex: idx) {
            drawBookmarkBadge(in: context, box: box, theme: theme, darkMode: darkMode)
        }
    }

    /// Section 4.6: Pre-inverts raster image regions using the involution property of lightness inversion
    /// so that after `PDFView.documentView`'s dark `invert` Core Image filter runs, images appear in
    /// dimmed original colors while text and vector backgrounds stay dark-inverted.
    private func drawPreInvertedImageRegions(in context: CGContext, box: PDFDisplayBox) {
        guard let cgPage = pageRef else { return }
        let pageBox = bounds(for: box)
        let imageRects = cachedImageRects()
        guard !imageRects.isEmpty else { return }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        for rawRect in imageRects {
            let clipped = rawRect.intersection(pageBox)
            guard !clipped.isNull, clipped.width >= 8, clipped.height >= 8 else { continue }

            // Render image region offscreen at crisp resolution (capped at 1024px long side)
            let maxSide: CGFloat = 1024.0
            let baseScale: CGFloat = 2.0
            let scale = min(baseScale, maxSide / max(clipped.width, clipped.height))
            let pxW = max(8, Int((clipped.width * scale).rounded()))
            let pxH = max(8, Int((clipped.height * scale).rounded()))
            let bytesPerRow = pxW * 4
            var rgba = [UInt8](repeating: 255, count: bytesPerRow * pxH)

            let preInvertedImage: CGImage? = rgba.withUnsafeMutableBytes { ptr in
                guard let base = ptr.baseAddress,
                      let offCtx = CGContext(
                        data: base,
                        width: pxW,
                        height: pxH,
                        bitsPerComponent: 8,
                        bytesPerRow: bytesPerRow,
                        space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                      ) else { return nil }
                offCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                offCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                offCtx.scaleBy(x: CGFloat(pxW) / clipped.width, y: CGFloat(pxH) / clipped.height)
                offCtx.translateBy(x: -clipped.minX, y: -clipped.minY)
                offCtx.clip(to: clipped)
                offCtx.drawPDFPage(cgPage)
                return nil
            }
            _ = preInvertedImage

            // Pre-invert pixels so the GPU dark invert filter outputs dimmed original colors
            ThemeMath.preInvertRGBA8ForDarkImagePreservation(&rgba)

            let rendered: CGImage? = rgba.withUnsafeMutableBytes { ptr in
                guard let base = ptr.baseAddress,
                      let outCtx = CGContext(
                        data: base,
                        width: pxW,
                        height: pxH,
                        bitsPerComponent: 8,
                        bytesPerRow: bytesPerRow,
                        space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                      ) else { return nil }
                return outCtx.makeImage()
            }

            if let rendered {
                context.saveGState()
                context.setBlendMode(.normal)
                context.draw(rendered, in: clipped)
                context.restoreGState()
            }
        }
    }

    /// Section 2.13: Gray placeholder drawn if a single page fails to render.
    public static func drawRenderFailurePlaceholder(in context: CGContext, rect: CGRect) {
        let safeRect = rect.isEmpty ? CGRect(x: 0, y: 0, width: 612, height: 792) : rect
        context.saveGState()
        context.setFillColor(NSColor(white: 0.85, alpha: 1.0).cgColor)
        context.fill(safeRect)
        context.setStrokeColor(NSColor(white: 0.65, alpha: 1.0).cgColor)
        context.setLineWidth(1.0)
        context.stroke(safeRect.insetBy(dx: 1, dy: 1))

        let nsCtx = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let text = "This page failed to render" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: NSColor(white: 0.35, alpha: 1.0),
        ]
        let size = text.size(withAttributes: attrs)
        text.draw(
            at: NSPoint(x: safeRect.midX - size.width / 2, y: safeRect.midY - size.height / 2),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }

    private func drawNoteMarginIcon(
        in context: CGContext,
        rect: CGRect,
        color: HighlightColor,
        theme: EffectiveTheme,
        darkMode: DarkPageMode
    ) {
        context.saveGState()
        context.setBlendMode(.normal)
        let base = color.rgb
        let fillRGB: FolioCore.RGBColor
        if theme == .dark && darkMode == .invert {
            fillRGB = ThemeMath.invertLightnessRaw(FolioCore.RGBColor(r: base.r, g: base.g, b: base.b))
        } else {
            fillRGB = FolioCore.RGBColor(r: base.r, g: base.g, b: base.b)
        }
        let fillColor = CGColor(srgbRed: fillRGB.r, green: fillRGB.g, blue: fillRGB.b, alpha: 0.92)
        context.setFillColor(fillColor)
        let path = CGPath(roundedRect: rect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        context.addPath(path)
        context.fillPath()

        context.setStrokeColor(CGColor(gray: 0.0, alpha: 0.55))
        context.setLineWidth(1.0)
        for frac in [0.35, 0.65] as [CGFloat] {
            let ly = rect.minY + rect.height * frac
            context.move(to: CGPoint(x: rect.minX + 2.5, y: ly))
            context.addLine(to: CGPoint(x: rect.maxX - 2.5, y: ly))
        }
        context.strokePath()
        context.restoreGState()
    }

    private func drawBookmarkBadge(
        in context: CGContext,
        box: PDFDisplayBox,
        theme: EffectiveTheme,
        darkMode: DarkPageMode
    ) {
        // Context is in display-box coordinates: (0, 0) is visual bottom-left and (dispW, dispH)
        // is visual top-right for all cropBoxes and rotations (0/90/180/270).
        let rect = bounds(for: box)
        let rot = ((rotation % 360) + 360) % 360
        let dispW = (rot == 90 || rot == 270) ? rect.height : rect.width
        let dispH = (rot == 90 || rot == 270) ? rect.width : rect.height
        let ribbonW: CGFloat = 14
        let ribbonH: CGFloat = 24
        let inset: CGFloat = 18

        context.saveGState()
        let badgeColor: CGColor
        if theme == .dark && darkMode == .invert {
            let inv = ThemeMath.invertLightnessRaw(FolioCore.RGBColor(r: 0.90, g: 0.24, b: 0.22))
            badgeColor = CGColor(srgbRed: inv.r, green: inv.g, blue: inv.b, alpha: 0.92)
        } else {
            badgeColor = CGColor(srgbRed: 0.90, green: 0.24, blue: 0.22, alpha: 0.92)
        }
        context.setFillColor(badgeColor)

        context.translateBy(x: dispW - inset, y: dispH)
        context.beginPath()
        context.move(to: CGPoint(x: -ribbonW, y: 0))
        context.addLine(to: CGPoint(x: 0, y: 0))
        context.addLine(to: CGPoint(x: 0, y: -ribbonH))
        context.addLine(to: CGPoint(x: -ribbonW / 2.0, y: -ribbonH + 6))
        context.addLine(to: CGPoint(x: -ribbonW, y: -ribbonH))
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }
}
