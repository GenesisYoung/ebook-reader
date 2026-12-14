import AppKit
import CoreGraphics
import Foundation

/// Section 2.2 step 7: Background cover thumbnail generation.
/// Renders page 1 at width = 400 px (pixels, not points), PNG, saved to `caches/Folio/covers/<book_id>.png`.
/// If page 1 is almost entirely white (non-white pixels < 0.5%), uses page 2 instead.
public enum CoverGenerator {
    public static let targetWidthPx = 400
    public static let minNonWhiteRatio = 0.005 // 0.5%

    public static func coversDirectory() throws -> URL {
        let caches = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = caches.appendingPathComponent("Folio/covers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func coverURL(for bookId: String) -> URL? {
        try? coversDirectory().appendingPathComponent("\(bookId).png", isDirectory: false)
    }

    public static func loadCachedCover(bookId: String) -> NSImage? {
        guard let url = coverURL(for: bookId),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }

    @discardableResult
    public static func generateCover(for pdfURL: URL, bookId: String, password: String? = nil) async -> URL? {
        await Task.detached(priority: .background) {
            generateCoverSync(for: pdfURL, bookId: bookId, password: password)
        }.value
    }

    @discardableResult
    public static func generateCoverSync(for pdfURL: URL, bookId: String, password: String? = nil) -> URL? {
        guard let destURL = coverURL(for: bookId) else { return nil }
        if FileManager.default.fileExists(atPath: destURL.path) {
            return destURL
        }
        guard let cgDoc = CGPDFDocument(pdfURL as CFURL) else { return nil }
        if cgDoc.isEncrypted, let password {
            _ = cgDoc.unlockWithPassword(password)
        }
        guard !cgDoc.isEncrypted || cgDoc.isUnlocked, cgDoc.numberOfPages > 0 else { return nil }

        guard let page1 = cgDoc.page(at: 1),
              let rendered1 = renderPageRGBA(page: page1, widthPx: targetWidthPx) else {
            return nil
        }

        var chosen = rendered1
        if nonWhitePixelRatio(rgba: rendered1.bytes, pixelCount: rendered1.width * rendered1.height) < minNonWhiteRatio,
           cgDoc.numberOfPages >= 2,
           let page2 = cgDoc.page(at: 2),
           let rendered2 = renderPageRGBA(page: page2, widthPx: targetWidthPx) {
            chosen = rendered2
        }

        guard writePNG(cgImage: chosen.image, to: destURL) else { return nil }
        return destURL
    }

    private struct RenderedCover {
        let image: CGImage
        let bytes: [UInt8]
        let width: Int
        let height: Int
    }

    private static func renderPageRGBA(page: CGPDFPage, widthPx: Int) -> RenderedCover? {
        let cropBox = page.getBoxRect(.cropBox)
        let rot = ((Int(page.rotationAngle) % 360) + 360) % 360
        let displayW = (rot == 90 || rot == 270) ? cropBox.height : cropBox.width
        let displayH = (rot == 90 || rot == 270) ? cropBox.width : cropBox.height
        guard displayW > 0, displayH > 0 else { return nil }

        let scale = CGFloat(widthPx) / displayW
        let heightPx = max(1, Int((displayH * scale).rounded()))
        let bytesPerRow = widthPx * 4
        var bytes = [UInt8](repeating: 255, count: bytesPerRow * heightPx)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        let cgImage: CGImage? = bytes.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: widthPx,
                    height: heightPx,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
            if scale <= 1.0 {
                ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: widthPx, height: heightPx), rotate: 0, preserveAspectRatio: true))
            } else {
                ctx.scaleBy(x: CGFloat(widthPx) / displayW, y: CGFloat(heightPx) / displayH)
                ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: displayW, height: displayH), rotate: 0, preserveAspectRatio: true))
            }
            ctx.interpolationQuality = .high
            ctx.drawPDFPage(page)
            return ctx.makeImage()
        }

        guard let image = cgImage else { return nil }
        return RenderedCover(image: image, bytes: bytes, width: widthPx, height: heightPx)
    }

    private static func nonWhitePixelRatio(rgba: [UInt8], pixelCount: Int) -> Double {
        guard pixelCount > 0 else { return 0 }
        var nonWhite = 0
        var i = 0
        let count = rgba.count
        while i + 3 < count {
            if rgba[i] < 245 || rgba[i + 1] < 245 || rgba[i + 2] < 245 {
                nonWhite += 1
            }
            i += 4
        }
        return Double(nonWhite) / Double(pixelCount)
    }

    private static func writePNG(cgImage: CGImage, to url: URL) -> Bool {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try pngData.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public static func clearCoverCache() {
        if let dir = try? coversDirectory() {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
