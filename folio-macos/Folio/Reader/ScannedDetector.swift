import CoreGraphics
import Foundation
import PDFKit

/// Section 2.3.3 & 4.5: Scanned book detection.
/// Checks the first 5 pages (all pages if < 5): if every page has no text (empty/whitespace-only)
/// AND has an Image XObject whose transformed bounding box covers >= 85% of the page area,
/// returns `true`.
public enum ScannedDetector {
    public static let maxPagesToCheck = 5
    public static let minImageAreaCoverage: CGFloat = 0.85

    public static func isScannedPDF(at url: URL, password: String? = nil) -> Bool {
        guard let pdfDoc = PDFDocument(url: url),
              let cgDoc = CGPDFDocument(url as CFURL) else {
            return false
        }
        if pdfDoc.isLocked, let password {
            _ = pdfDoc.unlock(withPassword: password)
            _ = cgDoc.unlockWithPassword(password)
        }
        guard !pdfDoc.isLocked, (!cgDoc.isEncrypted || cgDoc.isUnlocked) else { return false }

        let count = min(pdfDoc.pageCount, maxPagesToCheck)
        guard count > 0 else { return false }

        for i in 0..<count {
            guard let pdfPage = pdfDoc.page(at: i),
                  let cgPage = cgDoc.page(at: i + 1) else {
                return false
            }
            // Check text layer
            let text = (pdfPage.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return false
            }

            // Scan content stream for Image XObject covering >= 85% of page area
            let pageBox = cgPage.getBoxRect(.cropBox)
            let pageArea = abs(pageBox.width * pageBox.height)
            guard pageArea > 0 else { return false }

            let imageRects = extractImageRects(from: cgPage)
            let hasLargeImage = imageRects.contains { rect in
                let clipped = rect.intersection(pageBox)
                guard !clipped.isNull else { return false }
                let coverage = (clipped.width * clipped.height) / pageArea
                return coverage >= minImageAreaCoverage
            }
            if !hasLargeImage {
                return false
            }
        }

        return true
    }

    /// Parses a page's PDF content stream using CGPDFScanner (including nested Form XObjects),
    /// tracking graphics state `q`/`Q`/`cm` and recording Image XObject + inline image bounding rects
    /// in unrotated PDF user space.
    public static func extractImageRects(from page: CGPDFPage) -> [CGRect] {
        guard let pageDict = page.dictionary else { return [] }
        let state = ScannerState(resources: resourcesDictionary(in: pageDict))
        let contentStream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(contentStream) }

        scan(stream: contentStream, state: state)
        return state.imageRects
    }

    private final class ScannerState {
        var ctm: CGAffineTransform = .identity
        var ctmStack: [CGAffineTransform] = []
        var resourcesStack: [CGPDFDictionaryRef?] = []
        var imageRects: [CGRect] = []
        var formDepth: Int = 0

        init(resources: CGPDFDictionaryRef?) {
            self.resourcesStack = [resources]
        }

        var currentResources: CGPDFDictionaryRef? {
            resourcesStack.last ?? nil
        }
    }

    private static func resourcesDictionary(in dict: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var res: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(dict, "Resources", &res) {
            return res
        }
        return nil
    }

    private static func scan(stream: CGPDFContentStreamRef, state: ScannerState) {
        let table = CGPDFOperatorTableCreate()!
        defer { CGPDFOperatorTableRelease(table) }

        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            guard let info else { return }
            let s = Unmanaged<ScannerState>.fromOpaque(info).takeUnretainedValue()
            s.ctmStack.append(s.ctm)
        }

        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            guard let info else { return }
            let s = Unmanaged<ScannerState>.fromOpaque(info).takeUnretainedValue()
            if let popped = s.ctmStack.popLast() {
                s.ctm = popped
            }
        }

        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            let s = Unmanaged<ScannerState>.fromOpaque(info).takeUnretainedValue()
            var f: CGPDFReal = 0, e: CGPDFReal = 0, d: CGPDFReal = 0
            var c: CGPDFReal = 0, b: CGPDFReal = 0, a: CGPDFReal = 0
            guard
                CGPDFScannerPopNumber(scanner, &f),
                CGPDFScannerPopNumber(scanner, &e),
                CGPDFScannerPopNumber(scanner, &d),
                CGPDFScannerPopNumber(scanner, &c),
                CGPDFScannerPopNumber(scanner, &b),
                CGPDFScannerPopNumber(scanner, &a)
            else { return }
            let m = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f)
            s.ctm = m.concatenating(s.ctm)
        }

        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let s = Unmanaged<ScannerState>.fromOpaque(info).takeUnretainedValue()
            var namePtr: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &namePtr), let namePtr else { return }
            guard let res = s.currentResources else { return }

            var xobjects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(res, "XObject", &xobjects), let xobjects else { return }
            var xobjStream: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(xobjects, namePtr, &xobjStream), let xobjStream else { return }
            guard let xobjDict = CGPDFStreamGetDictionary(xobjStream) else { return }

            var subtypePtr: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(xobjDict, "Subtype", &subtypePtr), let subtypePtr else { return }
            let subtype = String(cString: subtypePtr)

            if subtype == "Image" {
                // In PDF, images are always drawn in the unit square [0,0,1,1] transformed by CTM
                let unitSquare = CGRect(x: 0, y: 0, width: 1, height: 1)
                let rect = unitSquare.applying(s.ctm)
                s.imageRects.append(rect)
            } else if subtype == "Form", s.formDepth < 8 {
                s.formDepth += 1
                s.ctmStack.append(s.ctm)
                if let matrix = ScannedDetector.readMatrix(from: xobjDict) {
                    s.ctm = matrix.concatenating(s.ctm)
                }
                if let formRes = ScannedDetector.resourcesDictionary(in: xobjDict) ?? s.currentResources {
                    s.resourcesStack.append(formRes)

                    let parentStream = CGPDFScannerGetContentStream(scanner)
                    let formStream = CGPDFContentStreamCreateWithStream(xobjStream, formRes, parentStream)
                    ScannedDetector.scan(stream: formStream, state: s)
                    CGPDFContentStreamRelease(formStream)

                    _ = s.resourcesStack.popLast()
                }
                if let popped = s.ctmStack.popLast() {
                    s.ctm = popped
                }
                s.formDepth -= 1
            }
        }

        // Inline images: BI ... ID ... EI
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in
            guard let info else { return }
            let s = Unmanaged<ScannerState>.fromOpaque(info).takeUnretainedValue()
            let rect = CGRect(x: 0, y: 0, width: 1, height: 1).applying(s.ctm)
            s.imageRects.append(rect)
        }

        let opaque = Unmanaged.passUnretained(state).toOpaque()
        let scanner = CGPDFScannerCreate(stream, table, opaque)
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
    }

    private static func readMatrix(from dict: CGPDFDictionaryRef) -> CGAffineTransform? {
        var arr: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "Matrix", &arr), let arr,
              CGPDFArrayGetCount(arr) == 6 else { return nil }
        var vals = [CGPDFReal](repeating: 0, count: 6)
        for i in 0..<6 {
            guard CGPDFArrayGetNumber(arr, i, &vals[i]) else { return nil }
        }
        return CGAffineTransform(a: vals[0], b: vals[1], c: vals[2], d: vals[3], tx: vals[4], ty: vals[5])
    }
}
