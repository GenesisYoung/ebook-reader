import Foundation
import GRDB
import Testing
@testable import FolioCore

@Suite("SQLite Schema and AppDatabase (Section 3.3)")
struct DatabaseTests {
    private static func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FolioCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // FolioCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // folio-macos
    }

    @Test("Bundled schema_v1.sql matches shared/schema_v1.sql verbatim")
    func testSchemaMatchesSharedVerbatim() throws {
        let bundled = try DatabaseMigrations.loadSchemaV1SQL()
        let shared = try String(
            contentsOf: Self.repoRootURL().appendingPathComponent("shared/schema_v1.sql"),
            encoding: .utf8
        )
        #expect(bundled == shared)
    }

    @Test("On-disk DB uses WAL, foreign_keys=ON, user_version=1, and exact 9 tables")
    func testOnDiskDatabasePragmasAndTables() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-db-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("library.sqlite")

        let result = try AppDatabase.open(at: dbURL)
        #expect(!result.isReadOnlyRecovery)
        let db = result.database

        let (userVersion, journalMode, foreignKeys, tables) = try db.dbWriter.read { conn -> (Int, String, Int, Set<String>) in
            let uv = try Int.fetchOne(conn, sql: "PRAGMA user_version") ?? -1
            let jm = try String.fetchOne(conn, sql: "PRAGMA journal_mode") ?? ""
            let fk = try Int.fetchOne(conn, sql: "PRAGMA foreign_keys") ?? -1
            let names = try String.fetchAll(
                conn,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            )
            return (uv, jm.lowercased(), fk, Set(names))
        }

        #expect(userVersion == 1)
        #expect(journalMode == "wal")
        #expect(foreignKeys == 1)
        #expect(tables == Set([
            "books", "book_locations", "progress", "book_view_state",
            "bookmarks", "highlights", "notes", "settings", "page_text"
        ]))

        let settings = try db.readSettings()
        #expect(FolioUUID.isValid(settings.deviceId))
        #expect(settings.cacheLimitMB == 512)
        #expect(settings.prefetchPages == 2)
        #expect(settings.defaultLayout == .continuous)
        #expect(settings.defaultZoom == .fitWidth)
    }

    @Test("Migration failure backs up database and opens in read-only recovery mode")
    func testMigrationFailureBackupAndReadOnly() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folio-db-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dbURL = tmpDir.appendingPathComponent("library.sqlite")

        // Create a valid DB then bump user_version to 99 to simulate future schema failure
        let initial = try AppDatabase.open(at: dbURL).database
        try initial.dbWriter.write { db in
            try db.execute(sql: "PRAGMA user_version = 99")
        }

        let reopened = try AppDatabase.open(at: dbURL)
        #expect(reopened.isReadOnlyRecovery)
        #expect(reopened.database.isReadOnly)
        #expect(reopened.backupPath != nil)
        if let backup = reopened.backupPath {
            #expect(FileManager.default.fileExists(atPath: backup))
        }
    }

    @Test("Book import duplicate detection, soft delete/restore, bookmarks, and highlight->note soft-delete cascade")
    func testCRUDAndSoftDeletes() throws {
        let db = try AppDatabase.inMemory()
        let bookId = String(repeating: "a", count: 64)
        let book = Book(id: bookId, title: "Test Book", author: "Author A", pageCount: 120, fileSize: 50000, isScanned: true)
        let loc1 = BookLocation(bookId: bookId, path: "/tmp/book1.pdf", fileSize: 50000, fileMtime: 1000)

        let out1 = try db.importBook(book, location: loc1)
        if case .inserted(let inserted) = out1 {
            #expect(inserted.id == bookId)
        } else {
            Issue.record("Expected .inserted")
        }

        // Scanned book gets auto crop by default
        let vs = try db.fetchViewState(bookId: bookId)
        #expect(vs?.cropMode == .auto)

        // Duplicate import with new path
        let loc2 = BookLocation(bookId: bookId, path: "/tmp/copy/book1.pdf", fileSize: 50000, fileMtime: 2000)
        let out2 = try db.importBook(book, location: loc2)
        if case .alreadyExists = out2 {
            // ok
        } else {
            Issue.record("Expected .alreadyExists")
        }
        let locs = try db.fetchLocations(bookId: bookId)
        #expect(locs.count == 2)

        // Bookmark toggle + rename
        let bm = try db.toggleBookmark(bookId: bookId, pageIndex: 5, defaultTitle: "Page 6")
        #expect(bm != nil)
        try db.renameBookmark(id: bm!.id, title: "Important Page")
        let bms = try db.fetchBookmarks(bookId: bookId)
        #expect(bms.count == 1 && bms[0].title == "Important Page")
        let toggledOff = try db.toggleBookmark(bookId: bookId, pageIndex: 5, defaultTitle: "Page 6")
        #expect(toggledOff == nil)
        #expect(try db.fetchBookmarks(bookId: bookId).isEmpty)
        #expect(try db.fetchBookmarks(bookId: bookId, includeDeleted: true).count == 1)

        // Highlight + Note soft-delete cascade
        let hl = Highlight(
            bookId: bookId,
            pageIndex: 10,
            quads: [Quad(x1: 10, y1: 100, x2: 200, y2: 100, x3: 10, y3: 88, x4: 200, y4: 88)],
            selectedText: "Hello world",
            color: .blue
        )
        try db.saveHighlight(hl)
        let note = Note(highlightId: hl.id, bookId: bookId, body: "My note")
        try db.saveNote(note)
        #expect(try db.fetchNotes(bookId: bookId).count == 1)

        try db.softDeleteHighlight(id: hl.id)
        #expect(try db.fetchHighlights(bookId: bookId).isEmpty)
        #expect(try db.fetchNotes(bookId: bookId).isEmpty)
        let deletedNotes = try db.fetchNotes(bookId: bookId, includeDeleted: true)
        #expect(deletedNotes.count == 1 && deletedNotes[0].deletedAt != nil)

        // Soft delete book then restore on re-import
        try db.softDeleteBook(bookId: bookId)
        #expect(try db.fetchLibraryItems().isEmpty)
        let restored = try db.importBook(book, location: loc1)
        if case .restored = restored {
            // ok
        } else {
            Issue.record("Expected .restored")
        }
        #expect(try db.fetchLibraryItems().count == 1)
    }

    @Test("Library sorting orders and search filtering")
    func testLibrarySortingAndSearch() throws {
        let db = try AppDatabase.inMemory()
        let idA = String(repeating: "1", count: 64)
        let idB = String(repeating: "2", count: 64)
        let idC = String(repeating: "3", count: 64)

        _ = try db.importBook(
            Book(id: idA, title: "Zeta", author: "Bob", pageCount: 100, fileSize: 1000, addedAt: 100, lastOpenedAt: 500, updatedAt: 500),
            location: BookLocation(bookId: idA, path: "/books/zeta.pdf", fileSize: 1000, fileMtime: 100)
        )
        _ = try db.importBook(
            Book(id: idB, title: "Alpha", author: nil, pageCount: 100, fileSize: 1000, addedAt: 300, lastOpenedAt: nil, updatedAt: 300),
            location: BookLocation(bookId: idB, path: "/books/alpha_manual.pdf", fileSize: 1000, fileMtime: 100)
        )
        _ = try db.importBook(
            Book(id: idC, title: "Beta", author: "Alice", pageCount: 100, fileSize: 1000, addedAt: 200, lastOpenedAt: 900, updatedAt: 900),
            location: BookLocation(bookId: idC, path: "/books/beta.pdf", fileSize: 1000, fileMtime: 100)
        )
        try db.saveProgress(ReadingProgress(bookId: idA, pageIndex: 80, offsetInPage: 0, fraction: 0.80, deviceId: FolioUUID.generate()))
        try db.saveProgress(ReadingProgress(bookId: idC, pageIndex: 20, offsetInPage: 0, fraction: 0.20, deviceId: FolioUUID.generate()))

        // Recently read: C (900), A (500), B (nil)
        #expect(try db.fetchLibraryItems(sortOrder: .recentlyRead).map(\.id) == [idC, idA, idB])
        // Title: Alpha, Beta, Zeta
        #expect(try db.fetchLibraryItems(sortOrder: .title).map(\.id) == [idB, idC, idA])
        // Author: Alice (C), Bob (A), nil last (B)
        #expect(try db.fetchLibraryItems(sortOrder: .author).map(\.id) == [idC, idA, idB])
        // Date added desc: B (300), C (200), A (100)
        #expect(try db.fetchLibraryItems(sortOrder: .dateAdded).map(\.id) == [idB, idC, idA])
        // Progress desc: A (0.8), C (0.2), B (0)
        #expect(try db.fetchLibraryItems(sortOrder: .progress).map(\.id) == [idA, idC, idB])

        // Search by file name
        #expect(try db.fetchLibraryItems(searchQuery: "MANUAL").map(\.id) == [idB])
        // Search by author
        #expect(try db.fetchLibraryItems(searchQuery: "alice").map(\.id) == [idC])
    }
}
