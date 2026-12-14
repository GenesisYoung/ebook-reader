import AppKit
import FolioCore
import Foundation
import UniformTypeIdentifiers

/// Section 2.7, 3.6 & 4.7: Save/Open panel flows for Markdown, Annotated PDF, and `.folio.json` exchange.
@MainActor
public enum ExportController {
    public static func exportMarkdown(
        book: Book,
        database: AppDatabase,
        pageLabels: [Int: String] = [:]
    ) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = "Export Annotations as Markdown"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(sanitizedFileName(book.title)) - Notes.md"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let bookmarks = try database.fetchBookmarks(bookId: book.id)
        let highlights = try database.fetchHighlights(bookId: book.id)
        let notes = try database.fetchNotes(bookId: book.id)
        let notesMap = Dictionary(uniqueKeysWithValues: notes.map { ($0.highlightId, $0) })

        let md = MarkdownExporter.export(
            book: book,
            bookmarks: bookmarks,
            highlights: highlights,
            notesByHighlightId: notesMap,
            pageLabels: pageLabels
        )
        try md.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public static func exportAnnotatedPDF(
        book: Book,
        sourceURL: URL,
        password: String?,
        database: AppDatabase
    ) throws -> AnnotatedPDFExportResult? {
        let originalStem = sourceURL.deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.title = "Export Annotated PDF Copy"
        panel.allowedContentTypes = [.pdf]
        // Section 2.7 default file name: `<original file name> (annotated).pdf`
        panel.nameFieldStringValue = "\(originalStem) (annotated).pdf"
        guard panel.runModal() == .OK, let destURL = panel.url else { return nil }

        let bookmarks = try database.fetchBookmarks(bookId: book.id)
        let highlights = try database.fetchHighlights(bookId: book.id)
        let notes = try database.fetchNotes(bookId: book.id)
        let notesMap = Dictionary(uniqueKeysWithValues: notes.map { ($0.highlightId, $0) })

        return try AnnotatedPDFExporter.export(
            sourceURL: sourceURL,
            destinationURL: destURL,
            password: password,
            bookmarks: bookmarks,
            highlights: highlights,
            notesByHighlightId: notesMap
        )
    }

    public static func exportJSON(
        database: AppDatabase,
        book: Book? = nil
    ) throws -> URL? {
        let panel = NSSavePanel()
        panel.title = book == nil ? "Export All Annotations (JSON)" : "Export Book Annotations (JSON)"
        panel.allowedContentTypes = [.json]
        let defaultName = book.map { "\(sanitizedFileName($0.title)).folio.json" } ?? "folio-library.folio.json"
        panel.nameFieldStringValue = defaultName
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let doc = try database.exportJSON(bookId: book?.id)
        let data = try doc.encodePretty()
        try data.write(to: url, options: .atomic)
        return url
    }

    public static func importJSON(database: AppDatabase) throws -> Int? {
        let panel = NSOpenPanel()
        panel.title = "Import Folio Annotations (.folio.json)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let doc = try FolioExchangeDocument.decode(from: data)
        try database.importJSON(doc)
        return doc.books.count
    }

    private static func sanitizedFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Folio Book" : cleaned
    }
}
