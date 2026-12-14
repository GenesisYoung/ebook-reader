import AppKit
import CoreGraphics
import FolioCore
import Foundation
import PDFKit

public enum AnnotatedPDFExportError: Error, LocalizedError, Sendable {
    case cannotOpenSourcePDF
    case lockedSourcePDF
    case writeFailed
    case verificationFailed(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .cannotOpenSourcePDF: return "Could not open source PDF for export."
        case .lockedSourcePDF: return "Source PDF is locked and could not be unlocked."
        case .writeFailed: return "Failed to write annotated PDF copy."
        case .verificationFailed(let exp, let act):
            return "Annotated PDF verification mismatch: expected at least \(exp) Folio annotations, found \(act)."
        }
    }
}

public struct AnnotatedPDFExportResult: Equatable, Sendable {
    public let destinationURL: URL
    public let highlightsWritten: Int
    public let bookmarksWritten: Int
    public let verifiedAnnotationCount: Int
}

/// Section 2.7 & 4.7: Writes a brand-new annotated PDF copy without modifying the original PDF,
/// cropping, or applying themes.
public enum AnnotatedPDFExporter {
    public static func export(
        sourceURL: URL,
        destinationURL: URL,
        password: String? = nil,
        bookmarks: [Bookmark],
        highlights: [Highlight],
        notesByHighlightId: [String: Note]
    ) throws -> AnnotatedPDFExportResult {
        // Section 4.7: Always open a NEW PDFDocument instance (never the one being read)
        guard let doc = PDFDocument(url: sourceURL) else {
            throw AnnotatedPDFExportError.cannotOpenSourcePDF
        }
        if doc.isLocked {
            guard let password, doc.unlock(withPassword: password) else {
                throw AnnotatedPDFExportError.lockedSourcePDF
            }
        }

        let activeHighlights = highlights.filter { $0.deletedAt == nil }
        let activeBookmarks = bookmarks.filter { $0.deletedAt == nil }

        var highlightsWritten = 0
        for hl in activeHighlights {
            guard hl.pageIndex >= 0, hl.pageIndex < doc.pageCount,
                  let page = doc.page(at: hl.pageIndex),
                  !hl.quads.isEmpty else { continue }

            let unionBounds = hl.quads
                .map(\.boundingRect)
                .reduce(CGRect.null) { $0.union($1) }
            guard !unionBounds.isNull && !unionBounds.isEmpty else { continue }

            let annot = PDFAnnotation(bounds: unionBounds, forType: .highlight, withProperties: nil)
            // Section 4.7: PDFKit expects quadrilateralPoints relative to annotation.bounds.origin
            var relPoints: [NSValue] = []
            relPoints.reserveCapacity(hl.quads.count * 4)
            let ox = unionBounds.origin.x
            let oy = unionBounds.origin.y
            for q in hl.quads {
                // Acrobat /QuadPoints order: TL, TR, BL, BR
                let corners = [q.topLeft, q.topRight, q.bottomLeft, q.bottomRight]
                for pt in corners {
                    relPoints.append(NSValue(point: NSPoint(x: pt.x - ox, y: pt.y - oy)))
                }
            }
            annot.quadrilateralPoints = relPoints

            let rgb = hl.color.rgb
            annot.color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.40)
            annot.userName = "Folio"
            annot.setValue(hl.id, forAnnotationKey: .name)
            if let note = notesByHighlightId[hl.id], note.deletedAt == nil, !note.body.isEmpty {
                annot.contents = note.body
            }

            page.addAnnotation(annot)
            highlightsWritten += 1
        }

        var bookmarksWritten = 0
        for bm in activeBookmarks {
            guard bm.pageIndex >= 0, bm.pageIndex < doc.pageCount,
                  let page = doc.page(at: bm.pageIndex) else { continue }

            let box = page.bounds(for: .cropBox)
            let iconRect = CGRect(x: box.maxX - 32, y: box.maxY - 32, width: 24, height: 24)
            let annot = PDFAnnotation(bounds: iconRect, forType: .text, withProperties: nil)
            annot.iconType = .note
            annot.contents = bm.title
            annot.userName = "Folio"
            annot.setValue(bm.id, forAnnotationKey: .name)
            annot.color = NSColor(srgbRed: 0.90, green: 0.24, blue: 0.22, alpha: 0.9)

            page.addAnnotation(annot)
            bookmarksWritten += 1
        }

        guard doc.write(to: destinationURL) else {
            throw AnnotatedPDFExportError.writeFailed
        }

        // Section 4.7: Reopen exported PDF and verify annotation count
        guard let verifyDoc = PDFDocument(url: destinationURL) else {
            throw AnnotatedPDFExportError.writeFailed
        }
        if verifyDoc.isLocked, let password {
            _ = verifyDoc.unlock(withPassword: password)
        }

        var foundFolioAnnots = 0
        for i in 0..<verifyDoc.pageCount {
            guard let page = verifyDoc.page(at: i) else { continue }
            for a in page.annotations {
                if a.userName == "Folio" && (a.type == "Highlight" || a.type == "Text") {
                    foundFolioAnnots += 1
                }
            }
        }

        let expected = highlightsWritten + bookmarksWritten
        guard foundFolioAnnots >= expected else {
            throw AnnotatedPDFExportError.verificationFailed(expected: expected, actual: foundFolioAnnots)
        }

        return AnnotatedPDFExportResult(
            destinationURL: destinationURL,
            highlightsWritten: highlightsWritten,
            bookmarksWritten: bookmarksWritten,
            verifiedAnnotationCount: foundFolioAnnots
        )
    }
}
