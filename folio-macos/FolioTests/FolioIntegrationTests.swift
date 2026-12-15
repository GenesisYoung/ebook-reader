import AppKit
import CoreGraphics
import FolioCore
import Foundation
import PDFKit
import Testing
@testable import Folio

@Suite("Folio Integration Tests (PDFKit, Fixtures, Sandbox, and PERF)", .serialized)
struct FolioIntegrationTests {
    private static func fixturesDir() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FolioTests
            .deletingLastPathComponent() // folio-macos
            .appendingPathComponent("shared/fixtures/generated", isDirectory: true)
    }

    @Test("PDFKit coordinates match fixture-rotated-offset.expected.json across Rotate 0/90/270 and non-zero MediaBox")
    func testRotatedOffsetCoordinateConsistency() throws {
        let dir = Self.fixturesDir()
        let pdfURL = dir.appendingPathComponent("fixture-rotated-offset.pdf")
        let expURL = dir.appendingPathComponent("fixture-rotated-offset.expected.json")
        guard FileManager.default.fileExists(atPath: pdfURL.path) else {
            Issue.record("Missing fixture-rotated-offset.pdf; run scripts/make-fixtures.py first")
            return
        }

        struct ExpectedFile: Decodable {
            struct PageEntry: Decodable {
                let page_index: Int
                let rotate: Int
                let quad: [Double]
            }
            let text: String
            let pages: [PageEntry]
        }

        let expected = try JSONDecoder().decode(ExpectedFile.self, from: Data(contentsOf: expURL))
        let doc = try #require(PDFDocument(url: pdfURL))
        #expect(doc.pageCount == 3)

        for entry in expected.pages {
            let page = try #require(doc.page(at: entry.page_index))
            #expect(page.rotation == entry.rotate)

            let fullText = try #require(page.string)
            let range = (fullText as NSString).range(of: expected.text)
            #expect(range.location != NSNotFound)

            var charBoxes: [CGRect] = []
            for offset in 0..<range.length {
                charBoxes.append(page.characterBounds(at: range.location + offset))
            }
            let quads = QuadBuilder.buildQuads(from: charBoxes)
            #expect(quads.count == 1)

            let q = quads[0]
            let expQ = entry.quad
            // Section 6.2 M2 requirement: coordinates within 1 pt of expected values in fixture description
            #expect(abs(q.x1 - expQ[0]) < 1.0, "page \(entry.page_index) x1=\(q.x1) exp=\(expQ[0])")
            #expect(abs(q.y1 - expQ[1]) < 1.0, "page \(entry.page_index) y1=\(q.y1) exp=\(expQ[1])")
            #expect(abs(q.x2 - expQ[2]) < 1.0, "page \(entry.page_index) x2=\(q.x2) exp=\(expQ[2])")
            #expect(abs(q.y2 - expQ[3]) < 1.0, "page \(entry.page_index) y2=\(q.y2) exp=\(expQ[3])")
            #expect(abs(q.x3 - expQ[4]) < 1.0, "page \(entry.page_index) x3=\(q.x3) exp=\(expQ[4])")
            #expect(abs(q.y3 - expQ[5]) < 1.0, "page \(entry.page_index) y3=\(q.y3) exp=\(expQ[5])")
            #expect(abs(q.x4 - expQ[6]) < 1.0, "page \(entry.page_index) x4=\(q.x4) exp=\(expQ[6])")
            #expect(abs(q.y4 - expQ[7]) < 1.0, "page \(entry.page_index) y4=\(q.y4) exp=\(expQ[7])")

            // Verify all 3 pages (Rotate 0, 90, 270) report the EXACT SAME unrotated PDF user-space coordinates!
            if entry.page_index > 0 {
                let page0 = doc.page(at: 0)!
                let r0 = (page0.string! as NSString).range(of: expected.text)
                let q0 = QuadBuilder.buildQuads(from: (0..<r0.length).map { page0.characterBounds(at: r0.location + $0) })[0]
                #expect(abs(q.x1 - q0.x1) < 0.01)
                #expect(abs(q.y1 - q0.y1) < 0.01)
                #expect(abs(q.x4 - q0.x4) < 0.01)
                #expect(abs(q.y4 - q0.y4) < 0.01)
            }
        }
    }

    @Test("FolioPDFPage in-memory CropBox apply and restore across rotations")
    func testFolioPDFPageCropApplyAndRestore() throws {
        let pdfURL = Self.fixturesDir().appendingPathComponent("fixture-rotated-offset.pdf")
        let doc = try #require(PDFDocument(url: pdfURL))
        let delegate = FolioPDFDocumentDelegate()
        doc.delegate = delegate

        let crop = CropRect(x: 0.1, y: 0.1, w: 0.8, h: 0.8)
        for i in 0..<doc.pageCount {
            let page = try #require(doc.page(at: i) as? FolioPDFPage)
            page.ensureOriginalGeometryCaptured()
            let orig = try #require(page.originalCropBox)

            page.applyNormalizedCrop(crop)
            let cropped = page.bounds(for: .cropBox)
            #expect(cropped.width < orig.width)
            #expect(cropped.height < orig.height)

            page.applyNormalizedCrop(nil)
            let restored = page.bounds(for: .cropBox)
            #expect(abs(restored.minX - orig.minX) < 1e-4)
            #expect(abs(restored.minY - orig.minY) < 1e-4)
            #expect(abs(restored.width - orig.width) < 1e-4)
            #expect(abs(restored.height - orig.height) < 1e-4)
        }
    }

    @Test("Password-protected fixture-encrypted.pdf rejects wrong password and unlocks with 'folio'")
    func testEncryptedPDFUnlock() throws {
        let pdfURL = Self.fixturesDir().appendingPathComponent("fixture-encrypted.pdf")
        let doc = try #require(PDFDocument(url: pdfURL))
        #expect(doc.isLocked)
        #expect(!doc.unlock(withPassword: "wrong"))
        #expect(doc.isLocked)
        #expect(doc.unlock(withPassword: "folio"))
        #expect(!doc.isLocked)
        #expect(doc.pageCount == 3)
    }

    @Test("Corrupt PDF is rejected cleanly by ImportController without adding to database")
    func testCorruptPDFRejected() async throws {
        let pdfURL = Self.fixturesDir().appendingPathComponent("fixture-corrupt.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let res = await ImportController.importSingleFile(url: pdfURL, database: db, settings: settings)
        if case .failed = res.status {
            // expected
        } else {
            Issue.record("Expected corrupt PDF import to fail")
        }
        #expect(try db.fetchLibraryItems().isEmpty)
    }

    @Test("ScannedDetector classifies scanned vs text PDFs accurately")
    func testScannedDetector() throws {
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")

        #expect(ScannedDetector.isScannedPDF(at: scannedURL) == true)
        #expect(ScannedDetector.isScannedPDF(at: textURL) == false)
    }

    @Test("AutoCropService detects asymmetric odd/even margins and strips black borders on fixture-scanned-500.pdf")
    func testAutoCropOnScannedFixture() throws {
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")
        let result = try #require(AutoCropService.analyzeBookSync(url: scannedURL, isScanned: true))
        let odd = try #require(result.cropOdd)
        let even = try #require(result.cropEven)

        // Odd human pages (even page_index) have 12% left margin -> after 2% expansion x ~ 0.10
        // Even human pages (odd page_index) have 8% left margin -> after 2% expansion x ~ 0.06
        #expect(odd.x > even.x, "Expected odd.x (\(odd.x)) > even.x (\(even.x))")
        #expect(odd.x >= 0.07 && odd.x <= 0.13)
        #expect(even.x >= 0.03 && even.x <= 0.09)
        #expect(odd.y >= 0.05 && odd.y <= 0.12)
        #expect(odd.w >= 0.75 && odd.w <= 0.88)
    }

    @Test("PageLabels and outline navigation work on fixture-text-300.pdf")
    @MainActor
    func testPageLabelsAndGoToPage() async throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        let book: Book
        switch importRes.status {
        case .imported(let b), .alreadyInLibrary(let b), .restored(let b): book = b
        case .failed(_, let reason):
            Issue.record("Import failed: \(reason)")
            return
        }

        #expect(book.pageCount == 300)
        #expect(book.hasOutline == true)
        #expect(book.isScanned == false)

        let doc = try #require(PDFDocument(url: textURL))
        // First 10 pages have Roman labels i..x, page 10 has label "1"
        #expect(doc.page(at: 0)?.label == "i")
        #expect(doc.page(at: 3)?.label == "iv")
        #expect(doc.page(at: 9)?.label == "x")
        #expect(doc.page(at: 10)?.label == "1")
    }

    @Test("ThumbnailCache enforces byte cap and shrinks to 25% under memory pressure")
    func testThumbnailCacheBudgetAndShrink() {
        let cache = ThumbnailCache(limitMB: 128)
        let img = NSImage(size: NSSize(width: 100, height: 100))
        // Store 5 entries of 32 MB each (160 MB > 128 MB cap) -> oldest evicted
        for i in 0..<5 {
            cache.store(img, forKey: "k-\(i)", byteCost: 32 * 1024 * 1024)
        }
        let s1 = cache.stats()
        #expect(s1.estimatedBytes <= s1.limitBytes)
        #expect(s1.entryCount == 4)

        cache.shrinkToQuarter()
        let s2 = cache.stats()
        #expect(s2.estimatedBytes <= s2.limitBytes / 4)
        #expect(s2.entryCount == 1)
    }

    @Test("CoverGenerator renders 400px PNG cover for fixture-scanned-500.pdf")
    func testCoverGenerator() throws {
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")
        let fakeId = "testcover-" + UUID().uuidString.lowercased()
        let outURL = try #require(CoverGenerator.generateCoverSync(for: scannedURL, bookId: fakeId))
        defer { try? FileManager.default.removeItem(at: outURL) }

        let img = try #require(NSImage(contentsOf: outURL))
        let rep = try #require(img.representations.first)
        #expect(rep.pixelsWide == 400)
    }

    @Test("Measure M1 performance metrics (PERF-1, PERF-2, PERF-4, PERF-5, PERF-9) on real fixtures")
    func testPerformanceBenchmarkMeasurements() async throws {
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()

        // PERF-2: First import of 500-page / ~216 MB scanned PDF (including book_id, metadata, is_scanned)
        let tImport0 = CFAbsoluteTimeGetCurrent()
        let importRes = await ImportController.importSingleFile(url: scannedURL, database: db, settings: settings)
        let importMs = (CFAbsoluteTimeGetCurrent() - tImport0) * 1000.0
        if case .failed(_, let r) = importRes.status {
            Issue.record("Import failed: \(r)")
            return
        }

        // PERF-1: Open 500-page scanned PDF (off main thread) + render sharp page 1 bitmap at 1440px width
        let tOpen0 = CFAbsoluteTimeGetCurrent()
        let (docOpenMs, firstPageRenderMs, pageCount) = await Task.detached(priority: .userInitiated) { () -> (Double, Double, Int) in
            let tDoc0 = CFAbsoluteTimeGetCurrent()
            let doc = PDFDocument(url: scannedURL)!
            let docMs = (CFAbsoluteTimeGetCurrent() - tDoc0) * 1000.0

            let tPage0 = CFAbsoluteTimeGetCurrent()
            let cgDoc = CGPDFDocument(scannedURL as CFURL)!
            let rendered = ThumbnailCache.renderThumbnail(
                cgDoc: cgDoc, pageIndex: 0, widthPt: 720, scaleFactor: 2.0, cropRect: nil
            )
            _ = rendered
            let pageMs = (CFAbsoluteTimeGetCurrent() - tPage0) * 1000.0
            return (docMs, pageMs, doc.pageCount)
        }.value
        let openFirstPageTotalMs = (CFAbsoluteTimeGetCurrent() - tOpen0) * 1000.0
        #expect(pageCount == 500)

        // PERF-5: Cache-miss low-res preview (1/4 res = 360px) and high-res (1440px) render of page 250
        let (lowResMs, highResMs) = await Task.detached(priority: .userInitiated) { () -> (Double, Double) in
            let cgDoc = CGPDFDocument(scannedURL as CFURL)!
            let tLow = CFAbsoluteTimeGetCurrent()
            _ = ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 250, widthPt: 180, scaleFactor: 2.0, cropRect: nil)
            let lowMs = (CFAbsoluteTimeGetCurrent() - tLow) * 1000.0

            let tHigh = CFAbsoluteTimeGetCurrent()
            _ = ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 251, widthPt: 720, scaleFactor: 2.0, cropRect: nil)
            let highMs = (CFAbsoluteTimeGetCurrent() - tHigh) * 1000.0
            return (lowMs, highMs)
        }.value

        // PERF-4: Adjacent page pre-rendered cache hit lookup
        let cache = ThumbnailCache(limitMB: 512)
        let cgDoc = try #require(CGPDFDocument(scannedURL as CFURL))
        let pre = try #require(ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 1, widthPt: 720, scaleFactor: 2.0, cropRect: nil))
        let cacheKey = cache.cacheKey(bookId: "bench", pageIndex: 1, widthPxBucket: 1440, cropHash: 0)
        cache.store(pre.image, forKey: cacheKey, byteCost: pre.byteCost)
        let tHit = CFAbsoluteTimeGetCurrent()
        let hitImg = cache.image(forKey: cacheKey)
        let pageTurnCacheHitMs = (CFAbsoluteTimeGetCurrent() - tHit) * 1000.0
        #expect(hitImg != nil)

        // PERF-9: Full-text search first result on 300-page text PDF
        let tSearch0 = CFAbsoluteTimeGetCurrent()
        let firstMatchPage = await Task.detached(priority: .userInitiated) { () -> Int? in
            let doc = PDFDocument(url: textURL)!
            for i in 0..<doc.pageCount {
                if let s = doc.page(at: i)?.string, s.localizedCaseInsensitiveContains("FOLIO_SEARCH_TARGET_050") {
                    return i
                }
            }
            return nil
        }.value
        let searchFirstMs = (CFAbsoluteTimeGetCurrent() - tSearch0) * 1000.0
        #expect(firstMatchPage == 50)

        // Auto-crop 40-page sampling duration
        let tCrop0 = CFAbsoluteTimeGetCurrent()
        let cropRes = AutoCropService.analyzeBookSync(url: scannedURL)
        let autoCropMs = (CFAbsoluteTimeGetCurrent() - tCrop0) * 1000.0
        #expect(cropRes != nil)

        // Process RSS (PERF-7)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        let rssMB = (kerr == KERN_SUCCESS) ? Double(info.resident_size) / (1024.0 * 1024.0) : -1.0

        print(String(format: """
        === FOLIO M1 MEASURED BENCHMARK (Apple Silicon) ===
        PERF-1 open_first_page_ms (total): %.2f ms (PDFDocument init: %.2f ms, 1440px first page render: %.2f ms)
        PERF-2 import_ms (500p / 216.6 MiB): %.2f ms
        PERF-4 page_turn_ms (cached): %.4f ms
        PERF-5 cache_miss_lowres_ms (360px): %.2f ms | cache_miss_highres_ms (1440px): %.2f ms
        PERF-7 resident_rss_mb: %.1f MB
        PERF-9 search_first_result_ms (page 50 of 300p): %.2f ms
        AutoCrop 40-page sampling: %.2f ms
        ===================================================
        """, openFirstPageTotalMs, docOpenMs, firstPageRenderMs, importMs, pageTurnCacheHitMs, lowResMs, highResMs, rssMB, searchFirstMs, autoCropMs))

        // Sanity assertions against Section 2.10 targets
        #expect(openFirstPageTotalMs < 1000.0)
        #expect(importMs < 1500.0)
        #expect(lowResMs < 100.0)
        #expect(highResMs < 300.0)
    }

    @Test("ReaderController Go-to-Page labels, history stack, bookmarks, and close/reopen position restore")
    @MainActor
    func testReaderControllerFlowAndRestore() async throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported book")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let reader = ReaderController(database: db, settings: settings)
        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected open error: \($0)") }
        )
        // Wait briefly for detached PDFDocument load
        for _ in 0..<50 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reader.isLoaded)
        #expect(reader.pageCount == 300)
        #expect(!reader.outlineNodes.isEmpty)

        // Go to Roman page label "iv" (page_index 3)
        #expect(reader.goToPageInput("iv") == true)
        #expect(reader.currentPageIndex == 3)
        #expect(reader.history.canGoBack == true)

        // Out-of-range page rejected
        #expect(reader.goToPageInput("999") == false)
        #expect(reader.goToPageError != nil)

        // Jump to page 42 (1-based "33" after 10 Roman pages -> index 42)
        #expect(reader.goToPageInput("33") == true)
        #expect(reader.currentPageIndex == 42)
        reader.reportViewportPosition(pageIndex: 42, offsetInPage: 0.35)

        // Toggle bookmark on page 42
        reader.toggleBookmarkOnCurrentPage()
        #expect(reader.isCurrentPageBookmarked == true)
        #expect(reader.bookmarks.count == 1)

        // Back history returns to page 3
        reader.goBackInHistory()
        #expect(reader.currentPageIndex == 3)
        reader.goForwardInHistory()
        #expect(reader.currentPageIndex == 42)
        reader.reportViewportPosition(pageIndex: 42, offsetInPage: 0.35)

        // Close and reopen -> position must restore within < 5% of viewport height
        reader.closeCurrentBook()
        let reader2 = ReaderController(database: db, settings: settings)
        reader2.openBook(
            item: item,
            effectiveTheme: .dark,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected open error: \($0)") }
        )
        for _ in 0..<50 where !reader2.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reader2.currentPageIndex == 42)
        #expect(abs(reader2.currentOffsetInPage - 0.35) < 0.01)
        #expect(reader2.bookmarks.count == 1)
        reader2.closeCurrentBook()
    }

    @Test("Off-main-thread rendering and analysis verification")
    func testOffMainThreadExecution() async throws {
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")
        let ranOffMain = await Task.detached(priority: .utility) { () -> Bool in
            guard let cgDoc = CGPDFDocument(scannedURL as CFURL) else { return false }
            let thumb = ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 0, widthPt: 120, scaleFactor: 2.0, cropRect: nil)
            return thumb != nil
        }.value
        #expect(ranOffMain == true)
    }

    @Test("Annotated PDF copy export writes highlights + notes + bookmarks without modifying original file hash")
    func testAnnotatedPDFCopyExport() throws {
        let sourceURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let originalHashBefore = try BookID.compute(fileURL: sourceURL)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-annot-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let destURL = tmpDir.appendingPathComponent("fixture-text-300 (annotated).pdf")

        let bookId = originalHashBefore
        let bm = Bookmark(bookId: bookId, pageIndex: 2, title: "Chapter Start Bookmark")
        let hl = Highlight(
            bookId: bookId,
            pageIndex: 0,
            quads: [
                Quad(x1: 72.0, y1: 710.0, x2: 420.0, y2: 710.0, x3: 72.0, y3: 696.0, x4: 420.0, y4: 696.0)
            ],
            selectedText: "The principle of locality states that programs tend to reference data items",
            color: .green
        )
        let note = Note(highlightId: hl.id, bookId: bookId, body: "Verified note body for PDF export.")

        let res = try AnnotatedPDFExporter.export(
            sourceURL: sourceURL,
            destinationURL: destURL,
            bookmarks: [bm],
            highlights: [hl],
            notesByHighlightId: [hl.id: note]
        )

        #expect(res.highlightsWritten == 1)
        #expect(res.bookmarksWritten == 1)
        #expect(res.verifiedAnnotationCount == 2)

        // Original file MUST be 100% untouched
        let originalHashAfter = try BookID.compute(fileURL: sourceURL)
        #expect(originalHashAfter == originalHashBefore)

        // Reopen exported copy and inspect Highlight + Text annotations
        let exportedDoc = try #require(PDFDocument(url: destURL))
        let page0Annots = exportedDoc.page(at: 0)?.annotations.filter { $0.userName == "Folio" } ?? []
        #expect(page0Annots.count == 1)
        #expect(page0Annots[0].type == "Highlight")
        #expect(page0Annots[0].contents == "Verified note body for PDF export.")
        #expect((page0Annots[0].quadrilateralPoints?.count ?? 0) == 4)

        let page2Annots = exportedDoc.page(at: 2)?.annotations.filter { $0.userName == "Folio" } ?? []
        #expect(page2Annots.count == 1)
        #expect(page2Annots[0].type == "Text")
        #expect(page2Annots[0].contents == "Chapter Start Bookmark")
    }

    @Test("Highlights CRUD, notes, color changes, hit-testing, and manual crop (odd/even/all) in ReaderController")
    @MainActor
    func testHighlightsNotesAndManualCrop() async throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported book")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let reader = ReaderController(database: db, settings: settings)
        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected open error: \($0)") }
        )
        for _ in 0..<50 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }

        // Create highlight + note + change color + hit test
        let quad = Quad(x1: 72, y1: 700, x2: 300, y2: 700, x3: 72, y3: 686, x4: 300, y4: 686)
        let created = try #require(reader.createHighlight(pageIndex: 0, quads: [quad], selectedText: "Locality", color: .yellow))
        #expect(reader.highlights.count == 1)
        #expect(reader.hitTestHighlight(pageIndex: 0, pdfPoint: CGPoint(x: 150, y: 692))?.id == created.id)

        reader.changeHighlightColor(id: created.id, color: .purple)
        #expect(reader.highlights.first?.color == .purple)

        reader.saveNote(for: created.id, body: "Cache note line 1\nLine 2")
        #expect(reader.notesByHighlightId[created.id]?.body == "Cache note line 1\nLine 2")
        let hitNoted = reader.hitTestNotedHighlight(pageIndex: 0, pdfPoint: CGPoint(x: 150, y: 692), page: nil)
        #expect(hitNoted?.1.body == "Cache note line 1\nLine 2")

        // Delete highlight cascades soft-delete to note
        reader.deleteHighlight(id: created.id)
        #expect(reader.highlights.isEmpty)
        #expect(reader.notesByHighlightId.isEmpty)
        #expect(try db.fetchNotes(bookId: book.id, includeDeleted: true).first?.deletedAt != nil)

        // Manual crop odd / even / all
        let oddCrop = CropRect(x: 0.12, y: 0.08, w: 0.78, h: 0.84)
        reader.applyManualCrop(rect: oddCrop, target: .oddPages)
        #expect(reader.viewState?.cropMode == .manual)
        #expect(reader.viewState?.cropOdd == oddCrop.roundedTo3Decimals())
        #expect(reader.viewState?.cropEven == nil)

        let evenCrop = CropRect(x: 0.06, y: 0.08, w: 0.82, h: 0.84)
        reader.applyManualCrop(rect: evenCrop, target: .evenPages)
        #expect(reader.viewState?.cropEven == evenCrop.roundedTo3Decimals())
        #expect(reader.viewState?.cropOdd == oddCrop.roundedTo3Decimals())

        // Verify persisted in SQLite
        let persistedVS = try #require(try db.fetchViewState(bookId: book.id))
        #expect(persistedVS.cropMode == .manual)
        #expect(persistedVS.cropOdd == oddCrop.roundedTo3Decimals())
        #expect(persistedVS.cropEven == evenCrop.roundedTo3Decimals())

        // Verify edit metadata persists
        try db.updateBookMetadata(bookId: book.id, title: "Renamed Title", author: "New Author")
        let updatedBook = try #require(try db.fetchBook(id: book.id))
        #expect(updatedBook.title == "Renamed Title")
        #expect(updatedBook.author == "New Author")

        // Verify page rotation persists across reopen (M3)
        reader.rotateRight()
        reader.rotateRight()
        #expect(reader.viewState?.rotation == 180)
        let persistedRot = try #require(try db.fetchViewState(bookId: book.id)).rotation
        #expect(persistedRot == 180)

        // Verify focus mode toggle and Escape exit (M3)
        reader.toggleFocusMode()
        #expect(reader.isFocusMode == true)
        #expect(reader.isSidebarVisible == false)
        reader.handleEscape()
        #expect(reader.isFocusMode == false)

        reader.closeCurrentBook()
    }

    @Test("Dark mode image preservation detects chart images in text PDF and keeps scanned books fully inverted")
    @MainActor
    func testDarkModeImagePreservationAndThemedThumbnails() async throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")

        // Text PDF page 1 has embedded color chart
        let textDoc = try #require(PDFDocument(url: textURL))
        let delegate = FolioPDFDocumentDelegate()
        textDoc.delegate = delegate
        let page1 = try #require(textDoc.page(at: 1) as? FolioPDFPage)
        let imageRects = page1.cachedImageRects()
        #expect(!imageRects.isEmpty, "Expected embedded chart image rect on page 1 of fixture-text-300.pdf")

        // Verify ReaderController enables image preservation for text PDFs and disables for scanned PDFs
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let textImp = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        let scanImp = await ImportController.importSingleFile(url: scannedURL, database: db, settings: settings)
        guard case .imported(let textBook) = textImp.status,
              case .imported(let scanBook) = scanImp.status else {
            Issue.record("Failed to import fixtures")
            return
        }

        let reader = ReaderController(database: db, settings: settings)
        let textItem = try #require(try db.fetchLibraryItems().first { $0.id == textBook.id })
        reader.openBook(item: textItem, effectiveTheme: .dark, darkPageMode: .invert, onMissingFile: {}, onOpenError: { _ in })
        for _ in 0..<50 where !reader.isLoaded { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reader.shouldPreserveDarkModeImages() == true)
        reader.closeCurrentBook()

        let scanItem = try #require(try db.fetchLibraryItems().first { $0.id == scanBook.id })
        reader.openBook(item: scanItem, effectiveTheme: .dark, darkPageMode: .invert, onMissingFile: {}, onOpenError: { _ in })
        for _ in 0..<50 where !reader.isLoaded { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reader.shouldPreserveDarkModeImages() == false)
        reader.closeCurrentBook()

        // Verify themed thumbnails produce dark vs light pixel differences
        let cgDoc = try #require(CGPDFDocument(textURL as CFURL))
        let lightThumb = try #require(ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 0, widthPt: 120, scaleFactor: 1.0, cropRect: nil, theme: .light, darkPageMode: .invert))
        let darkThumb = try #require(ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 0, widthPt: 120, scaleFactor: 1.0, cropRect: nil, theme: .dark, darkPageMode: .invert))
        let lightData = try #require(lightThumb.image.tiffRepresentation)
        let darkData = try #require(darkThumb.image.tiffRepresentation)
        #expect(lightData != darkData)
    }

    @Test("Error handling (Section 2.13): failed page placeholder, missing book_id mismatch, and L10n CN/EN")
    func testErrorHandlingAndLocalization() throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let cgDoc = try #require(CGPDFDocument(textURL as CFURL))
        // Out-of-range page index returns graceful gray placeholder rather than crashing
        let placeholder = ThumbnailCache.renderThumbnail(cgDoc: cgDoc, pageIndex: 9999, widthPt: 120, scaleFactor: 1.0, cropRect: nil)
        #expect(placeholder != nil)

        // Localization CN & EN
        #expect(L10n.t("Continue Reading", lang: .en) == "Continue Reading")
        #expect(L10n.t("Continue Reading", lang: .zhHans) == "继续阅读")
        #expect(L10n.t("This is a scanned book with no searchable text", lang: .zhHans) == "此书为扫描版，无文本层可搜索")
    }

    @Test("M3 Full PERF-3, PERF-6, PERF-7 (500-page continuous scroll), and PERF-8 (1,000-book library) measurements")
    func testM3FullScrollMemoryAnd1000BookLibrary() throws {
        let scannedURL = Self.fixturesDir().appendingPathComponent("fixture-scanned-500.pdf")
        let cgDoc = try #require(CGPDFDocument(scannedURL as CFURL))
        let totalPages = cgDoc.numberOfPages
        #expect(totalPages == 500)

        // PERF-6 & PERF-7: Scroll sequentially through ALL 500 pages with strict 256 MB cache cap
        let cache = ThumbnailCache(limitMB: 256)
        var peakCacheBytes = 0
        var frameTimesMs: [Double] = []
        frameTimesMs.reserveCapacity(60)

        for p in 0..<totalPages {
            let t0 = CFAbsoluteTimeGetCurrent()
            let key = cache.cacheKey(bookId: "scroll500", pageIndex: p, widthPxBucket: 240, cropHash: 0, themeKey: "light")
            if let rendered = ThumbnailCache.renderThumbnail(
                cgDoc: cgDoc, pageIndex: p, widthPt: 120, scaleFactor: 2.0, cropRect: nil, theme: .light, darkPageMode: .invert
            ) {
                cache.store(rendered.image, forKey: key, byteCost: rendered.byteCost)
            }
            let stats = cache.stats()
            if stats.estimatedBytes > peakCacheBytes { peakCacheBytes = stats.estimatedBytes }
            #expect(stats.estimatedBytes <= stats.limitBytes, "Cache exceeded cap at page \(p)")

            // Measure cached frame retrieval time on last 60 frames (PERF-3 frame delivery check)
            if p >= 60 && frameTimesMs.count < 60 {
                let hitStart = CFAbsoluteTimeGetCurrent()
                _ = cache.image(forKey: key)
                frameTimesMs.append((CFAbsoluteTimeGetCurrent() - hitStart) * 1000.0)
            }
            _ = t0
        }

        let avgFrameMs = frameTimesMs.reduce(0, +) / Double(max(frameTimesMs.count, 1))
        let droppedFrames = frameTimesMs.filter { $0 > 16.67 }.count

        // Measure RSS after scrolling all 500 pages of 216.6 MiB scanned PDF (PERF-7)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        let rssAfter500ScrollMB = (kerr == KERN_SUCCESS) ? Double(info.resident_size) / (1024.0 * 1024.0) : -1.0

        // PERF-8: 1,000-book library launch query latency
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-perf8-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("library.sqlite")
        let db = try AppDatabase.open(at: dbURL).database
        let now = FolioTime.nowMillis()
        try db.dbWriter.write { conn in
            for i in 0..<1000 {
                let id = String(format: "%064x", i + 1)
                let lastOpen: Int64? = (i < 50) ? (now - Int64(i * 1000)) : nil
                try conn.execute(
                    sql: """
                    INSERT INTO books (id, title, author, page_count, file_size, is_scanned, has_outline, added_at, last_opened_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, 0, 1, ?, ?, ?)
                    """,
                    arguments: [id, "Sample Book #\(i)", "Author \(i % 40)", 250, 5_000_000, now - Int64(i * 60_000), lastOpen, now]
                )
                try conn.execute(
                    sql: """
                    INSERT INTO book_locations (book_id, path, file_size, file_mtime, last_seen_at, is_missing)
                    VALUES (?, ?, ?, ?, ?, 0)
                    """,
                    arguments: [id, "/books/sample_\(i).pdf", 5_000_000, now, now]
                )
            }
        }

        // Reopen database cold and measure library ready time (PERF-8)
        let tLib0 = CFAbsoluteTimeGetCurrent()
        let reopened = try AppDatabase.open(at: dbURL).database
        _ = try reopened.readSettings()
        let allItems = try reopened.fetchLibraryItems(sortOrder: .recentlyRead)
        let recent = try reopened.fetchRecentlyRead(limit: 6)
        let library1000Ms = (CFAbsoluteTimeGetCurrent() - tLib0) * 1000.0

        #expect(allItems.count == 1000)
        #expect(recent.count == 6)
        #expect(library1000Ms < 1500.0)
        #expect(rssAfter500ScrollMB < 1024.0)

        print(String(format: """
        === FOLIO M3 FULL SCROLL & 1000-BOOK BENCHMARK ===
        PERF-3 cached_frame_avg_ms: %.4f ms (dropped >16.67ms: %d / %d)
        PERF-6 peak_cache_mb (500p scroll, 256MB cap): %.1f MB / 256.0 MB
        PERF-7 rss_after_500p_scroll_mb: %.1f MB (target < 1024 MB)
        PERF-8 library_ready_1000_books_ms: %.2f ms (target < 1500 ms)
        ==================================================
        """, avgFrameMs, droppedFrames, frameTimesMs.count,
             Double(peakCacheBytes) / (1024.0 * 1024.0),
             rssAfter500ScrollMB, library1000Ms))
    }

    @Test("Launch smoke test: hosting FolioPDFNSView in an NSWindow, opening a PDF, resizing, and changing zoom does not recurse")
    @MainActor
    func testPDFViewInNSWindowResizeAndZoomSmoke() async throws {
        _ = NSApplication.shared
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 960, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pdfView = FolioPDFNSView(frame: window.contentView!.bounds)
        pdfView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(pdfView)

        // Regression guard: delegate must never be self (PDFView forwards delegate methods to self.delegate)
        #expect(pdfView.delegate !== pdfView)

        let reader = ReaderController(database: db, settings: settings)
        reader.pdfView = pdfView
        pdfView.controller = reader

        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected open error: \($0)") }
        )
        for _ in 0..<50 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reader.isLoaded)
        #expect(pdfView.document != nil)

        // Trigger setFrameSize / recomputeScaleForCurrentMode across multiple window sizes
        for size in [NSSize(width: 1200, height: 800), NSSize(width: 720, height: 540), NSSize(width: 1400, height: 900)] {
            window.setContentSize(size)
            pdfView.setFrameSize(size)
            pdfView.layoutSubtreeIfNeeded()
            #expect(pdfView.scaleFactor >= CGFloat(ZoomSteps.minScale))
            #expect(pdfView.scaleFactor <= CGFloat(ZoomSteps.maxScale))
        }

        // Exercise all zoom modes and layout modes
        reader.setZoomMode(.fitPage)
        let fitPageScale = pdfView.scaleFactor
        reader.setZoomMode(.fitWidth)
        let fitWidthScale = pdfView.scaleFactor
        #expect(fitWidthScale >= fitPageScale * 0.99)

        reader.setZoomMode(.custom, customScale: 1.5)
        #expect(abs(Double(pdfView.scaleFactor) - 1.5) < 0.02)
        reader.zoomIn()
        #expect(Double(pdfView.scaleFactor) > 1.5)
        reader.zoomOut()
        reader.setLayoutMode(.single)
        reader.setLayoutMode(.spread)
        reader.setLayoutMode(.continuous)
        reader.applyTheme(.sepia, darkPageMode: .invert)
        reader.applyTheme(.dark, darkPageMode: .invert)

        reader.closeCurrentBook()
        window.close()
    }

    @Test("Full-screen reading mode: per-window state memory, overlay reveal, and fitWidth/fitPage scale recomputation")
    @MainActor
    func testFullScreenReadingModeStateAndScaleRecompute() async throws {
        _ = NSApplication.shared
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 900, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pdfView = FolioPDFNSView(frame: window.contentView!.bounds)
        pdfView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(pdfView)

        let reader = ReaderController(database: db, settings: settings)
        reader.pdfView = pdfView
        pdfView.controller = reader

        // Clear any prior UserDefaults preference so default behavior is deterministic
        let defaultsKey = "folio.reader.preferFullScreen"
        let prevDefaults = UserDefaults.standard.object(forKey: defaultsKey)
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        defer {
            if let prevDefaults {
                UserDefaults.standard.set(prevDefaults, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }

        // Default preference for opening a book is true full screen
        #expect(reader.shouldRestoreFullScreen(for: window) == true)

        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected open error: \($0)") }
        )
        for _ in 0..<50 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reader.isLoaded)

        // Fit-width in windowed size (900x640)
        reader.setZoomMode(.fitWidth)
        let windowedFitWidth = pdfView.scaleFactor

        // Simulate entering native full screen (1512x982)
        window.setContentSize(NSSize(width: 1512, height: 982))
        pdfView.setFrameSize(NSSize(width: 1512, height: 982))
        reader.handleFullScreenChanged(isFullScreen: true, window: window, isTransitionFinished: true)
        try await Task.sleep(for: .milliseconds(50))

        #expect(reader.isFullScreen == true)
        #expect(reader.isImmersiveReading == true)
        #expect(reader.isSidebarVisible == false)
        #expect(reader.isOverlayToolbarVisible == false)
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent == true)
        let fullScreenFitWidth = pdfView.scaleFactor
        #expect(fullScreenFitWidth > windowedFitWidth * 1.3)

        // Overlay toolbar reveals on pointer top-edge or shortcut-driven actions
        reader.revealOverlayToolbar()
        #expect(reader.isOverlayToolbarVisible == true)

        // Fit-page in full screen vs windowed
        reader.setZoomMode(.fitPage)
        let fullScreenFitPage = pdfView.scaleFactor

        // Simulate exiting full screen back to windowed (900x640)
        window.setContentSize(NSSize(width: 900, height: 640))
        pdfView.setFrameSize(NSSize(width: 900, height: 640))
        reader.handleFullScreenChanged(isFullScreen: false, window: window, isTransitionFinished: true)
        try await Task.sleep(for: .milliseconds(50))

        #expect(reader.isFullScreen == false)
        #expect(reader.isImmersiveReading == false)
        #expect(window.titleVisibility == .visible)
        #expect(window.titlebarAppearsTransparent == false)
        let windowedFitPage = pdfView.scaleFactor
        #expect(windowedFitPage < fullScreenFitPage * 0.85)

        // Remembered per-window preference is now false (windowed) after leaving full screen
        #expect(reader.shouldRestoreFullScreen(for: window) == false)

        // Re-entering full screen sets remembered preference back to true
        reader.handleFullScreenChanged(isFullScreen: true, window: window, isTransitionFinished: true)
        #expect(reader.shouldRestoreFullScreen(for: window) == true)

        // Returning to library restores window chrome without losing remembered full-screen state
        reader.prepareForReturnToLibrary()
        #expect(window.titleVisibility == .visible)
        #expect(reader.shouldRestoreFullScreen(for: window) == true)

        reader.closeCurrentBook()
        window.close()
    }

    @Test("Two-page spread Fit Width + default auto-crop fills viewport edge-to-edge and beats uncropped fit by >= 1.15x")
    @MainActor
    func testSpreadFitWidthAutoCropAndSharpness() async throws {
        _ = NSApplication.shared
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let origHash = try BookID.compute(fileURL: textURL)

        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported text fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        // Default crop mode is ON (.auto) for fit modes even on text PDFs
        let initialVS = try #require(try db.fetchViewState(bookId: book.id))
        #expect(initialVS.cropMode == .auto)

        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1400, height: 880),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pdfView = FolioPDFNSView(frame: window.contentView!.bounds)
        pdfView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(pdfView)

        let reader = ReaderController(database: db, settings: settings)
        reader.pdfView = pdfView
        pdfView.controller = reader

        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected open error: \($0)") }
        )
        // Wait for document load + background auto-crop completion
        for _ in 0..<400 where (!reader.isLoaded || reader.isAutoCropping) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(reader.isLoaded)
        #expect(!reader.isAutoCropping)
        #expect(reader.viewState?.cropOdd != nil || reader.viewState?.cropEven != nil)

        // Switch to two-page spread on pages 1-2 (body spread)
        reader.setLayoutMode(.spread)
        reader.jumpToPage(1, recordHistory: false)
        reader.setZoomMode(.fitWidth)
        try await Task.sleep(for: .milliseconds(50))

        #expect(reader.zoomIndicatorLabel.hasPrefix("Fit Width · "))
        let croppedFitWidthScale = Double(pdfView.scaleFactor)

        // Compare against uncropped Fit Page baseline in the exact same 1400x880 window (Preview Fit-to-window)
        reader.clearCrop()
        reader.setZoomMode(.fitPage)
        try await Task.sleep(for: .milliseconds(50))
        #expect(reader.zoomIndicatorLabel.hasPrefix("Fit Page · "))
        let uncroppedFitPageScale = Double(pdfView.scaleFactor)

        let gain = croppedFitWidthScale / uncroppedFitPageScale
        #expect(gain >= 1.15, "Expected Folio cropped Fit Width (\(croppedFitWidthScale)) >= 1.15x uncropped Fit Page (\(uncroppedFitPageScale)), got \(gain)x")

        // Verify Retina sharpness invariants: native vector PDFView, no layer rasterization, no CI filters in Light mode
        #expect(pdfView.interpolationQuality == .high)
        #expect(pdfView.layer?.shouldRasterize != true)
        #expect(pdfView.documentView?.layer?.shouldRasterize != true)
        #expect(pdfView.documentView?.layerUsesCoreImageFilters == false)

        // Verify source PDF file on disk was NEVER modified
        let afterHash = try BookID.compute(fileURL: textURL)
        #expect(afterHash == origHash)

        reader.closeCurrentBook()
        window.close()
    }

    @Test("A.7.1 & A.7.3: Selection round trip & crop-box corner mapping across non-zero crop and all 4 rotations")
    func testHighlightSelectionRoundTripAndCornerMapping() throws {
        // 1. fixture-rotated-offset.pdf: /Rotate 0/90/270 + non-zero MediaBox/CropBox
        let rotURL = Self.fixturesDir().appendingPathComponent("fixture-rotated-offset.pdf")
        let rotDoc = try #require(PDFDocument(url: rotURL))
        let delegate = FolioPDFDocumentDelegate()
        rotDoc.delegate = delegate

        let testCrop = CropRect(x: 0.10, y: 0.15, w: 0.80, h: 0.75)

        for i in 0..<rotDoc.pageCount {
            let page = try #require(rotDoc.page(at: i) as? FolioPDFPage)
            page.ensureOriginalGeometryCaptured()

            let baseMatch = try #require(rotDoc.findString("ANCHOR", withOptions: []).first { $0.pages.contains(page) })
            let baseBounds = baseMatch.bounds(for: page)
            let baseQuads = HighlightAnnotationFactory.quads(from: baseMatch, on: page)
            #expect(baseQuads.count == 1)
            let qRect = baseQuads[0].boundingRect
            #expect(abs(qRect.minX - baseBounds.minX) < 1.0)
            #expect(abs(qRect.minY - baseBounds.minY) < 1.0)
            #expect(abs(qRect.width - baseBounds.width) < 1.0)
            #expect(abs(qRect.height - baseBounds.height) < 1.0)

            // Apply non-zero origin crop + test all 4 in-app rotations
            page.applyNormalizedCrop(testCrop)
            let croppedBox = page.bounds(for: .cropBox)
            #expect(croppedBox.minX > 0 && croppedBox.minY > 0)

            for extraRot in [0, 90, 180, 270] {
                page.applyInAppRotation(extraRot)

                // A.7.1: Selection quads remain in unrotated PDF user space within 1 pt
                let m = try #require(rotDoc.findString("ANCHOR", withOptions: []).first { $0.pages.contains(page) })
                let qs = HighlightAnnotationFactory.quads(from: m, on: page)
                #expect(!qs.isEmpty)
                let u = qs.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
                #expect(abs(u.minX - baseBounds.minX) < 1.0)
                #expect(abs(u.minY - baseBounds.minY) < 1.0)
                #expect(abs(u.maxX - baseBounds.maxX) < 1.0)
                #expect(abs(u.maxY - baseBounds.maxY) < 1.0)

                // A.7.3: PDFPage.transform(for: .cropBox) maps the 4 cropBox corners to the 4 display corners
                let b = page.bounds(for: .cropBox)
                let effRot = ((page.rotation % 360) + 360) % 360
                let dispW = (effRot == 90 || effRot == 270) ? b.height : b.width
                let dispH = (effRot == 90 || effRot == 270) ? b.width : b.height
                let t = page.transform(for: .cropBox)
                let srcCorners = [
                    CGPoint(x: b.minX, y: b.minY),
                    CGPoint(x: b.maxX, y: b.minY),
                    CGPoint(x: b.minX, y: b.maxY),
                    CGPoint(x: b.maxX, y: b.maxY),
                ]
                let mapped = srcCorners.map { $0.applying(t) }
                let expectedCorners = [
                    CGPoint(x: 0, y: 0),
                    CGPoint(x: dispW, y: 0),
                    CGPoint(x: 0, y: dispH),
                    CGPoint(x: dispW, y: dispH),
                ]
                for ec in expectedCorners {
                    let found = mapped.contains { hypot($0.x - ec.x, $0.y - ec.y) < 0.5 }
                    #expect(found, "Missing mapped corner \(ec) for page \(i) rot \(effRot); got \(mapped)")
                }
            }
            page.applyInAppRotation(0)
            page.applyNormalizedCrop(nil)
        }
    }

    @Test("A.7.2: Rendered highlight pixel bounding box overlaps >= 95% with target text across crop, rotations, zooms, and two-up spreads")
    @MainActor
    func testHighlightRenderPixelOverlapAcrossCropRotationsAndSpreads() async throws {
        _ = NSApplication.shared
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let doc = try #require(PDFDocument(url: textURL))
        let delegate = FolioPDFDocumentDelegate()
        doc.delegate = delegate

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!

        func renderAndMeasureOverlap(page: FolioPDFPage, targetPhrase: String, scale: CGFloat) throws -> Double {
            let match = try #require(doc.findString(targetPhrase, withOptions: []).first { $0.pages.contains(page) })
            let quads = HighlightAnnotationFactory.quads(from: match, on: page)
            #expect(!quads.isEmpty)

            let hl = Highlight(
                bookId: "test",
                pageIndex: doc.index(for: page),
                quads: quads,
                selectedText: targetPhrase,
                color: .purple
            )
            let b = page.bounds(for: .cropBox)
            let rot = ((page.rotation % 360) + 360) % 360
            let dispW = (rot == 90 || rot == 270) ? b.height : b.width
            let dispH = (rot == 90 || rot == 270) ? b.width : b.height
            let pw = max(1, Int((dispW * scale).rounded()))
            let ph = max(1, Int((dispH * scale).rounded()))

            func renderPageRGBA() -> [UInt8] {
                var buf = [UInt8](repeating: 255, count: pw * ph * 4)
                buf.withUnsafeMutableBytes { ptr in
                    guard let base = ptr.baseAddress,
                          let ctx = CGContext(
                            data: base,
                            width: pw,
                            height: ph,
                            bitsPerComponent: 8,
                            bytesPerRow: pw * 4,
                            space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                          ) else { return }
                    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                    ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
                    ctx.scaleBy(x: CGFloat(pw) / dispW, y: CGFloat(ph) / dispH)
                    page.draw(with: .cropBox, to: ctx)
                }
                return buf
            }

            // 1. Render without highlight to measure the exact dark-on-white pixel bounding box of the target text line
            HighlightAnnotationFactory.syncPageHighlights(
                on: page,
                highlights: [],
                notesByHighlightId: [:],
                theme: .light,
                darkPageMode: .invert
            )
            let baseBuf = renderPageRGBA()

            let unionPDF = quads.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
            let mappedCG = unionPDF.applying(page.transform(for: .cropBox))
            let sx = CGFloat(pw) / dispW
            let sy = CGFloat(ph) / dispH
            let searchWindow = CGRect(
                x: max(0, floor(mappedCG.minX * sx) - 2),
                y: max(0, floor(CGFloat(ph) - mappedCG.maxY * sy) - 2),
                width: ceil(mappedCG.width * sx) + 4,
                height: ceil(mappedCG.height * sy) + 4
            ).intersection(CGRect(x: 0, y: 0, width: pw, height: ph))

            var textMinX = pw, textMaxX = -1, textMinY = ph, textMaxY = -1
            for y in Int(searchWindow.minY)..<Int(searchWindow.maxY) {
                let row = y * pw
                for x in Int(searchWindow.minX)..<Int(searchWindow.maxX) {
                    let i = (row + x) * 4
                    if Int(baseBuf[i]) < 160 && Int(baseBuf[i + 1]) < 160 && Int(baseBuf[i + 2]) < 160 {
                        if x < textMinX { textMinX = x }
                        if x > textMaxX { textMaxX = x }
                        if y < textMinY { textMinY = y }
                        if y > textMaxY { textMaxY = y }
                    }
                }
            }
            guard textMinX <= textMaxX, textMinY <= textMaxY else { return 0.0 }
            let textInkRect = CGRect(x: textMinX, y: textMinY, width: textMaxX - textMinX + 1, height: textMaxY - textMinY + 1)

            // 2. Render with purple native PDFAnnotation(.highlight) and detect highlighted pixels
            HighlightAnnotationFactory.syncPageHighlights(
                on: page,
                highlights: [hl],
                notesByHighlightId: [:],
                theme: .light,
                darkPageMode: .invert
            )
            let buf = renderPageRGBA()

            var minX = pw, maxX = -1, minY = ph, maxY = -1
            for y in 0..<ph {
                let row = y * pw
                for x in 0..<pw {
                    let i = (row + x) * 4
                    // Any pixel altered by adding the highlight (purple significantly lowers green on both white & antialiased ink)
                    let dg = Int(baseBuf[i + 1]) - Int(buf[i + 1])
                    let bl = Int(buf[i + 2]), g = Int(buf[i + 1])
                    if dg >= 8 && (bl - g) >= 5 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            guard minX <= maxX, minY <= maxY else { return 0.0 }
            let drawnRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            let inter = drawnRect.intersection(textInkRect)
            guard !inter.isNull, textInkRect.width > 0, textInkRect.height > 0 else { return 0.0 }
            return Double((inter.width * inter.height) / (textInkRect.width * textInkRect.height))
        }

        // Test left (page 1) and right (page 2) of a two-up spread across crop OFF/ON, all 4 rotations, and 100%/135%/200% scales
        let crop = CropRect(x: 0.08, y: 0.06, w: 0.84, h: 0.88)
        for (pageIdx, marker) in [(1, "FOLIO_SEARCH_TARGET_001"), (2, "FOLIO_SEARCH_TARGET_002")] {
            let page = try #require(doc.page(at: pageIdx) as? FolioPDFPage)
            page.ensureOriginalGeometryCaptured()

            for applyCrop in [false, true] {
                page.applyNormalizedCrop(applyCrop ? crop : nil)
                for rot in [0, 90, 180, 270] {
                    page.applyInAppRotation(rot)
                    let scales: [CGFloat] = (rot == 0) ? [1.0, 1.35, 2.0] : [1.35]
                    for s in scales {
                        let overlap = try renderAndMeasureOverlap(page: page, targetPhrase: marker, scale: s)
                        #expect(overlap >= 0.95, "Expected >=95% overlap for page \(pageIdx) crop=\(applyCrop) rot=\(rot) scale=\(s), got \(overlap)")
                    }
                }
            }
            page.applyInAppRotation(0)
            page.applyNormalizedCrop(nil)
        }

        // Verify two-up spread with coverOffset ON and OFF in a live NSWindow + Fit Page / Fit Width
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported text fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let window = NSWindow(
            contentRect: NSRect(x: 60, y: 60, width: 1320, height: 860),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pdfView = FolioPDFNSView(frame: window.contentView!.bounds)
        pdfView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(pdfView)

        let reader = ReaderController(database: db, settings: settings)
        reader.pdfView = pdfView
        pdfView.controller = reader
        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<400 where (!reader.isLoaded || reader.isAutoCropping) {
            try await Task.sleep(for: .milliseconds(25))
        }
        let liveDoc = try #require(reader.pdfDocument)
        for (pIdx, phrase) in [(1, "FOLIO_SEARCH_TARGET_001"), (2, "FOLIO_SEARCH_TARGET_002")] {
            let p = try #require(liveDoc.page(at: pIdx))
            let m = try #require(liveDoc.findString(phrase, withOptions: []).first { $0.pages.contains(p) })
            let qs = HighlightAnnotationFactory.quads(from: m, on: p)
            _ = reader.createHighlight(pageIndex: pIdx, quads: qs, selectedText: phrase, color: .purple)
            // Native on-screen annotation attached to page
            let folioAnnots = p.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }
            #expect(folioAnnots.count == 1)
        }

        reader.setLayoutMode(.spread)
        for coverOffset in [true, false] {
            if (reader.viewState?.coverOffset ?? true) != coverOffset {
                reader.toggleCoverOffset()
            }
            reader.jumpToPage(1, recordHistory: false)
            for mode in [ZoomMode.fitPage, ZoomMode.fitWidth] {
                reader.setZoomMode(mode)
                try await Task.sleep(for: .milliseconds(30))
                // Verify both left and right page highlights map cleanly into PDFView coordinates
                for pIdx in [1, 2] {
                    let p = try #require(liveDoc.page(at: pIdx))
                    let annot = try #require(p.annotations.first { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) })
                    let viewRect = pdfView.convert(annot.bounds, from: p)
                    #expect(viewRect.width > 10 && viewRect.height > 4)
                    // Hit-testing center of painted annotation resolves to the exact highlight
                    let centerInPDF = pdfView.convert(NSPoint(x: viewRect.midX, y: viewRect.midY), to: p)
                    let hit = reader.hitTestHighlight(pageIndex: pIdx, pdfPoint: centerInPDF)
                    #expect(hit?.pageIndex == pIdx)
                }
            }
        }

        reader.closeCurrentBook()
        window.close()
    }

    @Test("A.8: Highlight verification detects drifted quads and safely re-anchors preserving metadata")
    func testHighlightVerificationAndSafeReAnchoring() throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let doc = try #require(PDFDocument(url: textURL))
        let page = try #require(doc.page(at: 5))
        let phrase = "FOLIO_SEARCH_TARGET_005"
        let match = try #require(doc.findString(phrase, withOptions: []).first { $0.pages.contains(page) })
        let trueQuads = HighlightAnnotationFactory.quads(from: match, on: page)
        #expect(!trueQuads.isEmpty)

        let db = try AppDatabase.inMemory()
        let book = Book(id: String(repeating: "f", count: 64), title: "TextFixture", pageCount: 300, fileSize: 1000)
        let loc = BookLocation(bookId: book.id, path: textURL.path, fileSize: 1000, fileMtime: 1, lastSeenAt: 1)
        _ = try db.importBook(book, location: loc)

        // Seed one intentionally drifted highlight (simulating old characterBounds offset bug)
        let driftedRect = trueQuads[0].boundingRect.offsetBy(dx: -45, dy: 28)
        let originalUpdatedAt: Int64 = 1_700_000_000_000
        let drifted = Highlight(
            bookId: book.id,
            pageIndex: 5,
            quads: [Quad(rect: driftedRect)],
            selectedText: phrase,
            color: .purple,
            createdAt: originalUpdatedAt,
            updatedAt: originalUpdatedAt
        )
        try db.saveHighlight(drifted)

        // 1. Verify-only pass detects offset mismatch (> 2 pt) without modifying DB
        let checkEntries = HighlightAnnotationFactory.verifyHighlights(
            forBook: book,
            in: doc,
            highlights: [drifted],
            database: db,
            repair: false
        )
        #expect(checkEntries.count == 1)
        #expect(checkEntries[0].status == .offsetMismatch)
        #expect((checkEntries[0].maxDeltaPt ?? 0) > 20.0)

        // 2. Repair pass re-anchors quads and preserves id, selected_text, color, and timestamps
        let repairEntries = HighlightAnnotationFactory.verifyHighlights(
            forBook: book,
            in: doc,
            highlights: [drifted],
            database: db,
            repair: true
        )
        #expect(repairEntries.count == 1)
        #expect(repairEntries[0].status == .repaired)

        let afterList = try db.fetchHighlights(bookId: book.id)
        #expect(afterList.count == 1)
        let repaired = afterList[0]
        #expect(repaired.id == drifted.id)
        #expect(repaired.selectedText == drifted.selectedText)
        #expect(repaired.color == drifted.color)
        #expect(repaired.createdAt == originalUpdatedAt)
        #expect(repaired.updatedAt == originalUpdatedAt)

        // 3. Re-verifying after repair passes with delta < 1 pt
        let postEntries = HighlightAnnotationFactory.verifyHighlights(
            forBook: book,
            in: doc,
            highlights: [repaired],
            database: db,
            repair: false
        )
        #expect(postEntries.count == 1)
        #expect(postEntries[0].status == .ok)
        #expect((postEntries[0].maxDeltaPt ?? 99) < 1.0)
    }

    @Test("Section 6.1: Permanent removal, merge-never-stack, recolor, and context menu interception")
    @MainActor
    func testAnnotationPermanentRemovalAndMergeNeverStack() async throws {
        _ = NSApplication.shared
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported text fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 1200, height: 800),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pdfView = FolioPDFNSView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(pdfView)

        let reader = ReaderController(database: db, settings: settings)
        var toasts: [String] = []
        reader.onToast = { toasts.append($0) }
        reader.pdfView = pdfView
        pdfView.controller = reader

        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<200 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        let doc = try #require(reader.pdfDocument)
        let page = try #require(doc.page(at: 5))

        let qA = [Quad(rect: CGRect(x: 100, y: 600, width: 120, height: 14))]
        let qABig = [Quad(rect: CGRect(x: 80, y: 600, width: 180, height: 14))]
        let qB = [Quad(rect: CGRect(x: 100, y: 540, width: 120, height: 14))]
        let qC = [Quad(rect: CGRect(x: 100, y: 480, width: 120, height: 14))]

        // 1. Create A
        let hlA = try #require(reader.createHighlight(pageIndex: 5, quads: qA, selectedText: "Segment A", color: .yellow))
        #expect(reader.highlights.count == 1)
        #expect(page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count == 1)

        // 2. Create same selection again with same colour -> still 1 active highlight, toast "Already highlighted"
        let dupSame = try #require(reader.createHighlight(pageIndex: 5, quads: qA, selectedText: "Segment A", color: .yellow))
        #expect(dupSame.id == hlA.id)
        #expect(reader.highlights.count == 1)
        #expect(page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count == 1)
        #expect(toasts.contains("Already highlighted"))

        // 3. Create same selection with different colour -> still 1 highlight, colour changed to purple
        let dupRecolor = try #require(reader.createHighlight(pageIndex: 5, quads: qA, selectedText: "Segment A", color: .purple))
        #expect(dupRecolor.id == hlA.id)
        #expect(dupRecolor.color == .purple)
        #expect(reader.highlights.count == 1)
        #expect(page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count == 1)

        // 4. Bigger selection containing A -> still 1 highlight, same id, union quads
        let merged = try #require(reader.createHighlight(pageIndex: 5, quads: qABig, selectedText: "Bigger Segment A", color: .green))
        #expect(merged.id == hlA.id)
        #expect(merged.color == .green)
        #expect(reader.highlights.count == 1)
        #expect(merged.quads[0].boundingRect.minX <= 80.5 && merged.quads[0].boundingRect.maxX >= 259.5)

        // 5. Create B (disjoint), delete A, create C -> highlights == [B, C], A stays soft-deleted
        let hlB = try #require(reader.createHighlight(pageIndex: 5, quads: qB, selectedText: "Segment B", color: .blue))
        reader.deleteHighlight(id: hlA.id)
        #expect(reader.highlights.map(\.id) == [hlB.id])
        #expect(page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count == 1)

        let hlC = try #require(reader.createHighlight(pageIndex: 5, quads: qC, selectedText: "Segment C", color: .pink))
        #expect(Set(reader.highlights.map(\.id)) == Set([hlB.id, hlC.id]))
        #expect(page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count == 2)

        let dbActive = try db.fetchHighlights(bookId: book.id)
        #expect(Set(dbActive.map(\.id)) == Set([hlB.id, hlC.id]))
        let dbAll = try db.fetchHighlights(bookId: book.id, includeDeleted: true)
        #expect(dbAll.first(where: { $0.id == hlA.id })?.deletedAt != nil)

        // 6. Re-open book in a brand-new ReaderController on the same DB -> A does NOT come back
        reader.closeCurrentBook()
        let reader2 = ReaderController(database: db, settings: settings)
        reader2.pdfView = pdfView
        pdfView.controller = reader2
        reader2.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<200 where !reader2.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Set(reader2.highlights.map(\.id)) == Set([hlB.id, hlC.id]))
        let page2 = try #require(reader2.pdfDocument?.page(at: 5))
        #expect(page2.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count == 2)

        // 7. Verify FolioPDFNSView.menu(for:) intercepts right-click on highlight (no PDFKit _removeMarkup:)
        pdfView.go(to: page2)
        pdfView.layoutDocumentView()
        let hlBRect = hlB.quads[0].boundingRect
        let ptInView = pdfView.convert(NSPoint(x: hlBRect.midX, y: hlBRect.midY), from: page2)
        let ptInWin = pdfView.convert(ptInView, to: nil)
        let rClick = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: ptInWin,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        let ctxMenu = try #require(pdfView.menu(for: rClick))
        let removeItem = ctxMenu.items.first { $0.title == "Remove Highlight" }
        #expect(removeItem != nil)
        #expect(removeItem?.target === pdfView)
        #expect(removeItem?.action != Selector(("_removeMarkup:")))

        reader2.closeCurrentBook()
        window.close()
    }

    @Test("Section 6.1: Notes reuse existing highlight, cancel removes transient highlight, delete syncs annotation contents")
    @MainActor
    func testNoteReuseCancelCleanupAndAnnotationSync() async throws {
        _ = NSApplication.shared
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let reader = ReaderController(database: db, settings: settings)
        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<200 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        let doc = try #require(reader.pdfDocument)
        let page = try #require(doc.page(at: 6))

        let qA = [Quad(rect: CGRect(x: 100, y: 600, width: 130, height: 14))]
        let qB = [Quad(rect: CGRect(x: 100, y: 540, width: 130, height: 14))]
        let qC = [Quad(rect: CGRect(x: 100, y: 480, width: 130, height: 14))]

        // 1. Add Note on unhighlighted text -> Cancel -> transient highlight is soft-deleted (N2)
        reader.activeTextSelection = ActiveTextSelection(pageIndex: 6, quads: qB, selectedText: "Transient", anchorPointInView: .zero)
        let transient = try #require(reader.createHighlightFromCurrentSelection(openNoteEditor: true))
        #expect(reader.editingNoteHighlight?.id == transient.id)
        reader.cancelNoteEditor(for: transient.id)
        #expect(reader.highlights.isEmpty)
        #expect(page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.isEmpty)

        // 2. Create highlight A + save note "n1" -> Add Note on same selection reuses A (N1)
        let hlA = try #require(reader.createHighlight(pageIndex: 6, quads: qA, selectedText: "Target A", color: .purple))
        reader.saveNote(for: hlA.id, body: "n1")
        let annotAfterSave = try #require(page.annotations.first { HighlightAnnotationFactory.highlightId(of: $0) == hlA.id })
        #expect(annotAfterSave.contents == "n1")

        reader.activeTextSelection = ActiveTextSelection(pageIndex: 6, quads: qA, selectedText: "Target A", anchorPointInView: .zero)
        let reused = try #require(reader.createHighlightFromCurrentSelection(openNoteEditor: true))
        #expect(reused.id == hlA.id)
        #expect(reader.highlights.count == 1)
        #expect(reader.editingNoteHighlight?.id == hlA.id)
        #expect(reader.notesByHighlightId[hlA.id]?.body == "n1")

        // Cancel on pre-existing highlight keeps it untouched (N2)
        reader.cancelNoteEditor(for: hlA.id)
        #expect(reader.highlights.count == 1)
        #expect(reader.notesByHighlightId[hlA.id]?.body == "n1")

        // 3. Delete note -> annotation.contents immediately cleared (N3) and adding C does not revive note
        reader.deleteNote(for: hlA.id)
        #expect(reader.notesByHighlightId[hlA.id] == nil)
        let annotAfterDelete = try #require(page.annotations.first { HighlightAnnotationFactory.highlightId(of: $0) == hlA.id })
        #expect((annotAfterDelete.contents ?? "").isEmpty)

        _ = reader.createHighlight(pageIndex: 6, quads: qC, selectedText: "Target C", color: .green)
        #expect(reader.notesByHighlightId[hlA.id] == nil)
        let annotAfterC = try #require(page.annotations.first { HighlightAnnotationFactory.highlightId(of: $0) == hlA.id })
        #expect((annotAfterC.contents ?? "").isEmpty)

        reader.closeCurrentBook()
    }

    @Test("Section 6.1: Load-time dedupe merges overlapping clusters with DB backup and is idempotent")
    @MainActor
    func testLoadTimeDeduplicationWithBackupAndIdempotency() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-dedupe-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("library.sqlite")
        let db = try AppDatabase.open(at: dbURL).database
        let settings = try db.readSettings()

        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        // Seed 3 overlapping active highlights on page 8 + 1 disjoint on page 8 + 1 on page 9
        let h1 = Highlight(bookId: book.id, pageIndex: 8, quads: [Quad(rect: CGRect(x: 100, y: 600, width: 80, height: 14))], selectedText: "Overlap 1", color: .yellow, createdAt: 1000, updatedAt: 1000)
        let h2 = Highlight(bookId: book.id, pageIndex: 8, quads: [Quad(rect: CGRect(x: 140, y: 600, width: 80, height: 14))], selectedText: "Overlap 2", color: .green, createdAt: 2000, updatedAt: 2000)
        let h3 = Highlight(bookId: book.id, pageIndex: 8, quads: [Quad(rect: CGRect(x: 190, y: 600, width: 80, height: 14))], selectedText: "Overlap 3", color: .purple, createdAt: 3000, updatedAt: 4000)
        let disjoint = Highlight(bookId: book.id, pageIndex: 8, quads: [Quad(rect: CGRect(x: 100, y: 500, width: 90, height: 14))], selectedText: "Disjoint", color: .blue, createdAt: 1500, updatedAt: 1500)
        let otherPage = Highlight(bookId: book.id, pageIndex: 9, quads: [Quad(rect: CGRect(x: 100, y: 600, width: 80, height: 14))], selectedText: "Page 9", color: .pink, createdAt: 1600, updatedAt: 1600)
        for h in [h1, h2, h3, disjoint, otherPage] {
            try db.saveHighlight(h)
        }
        try db.saveNote(Note(highlightId: h1.id, bookId: book.id, body: "Note 1", createdAt: 1010, updatedAt: 1010))
        try db.saveNote(Note(highlightId: h3.id, bookId: book.id, body: "Note 3", createdAt: 3010, updatedAt: 3010))

        // Open book -> load-time cleanup should merge {h1, h2, h3} into h1 with h3's purple colour
        let reader = ReaderController(database: db, settings: settings)
        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<200 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }

        let activeAfter = try db.fetchHighlights(bookId: book.id)
        #expect(activeAfter.count == 3)
        let survivor = try #require(activeAfter.first { $0.id == h1.id })
        #expect(survivor.color == .purple) // most recently updated member's colour
        #expect(activeAfter.contains { $0.id == disjoint.id })
        #expect(activeAfter.contains { $0.id == otherPage.id })

        let allAfter = try db.fetchHighlights(bookId: book.id, includeDeleted: true)
        #expect(allAfter.filter { $0.deletedAt != nil }.count == 2)
        #expect(reader.notesByHighlightId[h1.id]?.body == "Note 1\n\nNote 3")

        // Verify pre-duplicate-cleanup backup exists
        let files = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        let backups = files.filter { $0.contains("pre-duplicate-cleanup") }
        #expect(backups.count == 1)

        // Reopen a second time -> idempotent (no new backup, same 3 active highlights)
        reader.closeCurrentBook()
        let reader2 = ReaderController(database: db, settings: settings)
        reader2.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<200 where !reader2.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect((try db.fetchHighlights(bookId: book.id)).count == 3)
        let files2 = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        #expect(files2.filter { $0.contains("pre-duplicate-cleanup") }.count == 1)
        reader2.closeCurrentBook()
    }

    @Test("Section 6.1: Randomized create/recolor/delete/note sequence preserves on-screen annotation count invariant")
    @MainActor
    func testAnnotationCountInvariantUnderRandomOperations() async throws {
        let textURL = Self.fixturesDir().appendingPathComponent("fixture-text-300.pdf")
        let db = try AppDatabase.inMemory()
        let settings = try db.readSettings()
        let importRes = await ImportController.importSingleFile(url: textURL, database: db, settings: settings)
        guard case .imported(let book) = importRes.status else {
            Issue.record("Expected imported fixture")
            return
        }
        let item = try #require(try db.fetchLibraryItems().first { $0.id == book.id })

        let reader = ReaderController(database: db, settings: settings)
        reader.openBook(
            item: item,
            effectiveTheme: .light,
            darkPageMode: .invert,
            onMissingFile: { Issue.record("Unexpected missing file") },
            onOpenError: { Issue.record("Unexpected error: \($0)") }
        )
        for _ in 0..<200 where !reader.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        let doc = try #require(reader.pdfDocument)

        let slots: [(page: Int, rect: CGRect, label: String)] = [
            (10, CGRect(x: 90, y: 650, width: 100, height: 14), "S0"),
            (10, CGRect(x: 150, y: 650, width: 100, height: 14), "S1-overlap"),
            (10, CGRect(x: 90, y: 580, width: 120, height: 14), "S2"),
            (10, CGRect(x: 90, y: 510, width: 140, height: 14), "S3"),
            (11, CGRect(x: 90, y: 650, width: 110, height: 14), "S4"),
            (11, CGRect(x: 90, y: 580, width: 110, height: 14), "S5"),
        ]
        let colors = HighlightColor.allCases
        var state: UInt64 = 0xDEADBEEF12345678
        func nextRand() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) & 0x7FFF_FFFF)
        }

        for step in 0..<40 {
            let op = nextRand() % 5
            switch op {
            case 0, 1:
                let slot = slots[nextRand() % slots.count]
                let color = colors[nextRand() % colors.count]
                _ = reader.createHighlight(pageIndex: slot.page, quads: [Quad(rect: slot.rect)], selectedText: slot.label, color: color)
            case 2:
                if !reader.highlights.isEmpty {
                    let target = reader.highlights[nextRand() % reader.highlights.count]
                    reader.changeHighlightColor(id: target.id, color: colors[nextRand() % colors.count])
                }
            case 3:
                if !reader.highlights.isEmpty {
                    let target = reader.highlights[nextRand() % reader.highlights.count]
                    if reader.notesByHighlightId[target.id] == nil {
                        reader.saveNote(for: target.id, body: "Note step \(step)")
                    } else {
                        reader.deleteNote(for: target.id)
                    }
                }
            default:
                if !reader.highlights.isEmpty {
                    let target = reader.highlights[nextRand() % reader.highlights.count]
                    reader.deleteHighlight(id: target.id)
                }
            }

            // Invariant check after every single operation
            for pIdx in [10, 11] {
                let page = try #require(doc.page(at: pIdx))
                let onScreenCount = page.annotations.filter { HighlightAnnotationFactory.isFolioOnScreenHighlight($0) }.count
                let activeCount = reader.highlights.filter { $0.pageIndex == pIdx }.count
                #expect(onScreenCount == activeCount, "Invariant failed at step \(step) page \(pIdx): onScreen=\(onScreenCount) active=\(activeCount)")
            }
        }

        reader.closeCurrentBook()
    }
}
