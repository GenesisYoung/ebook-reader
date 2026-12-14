import Foundation
import Testing
@testable import FolioCore

@Suite("Markdown Export and JSON Exchange (Sections 2.7 & 3.6)")
struct ExportTests {
    private static func sharedDir() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("shared", isDirectory: true)
    }

    @Test("JSON import -> export -> import round trip with shared/example.folio.json")
    func testJSONRoundTrip() throws {
        let exampleData = try Data(contentsOf: Self.sharedDir().appendingPathComponent("example.folio.json"))
        let doc = try FolioExchangeDocument.decode(from: exampleData)
        #expect(doc.format == "folio-annotations")
        #expect(doc.version == 1)
        #expect(doc.books.count == 1)

        let db = try AppDatabase.inMemory()
        try db.importJSON(doc)

        let reExported = try db.exportJSON(exportedAt: doc.exportedAt)
        #expect(reExported.books == doc.books)

        // Second round-trip through encoded bytes
        let encoded = try reExported.encodePretty()
        let decoded2 = try FolioExchangeDocument.decode(from: encoded)
        #expect(decoded2.books == doc.books)
    }

    @Test("JSON import ignores unknown fields and rejects version > 1")
    func testJSONCompatibilityAndFutureVersion() throws {
        let withUnknown = """
        {
          "format": "folio-annotations",
          "version": 1,
          "exported_at": 1797043200000,
          "future_top_level": 42,
          "app": { "name": "Folio", "platform": "linux", "version": "1.0.0", "extra": true },
          "device_id": "0b6f1c52-7a3e-4f0e-9c1d-2e8b5a4f6d70",
          "books": []
        }
        """
        let decoded = try FolioExchangeDocument.decode(from: Data(withUnknown.utf8))
        #expect(decoded.books.isEmpty)

        let futureVersion = """
        {
          "format": "folio-annotations",
          "version": 2,
          "exported_at": 1797043200000,
          "app": { "name": "Folio", "platform": "macos", "version": "2.0.0" },
          "device_id": "0b6f1c52-7a3e-4f0e-9c1d-2e8b5a4f6d70",
          "books": []
        }
        """
        #expect(throws: JSONExchangeError.unsupportedFutureVersion(2)) {
            _ = try FolioExchangeDocument.decode(from: Data(futureVersion.utf8))
        }
    }

    @Test("Markdown export matches shared/export_example.md verbatim")
    func testMarkdownExportMatchesSharedExample() throws {
        let exampleData = try Data(contentsOf: Self.sharedDir().appendingPathComponent("example.folio.json"))
        let doc = try FolioExchangeDocument.decode(from: exampleData)
        let db = try AppDatabase.inMemory()
        try db.importJSON(doc)

        let bookId = doc.books[0].bookId
        let book = try #require(try db.fetchBook(id: bookId))
        let bookmarks = try db.fetchBookmarks(bookId: bookId)
        let highlights = try db.fetchHighlights(bookId: bookId)
        let notes = try db.fetchNotes(bookId: bookId)
        let notesMap = Dictionary(uniqueKeysWithValues: notes.map { ($0.highlightId, $0) })

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = 2026
        comps.month = 12
        comps.day = 12
        comps.hour = 0
        comps.minute = 0
        let fixedDate = comps.date!

        let actual = MarkdownExporter.export(
            book: book,
            bookmarks: bookmarks,
            highlights: highlights,
            notesByHighlightId: notesMap,
            exportedAt: fixedDate,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let expected = try String(
            contentsOf: Self.sharedDir().appendingPathComponent("export_example.md"),
            encoding: .utf8
        )
        #expect(actual == expected)
    }

    @Test("Merge conflict rule: larger updated_at wins; tie goes to lexicographically larger id")
    func testMergeConflictRule() {
        #expect(MergeConflict.incomingWins(localUpdatedAt: 100, localId: "b", incomingUpdatedAt: 200, incomingId: "a"))
        #expect(!MergeConflict.incomingWins(localUpdatedAt: 200, localId: "a", incomingUpdatedAt: 100, incomingId: "z"))
        #expect(MergeConflict.incomingWins(localUpdatedAt: 100, localId: "a", incomingUpdatedAt: 100, incomingId: "b"))
        #expect(!MergeConflict.incomingWins(localUpdatedAt: 100, localId: "b", incomingUpdatedAt: 100, incomingId: "a"))
    }

    @Test("Imported JSON book not in library appears as missing and auto-links when PDF is later imported")
    func testJSONImportOrphanBookAutoLinksOnLaterImport() throws {
        let exampleData = try Data(contentsOf: Self.sharedDir().appendingPathComponent("example.folio.json"))
        let doc = try FolioExchangeDocument.decode(from: exampleData)
        let db = try AppDatabase.inMemory()
        try db.importJSON(doc)

        // Book exists in library with no local path -> isMissing == true
        let items1 = try db.fetchLibraryItems()
        #expect(items1.count == 1)
        #expect(items1[0].isMissing == true)

        // Later user imports the actual PDF with the same book_id -> auto-links and keeps annotations!
        let bookId = doc.books[0].bookId
        let loc = BookLocation(bookId: bookId, path: "/books/csapp.pdf", fileSize: 209715200, fileMtime: 1000)
        let outcome = try db.importBook(items1[0].book, location: loc)
        if case .alreadyExists = outcome {
            // expected
        } else {
            Issue.record("Expected .alreadyExists linking to imported JSON book")
        }

        let items2 = try db.fetchLibraryItems()
        #expect(items2.count == 1)
        #expect(items2[0].isMissing == false)
        #expect(try db.fetchBookmarks(bookId: bookId).count == 1)
        #expect(try db.fetchHighlights(bookId: bookId).count == 1)
        #expect(try db.fetchNotes(bookId: bookId).count == 1)
    }

    @Test("Exported JSON conforms to shared/folio-annotations.v1.schema.json contract")
    func testJSONSchemaContractValidation() throws {
        let schemaURL = Self.sharedDir().appendingPathComponent("folio-annotations.v1.schema.json")
        let schemaRaw = try Data(contentsOf: schemaURL)
        let schemaObj = try #require(try JSONSerialization.jsonObject(with: schemaRaw) as? [String: Any])
        let requiredTop = try #require(schemaObj["required"] as? [String])

        let exampleData = try Data(contentsOf: Self.sharedDir().appendingPathComponent("example.folio.json"))
        let doc = try FolioExchangeDocument.decode(from: exampleData)
        let db = try AppDatabase.inMemory()
        try db.importJSON(doc)
        let exportedData = try db.exportJSON().encodePretty()
        let jsonObj = try #require(try JSONSerialization.jsonObject(with: exportedData) as? [String: Any])

        // Check all required top-level fields from schema
        for key in requiredTop {
            #expect(jsonObj[key] != nil, "Missing top-level required key: \(key)")
        }
        #expect(jsonObj["format"] as? String == "folio-annotations")
        #expect(jsonObj["version"] as? Int == 1)
        let deviceId = try #require(jsonObj["device_id"] as? String)
        #expect(FolioUUID.isValid(deviceId))

        let books = try #require(jsonObj["books"] as? [[String: Any]])
        #expect(books.count == 1)
        let b = books[0]
        let bookId = try #require(b["book_id"] as? String)
        #expect(bookId.count == 64 && bookId == bookId.lowercased())

        let hls = try #require(b["highlights"] as? [[String: Any]])
        #expect(hls.count == 1)
        let quads = try #require(hls[0]["quads"] as? [[Double]])
        #expect(quads.count == 2)
        for q in quads {
            #expect(q.count == 8)
        }
        let color = try #require(hls[0]["color"] as? String)
        #expect(["yellow", "green", "blue", "pink", "purple"].contains(color))
    }
}
