import AppKit
import Combine
import FolioCore
import Foundation
import SwiftUI

@MainActor
public final class AppState: ObservableObject {
    public let database: AppDatabase
    @Published public var settings: AppSettings
    @Published public var libraryItems: [LibraryBookItem] = []
    @Published public var recentlyRead: [LibraryBookItem] = []
    @Published public var searchQuery: String = "" {
        didSet { reloadLibrary() }
    }
    @Published public var sortOrder: LibrarySortOrder = .recentlyRead {
        didSet { reloadLibrary() }
    }
    @Published public var isGridView: Bool = true
    @Published public var activeBook: LibraryBookItem?
    @Published public var importProgress: ImportProgress?
    @Published public var toastMessage: String?
    @Published public var errorAlertMessage: String?
    @Published public var dbRecoveryBanner: String?
    @Published public var systemIsDark: Bool = false

    public let readerController: ReaderController

    private var importTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var appearanceObservation: NSKeyValueObservation?

    public var effectiveTheme: EffectiveTheme {
        settings.resolvedTheme(systemIsDark: systemIsDark)
    }

    public init() {
        let launchStart = CFAbsoluteTimeGetCurrent()
        let isUITest = ProcessInfo.processInfo.arguments.contains("-FolioUITestMode")
        let customDataDir = ProcessInfo.processInfo.environment["FOLIO_DATA_DIR"]

        let dbURL: URL
        if let customDataDir, !customDataDir.isEmpty {
            dbURL = URL(fileURLWithPath: customDataDir, isDirectory: true)
                .appendingPathComponent("library.sqlite")
        } else if isUITest {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("folio-uitest-\(UUID().uuidString)", isDirectory: true)
            dbURL = tmp.appendingPathComponent("library.sqlite")
        } else {
            dbURL = (try? AppDatabase.defaultDatabaseURL())
                ?? FileManager.default.temporaryDirectory.appendingPathComponent("folio-fallback.sqlite")
        }

        let openResult: DatabaseOpenResult
        if let res = try? AppDatabase.open(at: dbURL) {
            openResult = res
        } else {
            let mem = try! AppDatabase.inMemory()
            openResult = DatabaseOpenResult(database: mem, isReadOnlyRecovery: true, migrationErrorMessage: "Failed to open database at \(dbURL.path)")
        }

        self.database = openResult.database
        let loadedSettings = (try? openResult.database.readSettings()) ?? AppSettings()
        self.settings = loadedSettings
        ThumbnailCache.shared.updateLimit(megabytes: loadedSettings.cacheLimitMB)

        if openResult.isReadOnlyRecovery {
            let backupNote = openResult.backupPath.map { " Backup saved to \($0)." } ?? ""
            self.dbRecoveryBanner = "Database opened in read-only recovery mode: \(openResult.migrationErrorMessage ?? "migration failed").\(backupNote)"
        }

        self.readerController = ReaderController(database: openResult.database, settings: loadedSettings)
        self.readerController.onSettingsChanged = { [weak self] updated in
            self?.updateSettings(updated)
        }
        self.readerController.onProgressSaved = { [weak self] in
            self?.reloadLibrary()
        }
        self.readerController.onToast = { [weak self] msg in
            self?.showToast(msg)
        }
        self.readerController.onError = { [weak self] msg in
            self?.errorAlertMessage = msg
        }

        self.systemIsDark = Self.detectSystemDark()
        self.appearanceObservation = NSApp?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.systemIsDark = Self.detectSystemDark()
                self?.readerController.applyTheme(
                    self?.effectiveTheme ?? .light,
                    darkPageMode: self?.settings.darkPageMode ?? .invert
                )
            }
        }

        reloadLibrary()
        let libraryMs = (CFAbsoluteTimeGetCurrent() - launchStart) * 1000.0
        PerfLogger.shared.record(metric: "perf.library_ready_ms", valueMs: libraryMs, detail: "\(libraryItems.count) books")

        // Handle UI test / CLI auto-import environment variable
        if let testImport = ProcessInfo.processInfo.environment["FOLIO_TEST_IMPORT"], !testImport.isEmpty {
            let url = URL(fileURLWithPath: testImport)
            importURLs([url], openFirst: true)
        } else if loadedSettings.restoreSession, let lastId = loadedSettings.lastOpenBookId,
                  let item = libraryItems.first(where: { $0.id == lastId }) {
            openBook(item)
        }
    }

    private static func detectSystemDark() -> Bool {
        let best = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return best == .darkAqua
    }

    public func reloadLibrary() {
        let items = (try? database.fetchLibraryItems(searchQuery: searchQuery, sortOrder: sortOrder)) ?? []
        self.libraryItems = items
        self.recentlyRead = (try? database.fetchRecentlyRead(limit: 6)) ?? []
    }

    public func updateSettings(_ newSettings: AppSettings) {
        self.settings = newSettings
        try? database.saveSettings(newSettings)
        ThumbnailCache.shared.updateLimit(megabytes: newSettings.cacheLimitMB)
        readerController.updateAppSettings(newSettings, effectiveTheme: effectiveTheme)
    }

    public func cycleTheme() {
        let next = effectiveTheme.next
        var s = settings
        switch next {
        case .light: s.theme = .light
        case .sepia: s.theme = .sepia
        case .dark:  s.theme = .dark
        }
        updateSettings(s)
        if activeBook != nil && readerController.isImmersiveReading {
            readerController.revealOverlayToolbar()
        }
        showToast("Theme: \(next.rawValue.capitalized)")
    }

    public func openFilePanel() {
        let urls = ImportController.pickPDFFiles()
        guard !urls.isEmpty else { return }
        importURLs(urls, openFirst: urls.count == 1)
    }

    public func importFolderPanel() {
        guard let folderURL = ImportController.pickFolder() else { return }
        importURLs([folderURL], openFirst: false)
    }

    public func importURLs(_ urls: [URL], openFirst: Bool) {
        let db = self.database
        let currentSettings = self.settings

        importTask?.cancel()
        importTask = Task { [weak self] in
            guard let self else { return }
            let candidates = await Task.detached(priority: .userInitiated) {
                ImportController.collectCandidatePDFs(from: urls, database: db)
            }.value

            guard !candidates.isEmpty else {
                self.errorAlertMessage = "No valid PDF files were found."
                return
            }

            let showProgress = candidates.count > 1
            var firstBookId: String?
            var importedCount = 0
            var duplicateCount = 0
            var failures: [String] = []

            for (index, fileURL) in candidates.enumerated() {
                if Task.isCancelled { break }
                if showProgress {
                    self.importProgress = ImportProgress(
                        processed: index,
                        total: candidates.count,
                        currentFileName: fileURL.lastPathComponent
                    )
                }

                let res = await ImportController.importSingleFile(
                    url: fileURL,
                    database: db,
                    settings: currentSettings
                )

                switch res.status {
                case .imported(let book), .restored(let book):
                    importedCount += 1
                    if firstBookId == nil { firstBookId = book.id }
                case .alreadyInLibrary(let book):
                    duplicateCount += 1
                    if firstBookId == nil { firstBookId = book.id }
                    if candidates.count == 1 {
                        self.showToast("Already in library")
                    }
                case .failed(let name, let reason):
                    failures.append("\(name): \(reason)")
                }
            }

            self.importProgress = nil
            self.reloadLibrary()

            if !failures.isEmpty && importedCount == 0 && duplicateCount == 0 {
                self.errorAlertMessage = failures.joined(separator: "\n")
            } else if showProgress {
                self.showToast("Imported \(importedCount) book(s), \(duplicateCount) already in library")
            }

            if openFirst, let id = firstBookId,
               let item = self.libraryItems.first(where: { $0.id == id }) {
                self.openBook(item)
            }
        }
    }

    public func cancelImport() {
        importTask?.cancel()
        importTask = nil
        importProgress = nil
        reloadLibrary()
    }

    public func openBook(_ item: LibraryBookItem) {
        if activeBook?.id == item.id && readerController.isLoaded {
            return
        }
        readerController.closeCurrentBook()
        activeBook = item
        var updatedSettings = settings
        updatedSettings.lastOpenBookId = item.id
        settings = updatedSettings
        try? database.setSetting(.lastOpenBookId, value: item.id)

        readerController.openBook(
            item: item,
            effectiveTheme: effectiveTheme,
            darkPageMode: settings.darkPageMode,
            onMissingFile: { [weak self] in
                self?.locateMissingBook(item)
            },
            onOpenError: { [weak self] message in
                self?.activeBook = nil
                self?.errorAlertMessage = message
            }
        )
        reloadLibrary()
    }

    public func locateMissingBook(_ item: LibraryBookItem) {
        guard let chosenURL = ImportController.pickReplacementFile(for: item.book.title) else { return }
        let accessed = chosenURL.startAccessingSecurityScopedResource()
        defer { if accessed { chosenURL.stopAccessingSecurityScopedResource() } }

        guard let hash = try? BookID.compute(fileURL: chosenURL) else {
            errorAlertMessage = "Unable to read the selected PDF file."
            return
        }

        if hash != item.book.id {
            let alert = NSAlert()
            alert.messageText = "This is not the same book"
            alert.informativeText = "The selected PDF has a different content fingerprint than \"\(item.book.title)\". Would you like to import it as a new book instead?"
            alert.addButton(withTitle: "Import as New Book")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                importURLs([chosenURL], openFirst: true)
            }
            return
        }

        let bookmarkData = ImportController.createSecurityScopedBookmark(for: chosenURL)
        let attrs = ImportController.fileAttributes(for: chosenURL)
        let loc = BookLocation(
            bookId: item.book.id,
            path: chosenURL.path,
            bookmarkData: bookmarkData,
            fileSize: attrs.size,
            fileMtime: attrs.mtimeMs,
            lastSeenAt: FolioTime.nowMillis(),
            isMissing: false
        )
        _ = try? database.importBook(item.book, location: loc, defaultSettings: settings)
        reloadLibrary()
        if let refreshed = libraryItems.first(where: { $0.id == item.id }) {
            openBook(refreshed)
        }
    }

    public func removeBook(_ item: LibraryBookItem) {
        if activeBook?.id == item.id {
            returnToLibrary()
        }
        try? database.softDeleteBook(bookId: item.id)
        reloadLibrary()
    }

    public func updateBookMetadata(bookId: String, title: String, author: String?) {
        try? database.updateBookMetadata(bookId: bookId, title: title, author: author)
        reloadLibrary()
        if activeBook?.id == bookId,
           let refreshed = libraryItems.first(where: { $0.id == bookId }) {
            activeBook = refreshed
        }
        showToast("Book metadata updated")
    }

    // MARK: - Exports & JSON Exchange (Sections 2.7, 3.6, 4.7)

    public func exportCurrentBookMarkdown() {
        guard let book = readerController.currentBook ?? activeBook?.book else { return }
        do {
            if let url = try ExportController.exportMarkdown(
                book: book,
                database: database,
                pageLabels: readerController.pageLabelsDictionary()
            ) {
                showToast("Exported Markdown to \(url.lastPathComponent)")
            }
        } catch {
            errorAlertMessage = "Markdown export failed: \(error.localizedDescription)"
        }
    }

    public func exportCurrentBookAnnotatedPDF() {
        guard let book = readerController.currentBook ?? activeBook?.book,
              let sourceURL = readerController.resolvedFileURL else { return }
        do {
            if let result = try ExportController.exportAnnotatedPDF(
                book: book,
                sourceURL: sourceURL,
                password: readerController.currentUnlockedPassword(),
                database: database
            ) {
                showToast("Exported \(result.highlightsWritten) highlight(s) & \(result.bookmarksWritten) bookmark(s)")
            }
        } catch {
            errorAlertMessage = "Annotated PDF export failed: \(error.localizedDescription)"
        }
    }

    public func exportJSON(singleBook: Bool) {
        let targetBook = singleBook ? (readerController.currentBook ?? activeBook?.book) : nil
        do {
            if let url = try ExportController.exportJSON(database: database, book: targetBook) {
                showToast("Exported JSON to \(url.lastPathComponent)")
            }
        } catch {
            errorAlertMessage = "JSON export failed: \(error.localizedDescription)"
        }
    }

    public func importJSON() {
        do {
            if let importedBooks = try ExportController.importJSON(database: database) {
                reloadLibrary()
                if let activeId = readerController.currentBook?.id {
                    readerController.reloadAnnotationsFromDB(bookId: activeId)
                    readerController.syncHighlightAnnotations()
                    readerController.pdfView?.documentView?.needsDisplay = true
                }
                showToast("Imported annotations for \(importedBooks) book(s)")
            }
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    public func returnToLibrary() {
        readerController.prepareForReturnToLibrary()
        readerController.closeCurrentBook()
        activeBook = nil
        var s = settings
        s.lastOpenBookId = nil
        settings = s
        try? database.setSetting(.lastOpenBookId, value: Optional<String>.none)
        reloadLibrary()
    }

    public func flushOnQuitOrDeactivate() {
        readerController.flushProgressImmediately()
    }

    public func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }
}
