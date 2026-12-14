import AppKit
import FolioCore
import Foundation
import PDFKit
import UniformTypeIdentifiers

public struct ImportProgress: Equatable, Sendable {
    public var processed: Int
    public var total: Int
    public var currentFileName: String

    public init(processed: Int, total: Int, currentFileName: String) {
        self.processed = processed
        self.total = total
        self.currentFileName = currentFileName
    }
}

public struct SingleImportResult: Sendable {
    public enum Status: Sendable {
        case imported(Book)
        case alreadyInLibrary(Book)
        case restored(Book)
        case failed(fileName: String, reason: String)
    }

    public let url: URL
    public let status: Status
}

/// Section 2.2 & 4.4: File/folder open panels, recursive scan, security-scoped bookmarks,
/// background BookID hashing, metadata extraction, is_scanned detection, and background cover generation.
public enum ImportController {
    public static let minimumFileSizeBytes: Int64 = 1024

    @MainActor
    public static func pickPDFFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Open PDF Books"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.pdf]
        return panel.runModal() == .OK ? panel.urls : []
    }

    @MainActor
    public static func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Import Folder of PDFs"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    public static func pickReplacementFile(for bookTitle: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Locate \"\(bookTitle)\""
        panel.prompt = "Locate"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pdf]
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Recursively expands dropped/picked URLs into candidate `.pdf` files,
    /// ignoring hidden files and files smaller than 1 KB (Section 2.2), and stores folder bookmarks (Section 4.4).
    public static func collectCandidatePDFs(
        from inputURLs: [URL],
        database: AppDatabase
    ) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default

        for url in inputURLs {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                // Persist folder security-scoped bookmark in settings (Section 4.4 / DEC-006)
                if let folderBookmark = createSecurityScopedBookmark(for: url) {
                    try? database.addImportedFolderBookmark(
                        ImportedFolderBookmark(path: url.path, bookmarkData: folderBookmark)
                    )
                }

                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey, .fileSizeKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        if fileURL.lastPathComponent.hasPrefix(".") { continue }
                        guard fileURL.pathExtension.lowercased() == "pdf" else { continue }
                        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                        guard values?.isRegularFile == true else { continue }
                        let size = Int64(values?.fileSize ?? 0)
                        if size >= minimumFileSizeBytes {
                            result.append(fileURL)
                        }
                    }
                }
            } else {
                if url.pathExtension.lowercased() == "pdf" {
                    result.append(url)
                }
            }
        }

        return result
    }

    public static func createSecurityScopedBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Resolves a stored security-scoped bookmark; refreshes bookmark data in DB if stale (Section 4.4).
    public static func resolveBookLocation(
        _ location: BookLocation,
        database: AppDatabase
    ) -> (url: URL, isSecurityScoped: Bool)? {
        if let data = location.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                let accessed = resolved.startAccessingSecurityScopedResource()
                if FileManager.default.fileExists(atPath: resolved.path) {
                    if isStale, let refreshed = createSecurityScopedBookmark(for: resolved), let locId = location.id {
                        let attrs = fileAttributes(for: resolved)
                        try? database.updateLocationBookmark(
                            locationId: locId,
                            bookmarkData: refreshed,
                            path: resolved.path,
                            fileSize: attrs.size,
                            fileMtime: attrs.mtimeMs
                        )
                    }
                    return (resolved, accessed)
                }
                if accessed {
                    resolved.stopAccessingSecurityScopedResource()
                }
            }
        }

        // Fallback to direct POSIX path (e.g. files passed via CLI / UITestMode / non-sandboxed dev)
        let directURL = URL(fileURLWithPath: location.path)
        if FileManager.default.fileExists(atPath: directURL.path) {
            return (directURL, false)
        }

        if let locId = location.id {
            try? database.markLocationMissing(locationId: locId, isMissing: true)
        }
        return nil
    }

    public static func fileAttributes(for url: URL) -> (size: Int64, mtimeMs: Int64) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let mtime = values?.contentModificationDate ?? Date()
        return (size, FolioTime.millis(from: mtime))
    }

    /// Imports a single PDF file off the main thread following Section 2.2 steps 2–7.
    public static func importSingleFile(
        url: URL,
        database: AppDatabase,
        settings: AppSettings
    ) async -> SingleImportResult {
        await Task.detached(priority: .userInitiated) {
            let start = CFAbsoluteTimeGetCurrent()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            let fileName = url.lastPathComponent
            guard url.pathExtension.lowercased() == "pdf" else {
                return SingleImportResult(url: url, status: .failed(fileName: fileName, reason: "Not a .pdf file"))
            }
            guard BookID.hasPDFHeader(at: url) else {
                return SingleImportResult(url: url, status: .failed(fileName: fileName, reason: "Unable to open this PDF: missing %PDF- header"))
            }

            let attrs = fileAttributes(for: url)
            guard attrs.size > 0 else {
                return SingleImportResult(url: url, status: .failed(fileName: fileName, reason: "Unable to open this PDF: file is empty"))
            }

            let bookId: String
            do {
                bookId = try BookID.compute(fileURL: url)
            } catch {
                return SingleImportResult(url: url, status: .failed(fileName: fileName, reason: "Unable to hash PDF: \(error.localizedDescription)"))
            }

            // Create security-scoped bookmark immediately while we have user-selected access
            let bookmarkData = createSecurityScopedBookmark(for: url)
            let now = FolioTime.nowMillis()
            let location = BookLocation(
                bookId: bookId,
                path: url.path,
                bookmarkData: bookmarkData,
                fileSize: attrs.size,
                fileMtime: attrs.mtimeMs,
                lastSeenAt: now,
                isMissing: false
            )

            // Fast check: if book already exists, avoid reparsing PDF metadata
            if let existing = try? database.fetchBook(id: bookId) {
                do {
                    let outcome = try database.importBook(existing, location: location, defaultSettings: settings)
                    let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                    PerfLogger.shared.record(metric: "perf.import_ms", valueMs: elapsedMs, detail: "duplicate \(fileName)")
                    switch outcome {
                    case .alreadyExists(let b):
                        return SingleImportResult(url: url, status: .alreadyInLibrary(b))
                    case .restored(let b):
                        return SingleImportResult(url: url, status: .restored(b))
                    case .inserted(let b):
                        return SingleImportResult(url: url, status: .imported(b))
                    }
                } catch {
                    return SingleImportResult(url: url, status: .failed(fileName: fileName, reason: error.localizedDescription))
                }
            }

            // Open with PDFKit to validate structure and extract metadata
            guard let pdfDoc = PDFDocument(url: url) else {
                return SingleImportResult(
                    url: url,
                    status: .failed(fileName: fileName, reason: "Unable to open this PDF: file is corrupted or invalid")
                )
            }

            let pageCount = pdfDoc.pageCount
            guard pageCount > 0 else {
                return SingleImportResult(
                    url: url,
                    status: .failed(fileName: fileName, reason: "Unable to open this PDF: document has 0 pages")
                )
            }

            let docAttrs = pdfDoc.documentAttributes ?? [:]
            let rawTitle = (docAttrs[PDFDocumentAttribute.titleAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : rawTitle

            let rawAuthor = (docAttrs[PDFDocumentAttribute.authorAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let author: String? = rawAuthor.isEmpty ? nil : rawAuthor

            let hasOutline = (!pdfDoc.isLocked) && ((pdfDoc.outlineRoot?.numberOfChildren ?? 0) > 0)
            let isScanned = pdfDoc.isLocked ? false : ScannedDetector.isScannedPDF(at: url)

            let book = Book(
                id: bookId,
                title: title,
                author: author,
                pageCount: pageCount,
                fileSize: attrs.size,
                isScanned: isScanned,
                hasOutline: hasOutline,
                addedAt: now,
                lastOpenedAt: nil,
                updatedAt: now,
                deletedAt: nil
            )

            do {
                let outcome = try database.importBook(book, location: location, defaultSettings: settings)
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                PerfLogger.shared.record(metric: "perf.import_ms", valueMs: elapsedMs, detail: "\(fileName) (\(pageCount)p)")

                // Trigger background cover generation (non-blocking) if unlocked
                if !pdfDoc.isLocked {
                    let coverURLCopy = url
                    let coverBookmark = bookmarkData
                    Task.detached(priority: .background) {
                        var scopedURL = coverURLCopy
                        var isStale = false
                        var scoped = false
                        if let bm = coverBookmark,
                           let resolved = try? URL(resolvingBookmarkData: bm, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                            scopedURL = resolved
                            scoped = resolved.startAccessingSecurityScopedResource()
                        }
                        defer { if scoped { scopedURL.stopAccessingSecurityScopedResource() } }
                        _ = CoverGenerator.generateCoverSync(for: scopedURL, bookId: bookId)
                    }
                }

                switch outcome {
                case .inserted(let b): return SingleImportResult(url: url, status: .imported(b))
                case .alreadyExists(let b): return SingleImportResult(url: url, status: .alreadyInLibrary(b))
                case .restored(let b): return SingleImportResult(url: url, status: .restored(b))
                }
            } catch {
                return SingleImportResult(url: url, status: .failed(fileName: fileName, reason: error.localizedDescription))
            }
        }.value
    }
}
