import CoreGraphics
import Foundation
import Testing
@testable import FolioCore

@Suite("HighlightOverlap & Atomic Merge (Section 4.2 & 4.4)")
struct HighlightOverlapTests {
    private static func q(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Quad {
        Quad(rect: CGRect(x: x, y: y, width: w, height: h))
    }

    @Test("Overlap rules: identical, contained, partial, different lines, adjacent, multi-line")
    func testOverlapPredicates() {
        let base = [Self.q(100, 500, 120, 14)]

        // Identical -> true
        #expect(HighlightOverlap.overlaps(base, [Self.q(100, 500, 120, 14)]) == true)
        // Contained sub-range -> true
        #expect(HighlightOverlap.overlaps(base, [Self.q(120, 501, 60, 12)]) == true)
        // Partial overlap on same line -> true
        #expect(HighlightOverlap.overlaps(base, [Self.q(200, 500, 80, 14)]) == true)
        // Same x-range on different line (no vertical overlap) -> false
        #expect(HighlightOverlap.overlaps(base, [Self.q(100, 480, 120, 14)]) == false)
        // Adjacent on same line (gap 2 pt) -> false
        #expect(HighlightOverlap.overlaps(base, [Self.q(222, 500, 80, 14)]) == false)
        // Barely touching (0.5 pt overlap <= 1.0 pt threshold) -> false
        #expect(HighlightOverlap.overlaps(base, [Self.q(219.5, 500, 80, 14)]) == false)
        // Multi-line partial overlap -> true
        let multiA = [Self.q(100, 520, 200, 14), Self.q(100, 500, 150, 14)]
        let multiB = [Self.q(220, 500, 100, 14), Self.q(100, 480, 180, 14)]
        #expect(HighlightOverlap.overlaps(multiA, multiB) == true)
    }

    @Test("Containment check distinguishes sub-range vs extending range")
    func testContainment() {
        let existing = [[Self.q(100, 500, 150, 14)]]
        #expect(HighlightOverlap.isContained([Self.q(100, 500, 150, 14)], in: existing) == true)
        #expect(HighlightOverlap.isContained([Self.q(120, 500, 60, 14)], in: existing) == true)
        #expect(HighlightOverlap.isContained([Self.q(200, 500, 100, 14)], in: existing) == false)
        #expect(HighlightOverlap.isContained([Self.q(80, 500, 170, 14)], in: existing) == false)
    }

    @Test("Geometric union merges overlapping same-line quads cleanly")
    func testGeometricUnion() {
        let u = HighlightOverlap.geometricUnion([
            [Self.q(100, 500, 100, 14)],
            [Self.q(160, 500, 120, 14)],
        ])
        #expect(u.count == 1)
        let r = u[0].boundingRect
        #expect(abs(r.minX - 100) < 0.01)
        #expect(abs(r.maxX - 280) < 0.01)
    }

    @Test("Transitive overlap clustering groups bridged highlights and orders survivor oldest first")
    func testTransitiveClustering() {
        let bookId = String(repeating: "a", count: 64)
        let h1 = Highlight(bookId: bookId, pageIndex: 10, quads: [Self.q(100, 500, 60, 14)], selectedText: "A", color: .yellow, createdAt: 100, updatedAt: 100)
        let h2 = Highlight(bookId: bookId, pageIndex: 10, quads: [Self.q(150, 500, 60, 14)], selectedText: "B", color: .green, createdAt: 200, updatedAt: 200)
        let h3 = Highlight(bookId: bookId, pageIndex: 10, quads: [Self.q(200, 500, 60, 14)], selectedText: "C", color: .purple, createdAt: 300, updatedAt: 300)
        let disjoint = Highlight(bookId: bookId, pageIndex: 10, quads: [Self.q(100, 440, 80, 14)], selectedText: "D", color: .blue, createdAt: 150, updatedAt: 150)
        let otherPage = Highlight(bookId: bookId, pageIndex: 11, quads: [Self.q(100, 500, 60, 14)], selectedText: "E", color: .pink, createdAt: 120, updatedAt: 120)

        let clusters = HighlightOverlap.clusterOverlapping([h3, disjoint, h1, otherPage, h2])
        #expect(clusters.count == 3)
        let mergedCluster = clusters.first { $0.count == 3 }
        #expect(mergedCluster != nil)
        #expect(mergedCluster?.map(\.id) == [h1.id, h2.id, h3.id])
    }

    @Test("AppDatabase.mergeHighlights updates survivor, combines notes, and soft-deletes absorbed rows atomically")
    func testDatabaseMergeHighlights() throws {
        let db = try AppDatabase.inMemory()
        let book = Book(id: String(repeating: "b", count: 64), title: "MergeTest", pageCount: 20, fileSize: 1000)
        let loc = BookLocation(bookId: book.id, path: "/tmp/merge.pdf", fileSize: 1000, fileMtime: 1, lastSeenAt: 1)
        _ = try db.importBook(book, location: loc)

        let h1 = Highlight(bookId: book.id, pageIndex: 3, quads: [Self.q(100, 500, 80, 14)], selectedText: "Hello", color: .yellow, createdAt: 1000, updatedAt: 1000)
        let h2 = Highlight(bookId: book.id, pageIndex: 3, quads: [Self.q(150, 500, 90, 14)], selectedText: "lo World", color: .purple, createdAt: 2000, updatedAt: 2000)
        try db.saveHighlight(h1)
        try db.saveHighlight(h2)

        let n1 = Note(highlightId: h1.id, bookId: book.id, body: "First note", createdAt: 1100, updatedAt: 1100)
        let n2 = Note(highlightId: h2.id, bookId: book.id, body: "Second note", createdAt: 2100, updatedAt: 2100)
        try db.saveNote(n1)
        try db.saveNote(n2)

        try db.mergeHighlights(
            survivorId: h1.id,
            mergedQuads: [Self.q(100, 500, 140, 14)],
            mergedSelectedText: "Hello World",
            color: .purple,
            absorbIds: [h2.id],
            now: 3000
        )

        let activeHls = try db.fetchHighlights(bookId: book.id)
        #expect(activeHls.count == 1)
        #expect(activeHls[0].id == h1.id)
        #expect(activeHls[0].color == .purple)
        #expect(activeHls[0].selectedText == "Hello World")
        #expect(activeHls[0].createdAt == 1000)
        #expect(activeHls[0].updatedAt == 3000)

        let allHls = try db.fetchHighlights(bookId: book.id, includeDeleted: true)
        #expect(allHls.count == 2)
        let tombstoned = allHls.first { $0.id == h2.id }
        #expect(tombstoned?.deletedAt == 3000)

        let activeNotes = try db.fetchNotes(bookId: book.id)
        #expect(activeNotes.count == 1)
        #expect(activeNotes[0].highlightId == h1.id)
        #expect(activeNotes[0].body == "First note\n\nSecond note")

        let allNotes = try db.fetchNotes(bookId: book.id, includeDeleted: true)
        let tombstonedNote = allNotes.first { $0.highlightId == h2.id }
        #expect(tombstonedNote?.deletedAt == 3000)
    }
}
