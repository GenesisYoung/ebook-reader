import AppKit
import CoreGraphics
import FolioCore
import Foundation
import PDFKit

/// Shared factory for native `PDFAnnotation(.highlight)` instances and PDF-user-space selection quads.
/// Used by BOTH on-screen rendering (`ReaderController`) and `AnnotatedPDFExporter` so that on-screen
/// highlights and exported PDF highlights can never diverge.
public enum HighlightAnnotationFactory {
    public static let folioUserName = "Folio"
    public static let folioHighlightIdKey = PDFAnnotationKey(rawValue: "FolioHighlightId")

    /// Builds per-line unrotated PDF user-space quads from a `PDFSelection` on a single page.
    ///
    /// Uses `selection.selectionsByLine()` + `lineSel.bounds(for: page)` rather than
    /// `page.characterBounds(at:)` because PDFKit's `characterBounds(at:)` index can diverge from
    /// `page.string` / `selection.range(at:on:)` on PDFs with ligatures, synthetic spaces, or tables.
    /// Verified invariant: `lineSel.bounds(for: page)` stays in unrotated PDF user space across
    /// non-zero CropBox overrides, `/Rotate` 0/90/180/270, and in-app `page.rotation` changes.
    public static func quads(from selection: PDFSelection, on page: PDFPage) -> [Quad] {
        var lineRects: [CGRect] = []
        for lineSel in selection.selectionsByLine() where lineSel.pages.contains(page) {
            let b = lineSel.bounds(for: page)
            if !b.isNull && !b.isEmpty && b.width > 0.1 && b.height > 0.1 {
                lineRects.append(b)
            }
        }
        if lineRects.isEmpty {
            let b = selection.bounds(for: page)
            if !b.isNull && !b.isEmpty && b.width > 0.1 && b.height > 0.1 {
                lineRects.append(b)
            }
        }

        // Sort top-to-bottom (descending maxY in PDF user space), then left-to-right (ascending minX)
        lineRects.sort { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > 2.0 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }
        return lineRects.map { Quad(rect: $0).roundedTo3Decimals() }
    }

    /// Extracts normalized selected text for the portion of `selection` lying on `page`.
    public static func normalizedSelectionText(from selection: PDFSelection, on page: PDFPage) -> String {
        let lineTexts = selection.selectionsByLine()
            .filter { $0.pages.contains(page) }
            .compactMap { $0.string }
            .filter { !$0.isEmpty }
        let raw = lineTexts.isEmpty ? (selection.string ?? "") : lineTexts.joined(separator: "\n")
        return QuadBuilder.normalizeSelectedText(raw)
    }

    /// Creates a native `PDFAnnotation(.highlight)` whose `quadrilateralPoints` are relative to
    /// `annotation.bounds.origin` in Acrobat `/QuadPoints` order (TL, TR, BL, BR).
    public static func makeHighlightAnnotation(
        from highlight: Highlight,
        color: NSColor,
        noteBody: String? = nil,
        isOnScreenOnly: Bool = true
    ) -> PDFAnnotation? {
        guard !highlight.quads.isEmpty else { return nil }
        // PDFKit's native .highlight renderer insets its fill bar ~1 pt vertically inside each quad.
        // Compensate on-screen only so ascenders/underscores are fully covered without altering stored or exported quads.
        let vPad: CGFloat = isOnScreenOnly ? 1.0 : 0.0
        let paddedRects = highlight.quads.map { q -> CGRect in
            let r = q.boundingRect
            return vPad > 0 ? CGRect(x: r.minX, y: r.minY - vPad, width: r.width, height: r.height + 2.0 * vPad) : r
        }
        let unionBounds = paddedRects.reduce(CGRect.null) { $0.union($1) }
        guard !unionBounds.isNull && !unionBounds.isEmpty else { return nil }

        let annot = PDFAnnotation(bounds: unionBounds, forType: .highlight, withProperties: nil)
        var relPoints: [NSValue] = []
        relPoints.reserveCapacity(highlight.quads.count * 4)
        let ox = unionBounds.origin.x
        let oy = unionBounds.origin.y
        for (q, padded) in zip(highlight.quads, paddedRects) {
            // Acrobat /QuadPoints order: TL, TR, BL, BR
            let corners: [CGPoint]
            if vPad > 0 {
                corners = [
                    CGPoint(x: padded.minX, y: padded.maxY),
                    CGPoint(x: padded.maxX, y: padded.maxY),
                    CGPoint(x: padded.minX, y: padded.minY),
                    CGPoint(x: padded.maxX, y: padded.minY),
                ]
            } else {
                corners = [q.topLeft, q.topRight, q.bottomLeft, q.bottomRight]
            }
            for pt in corners {
                relPoints.append(NSValue(point: NSPoint(x: pt.x - ox, y: pt.y - oy)))
            }
        }
        annot.quadrilateralPoints = relPoints
        annot.color = color
        annot.userName = folioUserName
        annot.setValue(highlight.id, forAnnotationKey: .name)
        if isOnScreenOnly {
            annot.setValue(highlight.id, forAnnotationKey: folioHighlightIdKey)
            annot.shouldPrint = false
        }
        if let noteBody, !noteBody.isEmpty {
            annot.contents = noteBody
        }
        return annot
    }

    public static func isFolioOnScreenHighlight(_ annotation: PDFAnnotation) -> Bool {
        annotation.userName == folioUserName
            && annotation.value(forAnnotationKey: folioHighlightIdKey) != nil
    }

    public static func highlightId(of annotation: PDFAnnotation) -> String? {
        annotation.value(forAnnotationKey: folioHighlightIdKey) as? String
    }

    /// Removes all view-only Folio highlight annotations from `page` and installs fresh ones matching `highlights`.
    /// Native annotations originally present in the user's PDF are never touched.
    public static func syncPageHighlights(
        on page: PDFPage,
        highlights: [Highlight],
        notesByHighlightId: [String: Note],
        theme: EffectiveTheme,
        darkPageMode: DarkPageMode
    ) {
        for existing in page.annotations where isFolioOnScreenHighlight(existing) {
            page.removeAnnotation(existing)
        }
        for hl in highlights where hl.deletedAt == nil {
            let style = ThemeRenderer.shared.highlightDrawColor(
                for: hl.color,
                theme: theme,
                darkPageMode: darkPageMode
            )
            let noteBody = notesByHighlightId[hl.id].flatMap { $0.deletedAt == nil ? $0.body : nil }
            if let annot = makeHighlightAnnotation(
                from: hl,
                color: style.color,
                noteBody: noteBody,
                isOnScreenOnly: true
            ) {
                page.addAnnotation(annot)
            }
        }
    }

    // MARK: - Highlight Verification & Safe Re-Anchoring (Part A.8)

    public enum VerificationStatus: String, Sendable {
        case ok
        case offsetMismatch = "offset_mismatch"
        case repaired
        case ambiguous
        case notFound = "not_found"
        case pageUnavailable = "page_unavailable"
    }

    public struct VerificationEntry: Sendable {
        public let bookId: String
        public let bookTitle: String
        public let pageIndex: Int
        public let highlightId: String
        public let selectedText: String
        public let maxDeltaPt: Double?
        public let matchCount: Int
        public let status: VerificationStatus
    }

    /// Compares every active highlight on `document` against text-search selections on its page.
    /// When `repair == true`, unambiguous mismatches (`maxDeltaPt > 2.0 && matchCount == 1`) are
    /// safely re-anchored to the text-search quads after backing up the SQLite DB, preserving all
    /// Linux-compatible fields (`id`, `selected_text`, `color`, `created_at`, `updated_at`, `deleted_at`).
    public static func verifyHighlights(
        forBook book: Book,
        in document: PDFDocument,
        highlights: [Highlight],
        database: AppDatabase,
        repair: Bool = false,
        tolerancePt: Double = 2.0
    ) -> [VerificationEntry] {
        var entries: [VerificationEntry] = []
        var didBackup = false

        for hl in highlights where hl.deletedAt == nil {
            guard hl.pageIndex >= 0, hl.pageIndex < document.pageCount,
                  let page = document.page(at: hl.pageIndex) else {
                entries.append(VerificationEntry(
                    bookId: book.id,
                    bookTitle: book.title,
                    pageIndex: hl.pageIndex,
                    highlightId: hl.id,
                    selectedText: hl.selectedText,
                    maxDeltaPt: nil,
                    matchCount: 0,
                    status: .pageUnavailable
                ))
                continue
            }

            let found = findSelections(matching: hl.selectedText, on: page, in: document)
            if found.isEmpty {
                entries.append(VerificationEntry(
                    bookId: book.id,
                    bookTitle: book.title,
                    pageIndex: hl.pageIndex,
                    highlightId: hl.id,
                    selectedText: hl.selectedText,
                    maxDeltaPt: nil,
                    matchCount: 0,
                    status: .notFound
                ))
                continue
            }

            let storedUnion = hl.quads.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
            // Pick the match closest to storedUnion when reporting delta; only auto-repair if unique (count == 1)
            let candidateRects: [(selection: PDFSelection, quads: [Quad], delta: Double)] = found.compactMap { sel in
                let qs = quads(from: sel, on: page)
                guard !qs.isEmpty else { return nil }
                let u = qs.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
                let d = maxRectDelta(storedUnion, u)
                return (sel, qs, d)
            }
            guard let best = candidateRects.min(by: { $0.delta < $1.delta }) else {
                entries.append(VerificationEntry(
                    bookId: book.id,
                    bookTitle: book.title,
                    pageIndex: hl.pageIndex,
                    highlightId: hl.id,
                    selectedText: hl.selectedText,
                    maxDeltaPt: nil,
                    matchCount: found.count,
                    status: .notFound
                ))
                continue
            }

            if best.delta <= tolerancePt {
                entries.append(VerificationEntry(
                    bookId: book.id,
                    bookTitle: book.title,
                    pageIndex: hl.pageIndex,
                    highlightId: hl.id,
                    selectedText: hl.selectedText,
                    maxDeltaPt: best.delta,
                    matchCount: found.count,
                    status: .ok
                ))
            } else if found.count > 1 {
                entries.append(VerificationEntry(
                    bookId: book.id,
                    bookTitle: book.title,
                    pageIndex: hl.pageIndex,
                    highlightId: hl.id,
                    selectedText: hl.selectedText,
                    maxDeltaPt: best.delta,
                    matchCount: found.count,
                    status: .ambiguous
                ))
            } else if repair {
                if !didBackup {
                    _ = database.backupBeforeRepair(tag: "pre-highlight-repair")
                    didBackup = true
                }
                do {
                    try database.updateHighlightQuadsPreservingMetadata(id: hl.id, quads: best.quads)
                    entries.append(VerificationEntry(
                        bookId: book.id,
                        bookTitle: book.title,
                        pageIndex: hl.pageIndex,
                        highlightId: hl.id,
                        selectedText: hl.selectedText,
                        maxDeltaPt: best.delta,
                        matchCount: 1,
                        status: .repaired
                    ))
                } catch {
                    entries.append(VerificationEntry(
                        bookId: book.id,
                        bookTitle: book.title,
                        pageIndex: hl.pageIndex,
                        highlightId: hl.id,
                        selectedText: hl.selectedText,
                        maxDeltaPt: best.delta,
                        matchCount: 1,
                        status: .offsetMismatch
                    ))
                }
            } else {
                entries.append(VerificationEntry(
                    bookId: book.id,
                    bookTitle: book.title,
                    pageIndex: hl.pageIndex,
                    highlightId: hl.id,
                    selectedText: hl.selectedText,
                    maxDeltaPt: best.delta,
                    matchCount: 1,
                    status: .offsetMismatch
                ))
            }
        }

        return entries
    }

    /// Searches `page` for selections matching `text` (handles both direct PDFKit search and whitespace-normalized fallback).
    private static func findSelections(matching text: String, on page: PDFPage, in document: PDFDocument) -> [PDFSelection] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let direct = document.findString(trimmed, withOptions: [.caseInsensitive])
            .filter { $0.pages.count == 1 && $0.pages.first === page }
        if !direct.isEmpty {
            return direct
        }

        // Fallback: match against page.string normalizing whitespace runs
        guard let pageStr = page.string, !pageStr.isEmpty else { return [] }
        let nsPage = pageStr as NSString
        var results: [PDFSelection] = []
        var searchStart = 0
        while searchStart < nsPage.length {
            let range = nsPage.range(
                of: trimmed,
                options: [.caseInsensitive],
                range: NSRange(location: searchStart, length: nsPage.length - searchStart)
            )
            if range.location == NSNotFound { break }
            if let sel = page.selection(for: range) {
                results.append(sel)
            }
            searchStart = range.location + max(range.length, 1)
        }
        return results
    }

    private static func maxRectDelta(_ a: CGRect, _ b: CGRect) -> Double {
        guard !a.isNull && !b.isNull else { return Double.infinity }
        return Double(max(
            abs(a.minX - b.minX),
            abs(a.minY - b.minY),
            abs(a.maxX - b.maxX),
            abs(a.maxY - b.maxY)
        ))
    }

    /// Runs verification across every active highlight in `database` and formats a human-readable report.
    @MainActor
    public static func verifyAllDatabaseHighlights(database: AppDatabase, repair: Bool = false) -> (entries: [VerificationEntry], report: String) {
        let allHighlights = (try? database.fetchAllActiveHighlights()) ?? []
        let byBook = Dictionary(grouping: allHighlights, by: \.bookId)
        var allEntries: [VerificationEntry] = []

        for (bookId, bookHighlights) in byBook.sorted(by: { $0.key < $1.key }) {
            guard let book = try? database.fetchBook(id: bookId) else { continue }
            let locations = (try? database.fetchLocations(bookId: bookId)) ?? []
            var resolved: (url: URL, isSecurityScoped: Bool)?
            for loc in locations {
                if let r = ImportController.resolveBookLocation(loc, database: database) {
                    resolved = r
                    break
                }
            }
            guard let resolved else {
                for hl in bookHighlights {
                    allEntries.append(VerificationEntry(
                        bookId: book.id,
                        bookTitle: book.title,
                        pageIndex: hl.pageIndex,
                        highlightId: hl.id,
                        selectedText: hl.selectedText,
                        maxDeltaPt: nil,
                        matchCount: 0,
                        status: .pageUnavailable
                    ))
                }
                continue
            }
            defer {
                if resolved.isSecurityScoped {
                    resolved.url.stopAccessingSecurityScopedResource()
                }
            }
            guard let doc = PDFDocument(url: resolved.url), !doc.isLocked else { continue }
            let bookEntries = verifyHighlights(
                forBook: book,
                in: doc,
                highlights: bookHighlights,
                database: database,
                repair: repair
            )
            allEntries.append(contentsOf: bookEntries)
        }

        var lines: [String] = []
        lines.append("=== FOLIO HIGHLIGHT VERIFICATION REPORT (repair=\(repair)) ===")
        lines.append("Total active highlights checked: \(allEntries.count)")
        for e in allEntries {
            let deltaStr = e.maxDeltaPt.map { String(format: "%.2f pt", $0) } ?? "n/a"
            lines.append("[\(e.status.rawValue)] book=\"\(e.bookTitle)\" page=\(e.pageIndex) id=\(e.highlightId) matches=\(e.matchCount) max_delta=\(deltaStr) text=\"\(e.selectedText.prefix(50))\"")
        }
        let okCount = allEntries.filter { $0.status == .ok }.count
        let repairedCount = allEntries.filter { $0.status == .repaired }.count
        let mismatchCount = allEntries.filter { $0.status == .offsetMismatch }.count
        let ambiguousCount = allEntries.filter { $0.status == .ambiguous || $0.status == .notFound }.count
        lines.append("Summary: ok=\(okCount) repaired=\(repairedCount) mismatch=\(mismatchCount) ambiguous_or_missing=\(ambiguousCount)")
        lines.append("============================================================")
        return (allEntries, lines.joined(separator: "\n"))
    }
}
