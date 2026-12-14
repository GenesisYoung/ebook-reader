import AppKit
import CoreGraphics
import FolioCore
import Foundation

/// Section 2.10 & 4.3: Memory-budgeted LRU bitmap cache with DispatchSource memory pressure handling.
public final class ThumbnailCache: @unchecked Sendable {
    public static let shared = ThumbnailCache()

    public struct Stats: Sendable {
        public var limitBytes: Int
        public var estimatedBytes: Int
        public var entryCount: Int
    }

    private let cache = NSCache<NSString, CachedImage>()
    private let lock = NSLock()
    private var limitBytes: Int = 512 * 1024 * 1024
    private var keysInLRUOrder: [NSString] = []
    private var costByKey: [NSString: Int] = [:]
    private var totalBytes: Int = 0
    private var pressureSource: DispatchSourceMemoryPressure?

    private final class CachedImage: NSObject {
        let image: NSImage
        let cost: Int
        init(image: NSImage, cost: Int) {
            self.image = image
            self.cost = cost
        }
    }

    public init(limitMB: Int = 512) {
        let clampedMB = min(max(limitMB, 128), 2048)
        self.limitBytes = clampedMB * 1024 * 1024
        self.cache.totalCostLimit = self.limitBytes
        setupMemoryPressureMonitor()
    }

    private func setupMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            self?.shrinkToQuarter()
        }
        source.resume()
        self.pressureSource = source
    }

    public func updateLimit(megabytes: Int) {
        let clamped = min(max(megabytes, 128), 2048)
        let bytes = clamped * 1024 * 1024
        lock.lock()
        limitBytes = bytes
        cache.totalCostLimit = bytes
        evictIfNeededLocked(targetBytes: bytes)
        lock.unlock()
    }

    public func cacheKey(bookId: String, pageIndex: Int, widthPxBucket: Int, cropHash: Int, themeKey: String = "none") -> String {
        let bucket = max(64, ((widthPxBucket + 63) / 64) * 64)
        return "\(bookId)#\(pageIndex)#\(bucket)#\(cropHash)#\(themeKey)"
    }

    public func image(forKey key: String) -> NSImage? {
        let nsKey = key as NSString
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache.object(forKey: nsKey) else { return nil }
        if let idx = keysInLRUOrder.firstIndex(of: nsKey) {
            keysInLRUOrder.remove(at: idx)
            keysInLRUOrder.append(nsKey)
        }
        return entry.image
    }

    public func store(_ image: NSImage, forKey key: String, byteCost: Int) {
        let nsKey = key as NSString
        let safeCost = max(byteCost, 1)
        lock.lock()
        if let oldCost = costByKey[nsKey] {
            totalBytes -= oldCost
            if let idx = keysInLRUOrder.firstIndex(of: nsKey) {
                keysInLRUOrder.remove(at: idx)
            }
        }
        cache.setObject(CachedImage(image: image, cost: safeCost), forKey: nsKey, cost: safeCost)
        keysInLRUOrder.append(nsKey)
        costByKey[nsKey] = safeCost
        totalBytes += safeCost
        evictIfNeededLocked(targetBytes: limitBytes)
        lock.unlock()
    }

    /// Section 2.10 rule 9: Under memory pressure, shrink the cache to 25% of the cap.
    public func shrinkToQuarter() {
        lock.lock()
        let target = limitBytes / 4
        evictIfNeededLocked(targetBytes: target)
        lock.unlock()
    }

    public func clearAll() {
        lock.lock()
        cache.removeAllObjects()
        keysInLRUOrder.removeAll()
        costByKey.removeAll()
        totalBytes = 0
        lock.unlock()
    }

    public func stats() -> Stats {
        lock.lock()
        defer { lock.unlock() }
        return Stats(limitBytes: limitBytes, estimatedBytes: totalBytes, entryCount: keysInLRUOrder.count)
    }

    private func evictIfNeededLocked(targetBytes: Int) {
        while totalBytes > targetBytes, !keysInLRUOrder.isEmpty {
            let oldest = keysInLRUOrder.removeFirst()
            cache.removeObject(forKey: oldest)
            if let cost = costByKey.removeValue(forKey: oldest) {
                totalBytes -= cost
            }
        }
    }

    /// Renders a single PDF page thumbnail on a background queue with optional normalized CropRect
    /// and theme processing applied (Section 2.5 P1: thumbnails apply sepia/dark theme).
    public static func renderThumbnail(
        cgDoc: CGPDFDocument,
        pageIndex: Int,
        widthPt: CGFloat,
        scaleFactor: CGFloat,
        cropRect: CropRect?,
        theme: EffectiveTheme = .light,
        darkPageMode: DarkPageMode = .invert
    ) -> (image: NSImage, byteCost: Int)? {
        guard let page = cgDoc.page(at: pageIndex + 1) else {
            return makeRenderFailurePlaceholder(widthPt: widthPt, scaleFactor: scaleFactor)
        }
        let origCrop = page.getBoxRect(.cropBox)
        let pdfRot = Int(page.rotationAngle)
        let effectivePDFBox: CGRect
        if let cropRect {
            effectivePDFBox = cropRect.toPDFCropBox(originalCropBox: origCrop, pdfRotation: pdfRot)
        } else {
            effectivePDFBox = origCrop
        }

        let normRot = ((pdfRot % 360) + 360) % 360
        let dispW = (normRot == 90 || normRot == 270) ? effectivePDFBox.height : effectivePDFBox.width
        let dispH = (normRot == 90 || normRot == 270) ? effectivePDFBox.width : effectivePDFBox.height
        guard dispW > 0, dispH > 0 else {
            return makeRenderFailurePlaceholder(widthPt: widthPt, scaleFactor: scaleFactor)
        }

        let targetW = max(16, Int((widthPt * scaleFactor).rounded()))
        let targetH = max(16, Int((widthPt * (dispH / dispW) * scaleFactor).rounded()))
        let bytesPerRow = targetW * 4
        let byteCost = bytesPerRow * targetH
        var bytes = [UInt8](repeating: 255, count: byteCost)

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drew = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }

            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))

            let drawScale = CGFloat(targetW) / dispW
            ctx.saveGState()
            switch normRot {
            case 90:
                ctx.translateBy(x: 0, y: CGFloat(targetH))
                ctx.rotate(by: -.pi / 2)
                ctx.scaleBy(x: drawScale, y: drawScale)
                ctx.translateBy(x: -effectivePDFBox.minX, y: -effectivePDFBox.minY)
            case 180:
                ctx.translateBy(x: CGFloat(targetW), y: CGFloat(targetH))
                ctx.rotate(by: .pi)
                ctx.scaleBy(x: drawScale, y: drawScale)
                ctx.translateBy(x: -effectivePDFBox.minX, y: -effectivePDFBox.minY)
            case 270:
                ctx.translateBy(x: CGFloat(targetW), y: 0)
                ctx.rotate(by: .pi / 2)
                ctx.scaleBy(x: drawScale, y: drawScale)
                ctx.translateBy(x: -effectivePDFBox.minX, y: -effectivePDFBox.minY)
            default:
                ctx.scaleBy(x: drawScale, y: drawScale)
                ctx.translateBy(x: -effectivePDFBox.minX, y: -effectivePDFBox.minY)
            }
            ctx.clip(to: effectivePDFBox)
            ctx.interpolationQuality = .medium
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            return true
        }
        guard drew else { return makeRenderFailurePlaceholder(widthPt: widthPt, scaleFactor: scaleFactor) }

        // Apply theme transform (sepia / dark invert / dark dim) to rendered thumbnail buffer (Section 2.5 P1)
        ThemeMath.transformRGBA8Buffer(&bytes, theme: theme, darkPageMode: darkPageMode)

        let cgImage: CGImage? = bytes.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let outCtx = CGContext(
                    data: base,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            return outCtx.makeImage()
        }

        guard let cgImage else { return makeRenderFailurePlaceholder(widthPt: widthPt, scaleFactor: scaleFactor) }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: widthPt, height: widthPt * (dispH / dispW)))
        return (nsImage, byteCost)
    }

    /// Section 2.13: Gray placeholder image when a single page fails to render.
    public static func makeRenderFailurePlaceholder(widthPt: CGFloat, scaleFactor: CGFloat) -> (image: NSImage, byteCost: Int)? {
        let targetW = max(16, Int((widthPt * scaleFactor).rounded()))
        let targetH = max(16, Int((widthPt * 1.35 * scaleFactor).rounded()))
        let bytesPerRow = targetW * 4
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        FolioPDFPage.drawRenderFailurePlaceholder(in: ctx, rect: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let cgImage = ctx.makeImage() else { return nil }
        return (NSImage(cgImage: cgImage, size: NSSize(width: widthPt, height: widthPt * 1.35)), bytesPerRow * targetH)
    }
}
