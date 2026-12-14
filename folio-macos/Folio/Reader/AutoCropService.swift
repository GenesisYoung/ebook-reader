import CoreGraphics
import FolioCore
import Foundation

/// Section 2.3.3 & 4.5: Background auto-crop analysis using a dedicated `CGPDFDocument`.
public enum AutoCropService {
    /// Analyzes up to 40 sampled pages off the main thread and returns shared odd/even crop boxes.
    /// - For text PDFs (`isScanned == false`): finds tight non-white content bounds per page with ~2% padding
    ///   and takes the union across odd pages and across even pages separately so nothing clips and pages don't jump.
    /// - For scanned PDFs (`isScanned == true`): uses Section 2.3.3 Otsu + black-border stripping + 10th percentile outward.
    public static func analyzeBook(url: URL, password: String? = nil, isScanned: Bool = false) async -> AutoCrop.BookCropResult? {
        await Task.detached(priority: .userInitiated) {
            analyzeBookSync(url: url, password: password, isScanned: isScanned)
        }.value
    }

    public static func analyzeBookSync(url: URL, password: String? = nil, isScanned: Bool = false) -> AutoCrop.BookCropResult? {
        guard let cgDoc = CGPDFDocument(url as CFURL) else { return nil }
        if cgDoc.isEncrypted, let password {
            _ = cgDoc.unlockWithPassword(password)
        }
        guard !cgDoc.isEncrypted || cgDoc.isUnlocked else { return nil }

        let pageCount = cgDoc.numberOfPages
        guard pageCount > 0 else { return nil }

        let sampleIndices = AutoCrop.samplePageIndices(pageCount: pageCount)
        var samples: [AutoCrop.PageSample] = []
        samples.reserveCapacity(sampleIndices.count)

        for idx in sampleIndices {
            if Task.isCancelled { return nil }
            guard let page = cgDoc.page(at: idx + 1) else { continue }
            guard let (gray, w, h) = renderPageGrayscale512(page: page) else { continue }
            let box: CropRect? = isScanned
                ? AutoCrop.contentBox(gray: gray, width: w, height: h)
                : AutoCrop.textContentBox(gray: gray, width: w, height: h)
            if let box {
                samples.append(AutoCrop.PageSample(pageIndex: idx, box: box))
            }
        }

        let strategy: AutoCrop.AggregationStrategy = isScanned ? .outward10thPercentile : .union
        let result = AutoCrop.bookBoxes(samples: samples, strategy: strategy)
        if result.cropOdd == nil && result.cropEven == nil {
            return nil
        }
        return result
    }

    /// Renders a single CGPDFPage at 512 px long side, 8-bit grayscale, white background,
    /// respecting the page's `/Rotate` so pixels are in Section 3.5 display orientation.
    public static func renderPageGrayscale512(page: CGPDFPage) -> (gray: [UInt8], width: Int, height: Int)? {
        let cropBox = page.getBoxRect(.cropBox)
        let rot = ((Int(page.rotationAngle) % 360) + 360) % 360
        let displayW = (rot == 90 || rot == 270) ? cropBox.height : cropBox.width
        let displayH = (rot == 90 || rot == 270) ? cropBox.width : cropBox.height
        guard displayW > 0, displayH > 0 else { return nil }

        let longSide = max(displayW, displayH)
        let scale = CGFloat(AutoCrop.targetLongSidePx) / longSide
        let pixelW = max(8, Int((displayW * scale).rounded()))
        let pixelH = max(8, Int((displayH * scale).rounded()))

        var buffer = [UInt8](repeating: 255, count: pixelW * pixelH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok = buffer.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress,
                  let ctx = CGContext(
                    data: baseAddress,
                    width: pixelW,
                    height: pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: pixelW,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }

            // White background
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))

            // Section 4.5 note: getDrawingTransform never scales up beyond 1:1,
            // so compute scale transform explicitly when scaling up.
            if scale <= 1.0 {
                let targetRect = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
                ctx.concatenate(page.getDrawingTransform(.cropBox, rect: targetRect, rotate: 0, preserveAspectRatio: true))
            } else {
                // Scale context up first, then draw into display-point rect at 1:1
                ctx.scaleBy(x: CGFloat(pixelW) / displayW, y: CGFloat(pixelH) / displayH)
                let ptRect = CGRect(x: 0, y: 0, width: displayW, height: displayH)
                ctx.concatenate(page.getDrawingTransform(.cropBox, rect: ptRect, rotate: 0, preserveAspectRatio: true))
            }

            ctx.interpolationQuality = .medium
            ctx.drawPDFPage(page)
            return true
        }

        return ok ? (buffer, pixelW, pixelH) : nil
    }
}
