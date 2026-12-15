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

    /// Idempotently reconciles view-only Folio highlight annotations on `page` against active DB highlights.
    /// - Removes any on-screen Folio annotation whose `FolioHighlightId` is not active (or is a duplicate ID).
    /// - Updates existing annotations whose geometry/color/contents changed, and adds missing active IDs.
    /// - Never touches native annotations originally present in the user's PDF (no `FolioHighlightId` key).
    /// - Returns `true` if `page.annotations` was mutated (so the caller can notify `PDFView.annotationsChanged(on:)`).
    @discardableResult
    public static func syncPageHighlights(
        on page: PDFPage,
        highlights: [Highlight],
        notesByHighlightId: [String: Note],
        theme: EffectiveTheme,
        darkPageMode: DarkPageMode
    ) -> Bool {
        let activeHighlights = highlights.filter { $0.deletedAt == nil && !$0.quads.isEmpty }
        let activeById = Dictionary(uniqueKeysWithValues: activeHighlights.map { ($0.id, $0) })

        var didMutate = false
        var existingById: [String: PDFAnnotation] = [:]

        // 1. Remove any Folio annotation not in active set, or duplicate annotations sharing the same ID
        for annot in page.annotations where isFolioOnScreenHighlight(annot) {
            guard let id = highlightId(of: annot), activeById[id] != nil else {
                page.removeAnnotation(annot)
                didMutate = true
                continue
            }
            if existingById[id] != nil {
                page.removeAnnotation(annot)
                didMutate = true
            } else {
                existingById[id] = annot
            }
        }

        // 2. Add missing active highlights or replace ones whose bounds/quads/color/contents changed
        for hl in activeHighlights {
            let style = ThemeRenderer.shared.highlightDrawColor(
                for: hl.color,
                theme: theme,
                darkPageMode: darkPageMode
            )
            let noteBody = notesByHighlightId[hl.id].flatMap { $0.deletedAt == nil && !$0.body.isEmpty ? $0.body : nil }
            guard let desired = makeHighlightAnnotation(
                from: hl,
                color: style.color,
                noteBody: noteBody,
                isOnScreenOnly: true
            ) else { continue }

            if let existing = existingById[hl.id] {
                let sameBounds = rectsApproximatelyEqual(existing.bounds, desired.bounds)
                let sameQuads = quadPointsApproximatelyEqual(existing.quadrilateralPoints, desired.quadrilateralPoints)
                let sameColor = colorsApproximatelyEqual(existing.color, desired.color)
                let sameContents = (existing.contents ?? "") == (desired.contents ?? "")
                if !sameBounds || !sameQuads {
                    page.removeAnnotation(existing)
                    page.addAnnotation(desired)
                    didMutate = true
                } else if !sameColor || !sameContents {
                    existing.color = desired.color
                    existing.contents = desired.contents
                    didMutate = true
                }
            } else {
                page.addAnnotation(desired)
                didMutate = true
            }
        }

        // R3 runtime invariant: on-screen Folio highlight count must equal active highlight count on page
        let finalFolioCount = page.annotations.filter { isFolioOnScreenHighlight($0) }.count
        assert(
            finalFolioCount == activeHighlights.count,
            "Folio annotation count mismatch: page has \(finalFolioCount) on-screen annotations for \(activeHighlights.count) active highlights"
        )
        if finalFolioCount != activeHighlights.count {
            NSLog("[Folio] WARNING: syncPageHighlights invariant mismatch: onScreen=%d active=%d", finalFolioCount, activeHighlights.count)
        }
        return didMutate
    }

    private static func rectsApproximatelyEqual(_ a: CGRect, _ b: CGRect, eps: CGFloat = 0.05) -> Bool {
        abs(a.minX - b.minX) <= eps
            && abs(a.minY - b.minY) <= eps
            && abs(a.width - b.width) <= eps
            && abs(a.height - b.height) <= eps
    }

    private static func quadPointsApproximatelyEqual(_ a: [NSValue]?, _ b: [NSValue]?, eps: CGFloat = 0.05) -> Bool {
        let pa = (a ?? []).map(\.pointValue)
        let pb = (b ?? []).map(\.pointValue)
        guard pa.count == pb.count else { return false }
        for (p1, p2) in zip(pa, pb) {
            if abs(p1.x - p2.x) > eps || abs(p1.y - p2.y) > eps {
                return false
            }
        }
        return true
    }

    private static func colorsApproximatelyEqual(_ a: NSColor, _ b: NSColor, eps: CGFloat = 0.005) -> Bool {
        guard let ca = a.usingColorSpace(.sRGB), let cb = b.usingColorSpace(.sRGB) else {
            return a == b
        }
        return abs(ca.redComponent - cb.redComponent) <= eps
            && abs(ca.greenComponent - cb.greenComponent) <= eps
            && abs(ca.blueComponent - cb.blueComponent) <= eps
            && abs(ca.alphaComponent - cb.alphaComponent) <= eps
    }

    public struct DeduplicationSummary: Equatable, Sendable {
        public let clustersMerged: Int
        public let rowsTombstoned: Int
        public let backupURL: URL?
    }

    /// Section 4.4: Idempotent load-time cleanup of overlapping active highlights for a single book.
    /// Transitively clusters overlapping highlights per page, backs up SQLite once (`pre-duplicate-cleanup`)
    /// only if at least one multi-member cluster exists, then merges each cluster keeping the oldest survivor
    /// and the most recently updated member's color. Singletons and non-overlapping highlights are untouched.
    @discardableResult
    public static func deduplicateBookHighlights(
        forBook book: Book,
        in document: PDFDocument,
        highlights: [Highlight],
        database: AppDatabase
    ) -> DeduplicationSummary {
        guard !database.isReadOnly else {
            return DeduplicationSummary(clustersMerged: 0, rowsTombstoned: 0, backupURL: nil)
        }
        let activeByPage = Dictionary(
            grouping: highlights.filter { $0.deletedAt == nil && !$0.quads.isEmpty },
            by: \.pageIndex
        )
        var multiClusters: [(pageIndex: Int, cluster: [Highlight])] = []
        for (pageIndex, pageHls) in activeByPage.sorted(by: { $0.key < $1.key }) {
            let clusters = HighlightOverlap.clusterOverlapping(pageHls)
            for c in clusters where c.count > 1 {
                multiClusters.append((pageIndex, c))
            }
        }
        guard !multiClusters.isEmpty else {
            return DeduplicationSummary(clustersMerged: 0, rowsTombstoned: 0, backupURL: nil)
        }

        let backupURL = database.backupBeforeRepair(tag: "pre-duplicate-cleanup")
        var clustersMerged = 0
        var rowsTombstoned = 0

        for (pageIndex, cluster) in multiClusters {
            let survivor = cluster[0]
            let absorbIds = cluster.dropFirst().map(\.id)
            // Keep the color of the most recently updated member (what the user saw on top)
            let topMember = cluster.max { ($0.updatedAt, $0.id) < ($1.updatedAt, $1.id) } ?? survivor
            let page = (pageIndex >= 0 && pageIndex < document.pageCount) ? document.page(at: pageIndex) : nil
            let merged = buildMergedGeometry(
                page: page,
                in: document,
                existingHighlights: cluster
            )
            do {
                try database.mergeHighlights(
                    survivorId: survivor.id,
                    mergedQuads: merged.quads,
                    mergedSelectedText: merged.selectedText,
                    color: topMember.color,
                    absorbIds: absorbIds
                )
                clustersMerged += 1
                rowsTombstoned += absorbIds.count
            } catch {
                NSLog("[Folio] Failed to deduplicate highlight cluster on page %d: %@", pageIndex, error.localizedDescription)
            }
        }

        if clustersMerged > 0 {
            NSLog(
                "[Folio] Deduplicated %d highlight cluster(s), tombstoned %d overlapping row(s) for book \"%@\"",
                clustersMerged,
                rowsTombstoned,
                book.title
            )
        }
        return DeduplicationSummary(
            clustersMerged: clustersMerged,
            rowsTombstoned: rowsTombstoned,
            backupURL: backupURL
        )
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

    /// Builds union geometry and text for a set of overlapping highlights (plus an optional new selection)
    /// using PDFKit `PDFSelection.add(_:)` when every member can be reconstructed on `page`, falling back
    /// to `HighlightOverlap.geometricUnion` when text reconstruction is unavailable (e.g. scanned pages).
    public static func buildMergedGeometry(
        page: PDFPage?,
        in document: PDFDocument?,
        existingHighlights: [Highlight],
        newSelection: PDFSelection? = nil,
        newQuads: [Quad] = [],
        newSelectedText: String = ""
    ) -> (quads: [Quad], selectedText: String) {
        if let page, let document {
            var selections: [PDFSelection] = []
            var allReconstructed = true

            if let newSelection {
                selections.append(newSelection)
            } else if !newQuads.isEmpty {
                if let reconstructedNew = reconstructSelection(
                    selectedText: newSelectedText,
                    storedQuads: newQuads,
                    on: page,
                    in: document
                ) {
                    selections.append(reconstructedNew)
                } else {
                    allReconstructed = false
                }
            }

            if allReconstructed {
                for hl in existingHighlights {
                    if let sel = reconstructSelection(
                        selectedText: hl.selectedText,
                        storedQuads: hl.quads,
                        on: page,
                        in: document
                    ) {
                        selections.append(sel)
                    } else {
                        allReconstructed = false
                        break
                    }
                }
            }

            if allReconstructed, let first = selections.first {
                let combined = first.copy() as? PDFSelection ?? first
                for s in selections.dropFirst() {
                    combined.add(s)
                }
                let mergedQuads = quads(from: combined, on: page)
                let mergedText = normalizedSelectionText(from: combined, on: page)
                if !mergedQuads.isEmpty && !mergedText.isEmpty {
                    return (mergedQuads, mergedText)
                }
            }
            NSLog("[Folio] Highlight merge: PDFSelection reconstruction unavailable on page; falling back to geometric quad union.")
        }

        var allQuadSets = existingHighlights.map(\.quads)
        if !newQuads.isEmpty {
            allQuadSets.append(newQuads)
        }
        let geomQuads = HighlightOverlap.geometricUnion(allQuadSets)
        let candidateTexts = existingHighlights.map(\.selectedText) + (newSelectedText.isEmpty ? [] : [newSelectedText])
        let longestText = candidateTexts.max(by: { $0.count < $1.count }) ?? newSelectedText
        return (geomQuads, longestText)
    }

    /// Reconstructs a `PDFSelection` on `page` matching `selectedText` closest to `storedQuads`.
    public static func reconstructSelection(
        selectedText: String,
        storedQuads: [Quad],
        on page: PDFPage,
        in document: PDFDocument,
        maxDistancePt: Double = 24.0
    ) -> PDFSelection? {
        let matches = findSelections(matching: selectedText, on: page, in: document)
        guard !matches.isEmpty else { return nil }
        let storedUnion = storedQuads.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
        var best: (sel: PDFSelection, delta: Double)?
        for sel in matches {
            let qs = quads(from: sel, on: page)
            guard !qs.isEmpty else { continue }
            let u = qs.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
            let d = maxRectDelta(storedUnion, u)
            if best == nil || d < best!.delta {
                best = (sel, d)
            }
        }
        guard let best, best.delta <= maxDistancePt else { return nil }
        return best.sel
    }

    /// Searches `page` for selections matching `text` (handles both direct PDFKit search and whitespace-normalized fallback).
    public static func findSelections(matching text: String, on page: PDFPage, in document: PDFDocument) -> [PDFSelection] {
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
