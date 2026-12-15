import Foundation
import GRDB

public struct DatabaseOpenResult: Sendable {
    public let database: AppDatabase
    public let isReadOnlyRecovery: Bool
    public let backupPath: String?
    public let migrationErrorMessage: String?

    public init(
        database: AppDatabase,
        isReadOnlyRecovery: Bool = false,
        backupPath: String? = nil,
        migrationErrorMessage: String? = nil
    ) {
        self.database = database
        self.isReadOnlyRecovery = isReadOnlyRecovery
        self.backupPath = backupPath
        self.migrationErrorMessage = migrationErrorMessage
    }
}

public final class AppDatabase: @unchecked Sendable {
    public let dbWriter: any DatabaseWriter
    public let isReadOnly: Bool
    public let databaseURL: URL?

    public init(dbWriter: any DatabaseWriter, isReadOnly: Bool = false, databaseURL: URL? = nil) {
        self.dbWriter = dbWriter
        self.isReadOnly = isReadOnly
        self.databaseURL = databaseURL
    }

    /// Standard macOS sandboxed database path (Section 3.3):
    /// `applicationSupportDirectory/Folio/library.sqlite`
    public static func defaultDatabaseURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("Folio", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.sqlite", isDirectory: false)
    }

    /// Opens an on-disk SQLite database using WAL mode, foreign keys ON, busy_timeout 5000.
    /// Per Section 2.13: if migration fails, backs up the original database as `library.sqlite.bak-<timestamp>`
    /// and opens in read-only mode.
    public static func open(at url: URL) throws -> DatabaseOpenResult {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5.0)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA journal_mode = WAL")
            }
        }

        let pool = try DatabasePool(path: url.path, configuration: config)
        do {
            try DatabaseMigrations.migrate(pool)
            return DatabaseOpenResult(database: AppDatabase(dbWriter: pool, isReadOnly: false, databaseURL: url))
        } catch {
            // Section 2.13: Back up original database and start in read-only mode.
            let backupPath = backupDatabaseFile(at: url)
            var roConfig = Configuration()
            roConfig.readonly = true
            roConfig.foreignKeysEnabled = true
            roConfig.busyMode = .timeout(5.0)
            let roQueue = try DatabaseQueue(path: url.path, configuration: roConfig)
            return DatabaseOpenResult(
                database: AppDatabase(dbWriter: roQueue, isReadOnly: true, databaseURL: url),
                isReadOnlyRecovery: true,
                backupPath: backupPath,
                migrationErrorMessage: error.localizedDescription
            )
        }
    }

    /// Creates an in-memory database migrated to v1 (ideal for unit tests).
    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(5.0)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
        }
        let queue = try DatabaseQueue(configuration: config)
        try DatabaseMigrations.migrate(queue)
        return AppDatabase(dbWriter: queue, isReadOnly: false)
    }

    private static func backupDatabaseFile(at url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let ts = formatter.string(from: Date())
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).bak-\(ts)")
        try? FileManager.default.copyItem(at: url, to: backupURL)
        return backupURL.path
    }

    /// Creates a self-contained SQLite backup via `VACUUM INTO` before any repair write.
    public func backupBeforeRepair(tag: String = "pre-highlight-repair") -> URL? {
        guard let url = databaseURL, !isReadOnly else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let ts = formatter.string(from: Date())
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).\(tag)-\(ts).bak")
        do {
            try dbWriter.writeWithoutTransaction { db in
                try db.execute(sql: "VACUUM INTO ?", arguments: [backupURL.path])
            }
            return backupURL
        } catch {
            try? FileManager.default.copyItem(at: url, to: backupURL)
            return FileManager.default.fileExists(atPath: backupURL.path) ? backupURL : nil
        }
    }

    // MARK: - Settings

    public func readSettings() throws -> AppSettings {
        try dbWriter.read { db in
            let rows = try SettingRecord.fetchAll(db)
            let map = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.value) })

            func decode<T: Decodable>(_ key: SettingKey, default defaultValue: T) -> T {
                guard let raw = map[key.rawValue], let data = raw.data(using: .utf8) else {
                    return defaultValue
                }
                return (try? JSONDecoder().decode(T.self, from: data)) ?? defaultValue
            }

            let deviceId: String = decode(.deviceId, default: FolioUUID.generate())
            let restoreSession: Bool = decode(.restoreSession, default: true)
            let uiLangRaw: String = decode(.uiLanguage, default: UILanguage.system.rawValue)
            let themeRaw: String = decode(.theme, default: ThemeSetting.system.rawValue)
            let darkModeRaw: String = decode(.darkPageMode, default: DarkPageMode.invert.rawValue)
            let darkPreserveImages: Bool = decode(.darkPreserveImages, default: true)
            let layoutRaw: String = decode(.defaultLayout, default: LayoutMode.continuous.rawValue)
            let zoomRaw: String = decode(.defaultZoom, default: ZoomMode.fitWidth.rawValue)
            let coverOffset: Bool = decode(.defaultCoverOffset, default: true)
            let autoCropScanned: Bool = decode(.autoCropScanned, default: true)
            let pageGapPt: Double = decode(.pageGapPt, default: 8.0)
            let pageTurnAnimation: Bool = decode(.pageTurnAnimation, default: true)
            let highlightColorRaw: String = decode(.defaultHighlightColor, default: HighlightColor.yellow.rawValue)
            let cacheLimitMB: Int = decode(.cacheLimitMB, default: 512)
            let prefetchPages: Int = decode(.prefetchPages, default: 2)
            let lastOpenBookId: String? = decode(.lastOpenBookId, default: nil)

            return AppSettings(
                deviceId: deviceId,
                restoreSession: restoreSession,
                uiLanguage: UILanguage(rawValue: uiLangRaw) ?? .system,
                theme: ThemeSetting(rawValue: themeRaw) ?? .system,
                darkPageMode: DarkPageMode(rawValue: darkModeRaw) ?? .invert,
                darkPreserveImages: darkPreserveImages,
                defaultLayout: LayoutMode(rawValue: layoutRaw) ?? .continuous,
                defaultZoom: ZoomMode(rawValue: zoomRaw) ?? .fitWidth,
                defaultCoverOffset: coverOffset,
                autoCropScanned: autoCropScanned,
                pageGapPt: pageGapPt,
                pageTurnAnimation: pageTurnAnimation,
                defaultHighlightColor: HighlightColor(rawValue: highlightColorRaw) ?? .yellow,
                cacheLimitMB: cacheLimitMB,
                prefetchPages: prefetchPages,
                lastOpenBookId: lastOpenBookId
            )
        }
    }

    public func setSetting<T: Encodable>(_ key: SettingKey, value: T) throws {
        guard !isReadOnly else { return }
        let data = try JSONEncoder().encode(value)
        let json = String(decoding: data, as: UTF8.self)
        try dbWriter.write { db in
            try SettingRecord(key: key.rawValue, value: json).save(db)
        }
    }

    public func saveSettings(_ settings: AppSettings) throws {
        guard !isReadOnly else { return }
        let encoder = JSONEncoder()
        func enc<T: Encodable>(_ v: T) throws -> String {
            String(decoding: try encoder.encode(v), as: UTF8.self)
        }
        try dbWriter.write { db in
            let pairs: [(SettingKey, String)] = [
                (.restoreSession, try enc(settings.restoreSession)),
                (.uiLanguage, try enc(settings.uiLanguage.rawValue)),
                (.theme, try enc(settings.theme.rawValue)),
                (.darkPageMode, try enc(settings.darkPageMode.rawValue)),
                (.darkPreserveImages, try enc(settings.darkPreserveImages)),
                (.defaultLayout, try enc(settings.defaultLayout.rawValue)),
                (.defaultZoom, try enc(settings.defaultZoom.rawValue)),
                (.defaultCoverOffset, try enc(settings.defaultCoverOffset)),
                (.autoCropScanned, try enc(settings.autoCropScanned)),
                (.pageGapPt, try enc(settings.pageGapPt)),
                (.pageTurnAnimation, try enc(settings.pageTurnAnimation)),
                (.defaultHighlightColor, try enc(settings.defaultHighlightColor.rawValue)),
                (.cacheLimitMB, try enc(settings.cacheLimitMB)),
                (.prefetchPages, try enc(settings.prefetchPages)),
                (.lastOpenBookId, try enc(settings.lastOpenBookId)),
            ]
            for (k, v) in pairs {
                try SettingRecord(key: k.rawValue, value: v).save(db)
            }
        }
    }

    public func addImportedFolderBookmark(_ folder: ImportedFolderBookmark) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            var folders: [ImportedFolderBookmark] = []
            if let rec = try SettingRecord.fetchOne(db, key: SettingKey.importedFolders.rawValue),
               let decoded = try? JSONDecoder().decode([ImportedFolderBookmark].self, from: Data(rec.value.utf8)) {
                folders = decoded
            }
            folders.removeAll { $0.path == folder.path }
            folders.append(folder)
            let data = try JSONEncoder().encode(folders)
            let json = String(decoding: data, as: UTF8.self)
            try SettingRecord(key: SettingKey.importedFolders.rawValue, value: json).save(db)
        }
    }

    public func fetchImportedFolderBookmarks() throws -> [ImportedFolderBookmark] {
        try dbWriter.read { db in
            guard let rec = try SettingRecord.fetchOne(db, key: SettingKey.importedFolders.rawValue),
                  let decoded = try? JSONDecoder().decode([ImportedFolderBookmark].self, from: Data(rec.value.utf8)) else {
                return []
            }
            return decoded
        }
    }

    // MARK: - Books & Locations

    public enum ImportBookOutcome: Equatable, Sendable {
        case inserted(Book)
        case alreadyExists(Book)
        case restored(Book)
    }

    /// Inserts or updates a book and its local file location per Section 2.2 & 3.3.
    /// - If `book_id` already exists and is active: updates/inserts `book_locations` and returns `.alreadyExists`.
    /// - If `book_id` was soft-deleted: clears `deleted_at`, updates location, and returns `.restored`.
    /// - Otherwise inserts book, location, and default `book_view_state`, returning `.inserted`.
    public func importBook(
        _ book: Book,
        location: BookLocation,
        defaultSettings: AppSettings? = nil
    ) throws -> ImportBookOutcome {
        let settings = try defaultSettings ?? readSettings()
        return try dbWriter.write { db in
            let now = FolioTime.nowMillis()
            if var existing = try BookRecord.fetchOne(db, key: book.id) {
                let wasDeleted = existing.deleted_at != nil
                if wasDeleted {
                    existing.deleted_at = nil
                    existing.updated_at = now
                    try existing.update(db)
                }
                try upsertLocation(location, in: db)
                return wasDeleted ? .restored(existing.toModel()) : .alreadyExists(existing.toModel())
            } else {
                let record = BookRecord(from: book)
                try record.insert(db)
                try upsertLocation(location, in: db)
                let initialCrop: CropMode = (settings.defaultZoom != .custom || (book.isScanned && settings.autoCropScanned)) ? .auto : .none
                let initialViewState = BookViewState(
                    bookId: book.id,
                    layoutMode: settings.defaultLayout,
                    coverOffset: settings.defaultCoverOffset,
                    zoomMode: settings.defaultZoom,
                    zoomScale: 1.0,
                    rotation: 0,
                    cropMode: initialCrop,
                    updatedAt: now
                )
                try BookViewStateRecord(from: initialViewState).save(db)
                return .inserted(record.toModel())
            }
        }
    }

    private func upsertLocation(_ location: BookLocation, in db: Database) throws {
        if var existing = try BookLocationRecord
            .filter(Column("book_id") == location.bookId && Column("path") == location.path)
            .fetchOne(db) {
            existing.bookmark_data = location.bookmarkData ?? existing.bookmark_data
            existing.file_size = location.fileSize
            existing.file_mtime = location.fileMtime
            existing.last_seen_at = location.lastSeenAt
            existing.is_missing = location.isMissing ? 1 : 0
            try existing.update(db)
        } else {
            var rec = BookLocationRecord(from: location)
            try rec.insert(db)
        }
    }

    public func fetchBook(id: String) throws -> Book? {
        try dbWriter.read { db in
            try BookRecord.fetchOne(db, key: id)?.toModel()
        }
    }

    public func fetchLocations(bookId: String) throws -> [BookLocation] {
        try dbWriter.read { db in
            try BookLocationRecord
                .filter(Column("book_id") == bookId)
                .order(Column("is_missing").asc, Column("last_seen_at").desc)
                .fetchAll(db)
                .map { $0.toModel() }
        }
    }

    public func updateLocationBookmark(locationId: Int64, bookmarkData: Data, path: String? = nil, fileSize: Int64? = nil, fileMtime: Int64? = nil) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            guard var rec = try BookLocationRecord.fetchOne(db, key: locationId) else { return }
            rec.bookmark_data = bookmarkData
            if let path { rec.path = path }
            if let fileSize { rec.file_size = fileSize }
            if let fileMtime { rec.file_mtime = fileMtime }
            rec.last_seen_at = FolioTime.nowMillis()
            rec.is_missing = 0
            try rec.update(db)
        }
    }

    public func markLocationMissing(locationId: Int64, isMissing: Bool = true) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            guard var rec = try BookLocationRecord.fetchOne(db, key: locationId) else { return }
            rec.is_missing = isMissing ? 1 : 0
            try rec.update(db)
        }
    }

    public func markBookOpened(bookId: String, at timestampMs: Int64 = FolioTime.nowMillis()) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE books SET last_opened_at = ?, updated_at = ? WHERE id = ?",
                arguments: [timestampMs, timestampMs, bookId]
            )
        }
    }

    public func updateBookMetadata(bookId: String, title: String, author: String?) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        let normTitle = title.folioNFC
        let normAuthor = author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : author?.folioNFC
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE books SET title = ?, author = ?, updated_at = ? WHERE id = ?",
                arguments: [normTitle, normAuthor, now, bookId]
            )
        }
    }

    public func softDeleteBook(bookId: String) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE books SET deleted_at = ?, updated_at = ? WHERE id = ?",
                arguments: [now, now, bookId]
            )
        }
    }

    /// Fetches all active (non-deleted) books with their primary location and reading progress,
    /// filtered by substring search (case-insensitive over title/author/file name) and sorted per Section 2.2.
    public func fetchLibraryItems(
        searchQuery: String = "",
        sortOrder: LibrarySortOrder = .recentlyRead
    ) throws -> [LibraryBookItem] {
        try dbWriter.read { db in
            let bookRecords = try BookRecord
                .filter(Column("deleted_at") == nil)
                .fetchAll(db)
            let locations = try BookLocationRecord
                .order(Column("is_missing").asc, Column("last_seen_at").desc)
                .fetchAll(db)
            let progresses = try ProgressRecord.fetchAll(db)

            var locByBook: [String: BookLocation] = [:]
            for loc in locations {
                if locByBook[loc.book_id] == nil {
                    locByBook[loc.book_id] = loc.toModel()
                }
            }
            let progByBook = Dictionary(uniqueKeysWithValues: progresses.map { ($0.book_id, $0.toModel()) })

            var items = bookRecords.map { rec in
                let b = rec.toModel()
                return LibraryBookItem(book: b, primaryLocation: locByBook[b.id], progress: progByBook[b.id])
            }

            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                items = items.filter { item in
                    if item.book.title.localizedCaseInsensitiveContains(trimmed) { return true }
                    if let author = item.book.author, author.localizedCaseInsensitiveContains(trimmed) { return true }
                    if let path = item.primaryLocation?.path {
                        let fileName = URL(fileURLWithPath: path).lastPathComponent
                        if fileName.localizedCaseInsensitiveContains(trimmed) { return true }
                    }
                    return false
                }
            }

            return sortLibraryItems(items, by: sortOrder)
        }
    }

    /// Top 6 recently opened books (Section 2.2 "Continue reading").
    public func fetchRecentlyRead(limit: Int = 6) throws -> [LibraryBookItem] {
        let all = try fetchLibraryItems(sortOrder: .recentlyRead)
        return Array(all.filter { $0.book.lastOpenedAt != nil }.prefix(limit))
    }

    private func sortLibraryItems(_ items: [LibraryBookItem], by order: LibrarySortOrder) -> [LibraryBookItem] {
        switch order {
        case .recentlyRead:
            return items.sorted { lhs, rhs in
                switch (lhs.book.lastOpenedAt, rhs.book.lastOpenedAt) {
                case let (l?, r?):
                    if l != r { return l > r }
                    return lhs.book.addedAt > rhs.book.addedAt
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.book.addedAt > rhs.book.addedAt
                }
            }
        case .title:
            return items.sorted {
                $0.book.title.localizedStandardCompare($1.book.title) == .orderedAscending
            }
        case .author:
            return items.sorted { lhs, rhs in
                let la = lhs.book.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let ra = rhs.book.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if la.isEmpty != ra.isEmpty { return !la.isEmpty }
                let cmp = la.localizedStandardCompare(ra)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.book.title.localizedStandardCompare(rhs.book.title) == .orderedAscending
            }
        case .dateAdded:
            return items.sorted { $0.book.addedAt > $1.book.addedAt }
        case .progress:
            return items.sorted { lhs, rhs in
                if lhs.progressFraction != rhs.progressFraction {
                    return lhs.progressFraction > rhs.progressFraction
                }
                return lhs.book.addedAt > rhs.book.addedAt
            }
        }
    }

    // MARK: - Progress & View State

    public func fetchProgress(bookId: String) throws -> ReadingProgress? {
        try dbWriter.read { db in
            try ProgressRecord.fetchOne(db, key: bookId)?.toModel()
        }
    }

    public func saveProgress(_ progress: ReadingProgress) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            try ProgressRecord(from: progress).save(db)
        }
    }

    public func fetchViewState(bookId: String) throws -> BookViewState? {
        try dbWriter.read { db in
            try BookViewStateRecord.fetchOne(db, key: bookId)?.toModel()
        }
    }

    public func saveViewState(_ state: BookViewState) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            try BookViewStateRecord(from: state).save(db)
        }
    }

    // MARK: - Bookmarks

    public func fetchBookmarks(bookId: String, includeDeleted: Bool = false) throws -> [Bookmark] {
        try dbWriter.read { db in
            var query = BookmarkRecord.filter(Column("book_id") == bookId)
            if !includeDeleted {
                query = query.filter(Column("deleted_at") == nil)
            }
            return try query
                .order(Column("page_index").asc, Column("created_at").asc)
                .fetchAll(db)
                .map { $0.toModel() }
        }
    }

    public func saveBookmark(_ bookmark: Bookmark) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            try BookmarkRecord(from: bookmark).save(db)
        }
    }

    /// Toggles bookmark on `pageIndex`: if an active bookmark exists on that page, soft-deletes it and returns nil;
    /// otherwise inserts a new bookmark with `defaultTitle` and returns it.
    @discardableResult
    public func toggleBookmark(bookId: String, pageIndex: Int, defaultTitle: String) throws -> Bookmark? {
        guard !isReadOnly else { return nil }
        return try dbWriter.write { db in
            let now = FolioTime.nowMillis()
            if var existing = try BookmarkRecord
                .filter(Column("book_id") == bookId && Column("page_index") == pageIndex && Column("deleted_at") == nil)
                .fetchOne(db) {
                existing.deleted_at = now
                existing.updated_at = now
                try existing.update(db)
                return nil
            } else {
                let bm = Bookmark(bookId: bookId, pageIndex: pageIndex, title: defaultTitle, createdAt: now, updatedAt: now)
                try BookmarkRecord(from: bm).insert(db)
                return bm
            }
        }
    }

    public func renameBookmark(id: String, title: String) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE bookmarks SET title = ?, updated_at = ? WHERE id = ?",
                arguments: [title.folioNFC, now, id]
            )
        }
    }

    public func softDeleteBookmark(id: String) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE bookmarks SET deleted_at = ?, updated_at = ? WHERE id = ?",
                arguments: [now, now, id]
            )
        }
    }

    // MARK: - Highlights & Notes

    public func fetchHighlights(bookId: String, includeDeleted: Bool = false) throws -> [Highlight] {
        try dbWriter.read { db in
            var query = HighlightRecord.filter(Column("book_id") == bookId)
            if !includeDeleted {
                query = query.filter(Column("deleted_at") == nil)
            }
            return try query
                .order(Column("page_index").asc, Column("created_at").asc)
                .fetchAll(db)
                .map { $0.toModel() }
        }
    }

    public func saveHighlight(_ highlight: Highlight) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            try HighlightRecord(from: highlight).save(db)
        }
    }

    public func fetchAllActiveHighlights() throws -> [Highlight] {
        try dbWriter.read { db in
            try HighlightRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("book_id").asc, Column("page_index").asc, Column("created_at").asc)
                .fetchAll(db)
                .map { $0.toModel() }
        }
    }

    /// Re-anchors a highlight's stored quads without altering Linux-compatible metadata
    /// (`id`, `selected_text`, `color`, `created_at`, `updated_at`, `deleted_at`).
    public func updateHighlightQuadsPreservingMetadata(id: String, quads: [Quad]) throws {
        guard !isReadOnly, !quads.isEmpty else { return }
        let rounded = quads.map { $0.roundedTo3Decimals() }
        let encoded = String(decoding: try JSONEncoder().encode(rounded), as: UTF8.self)
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE highlights SET quads = ? WHERE id = ?",
                arguments: [encoded, id]
            )
        }
    }

    /// Atomically merges overlapping highlights into a single surviving highlight row (Section 4.2 & 4.4):
    /// - Updates `survivorId` with the union `quads`, `selected_text`, `color`, and `updated_at = now`.
    /// - Preserves the survivor's note; appends any non-empty notes from `absorbIds` separated by a blank
    ///   line (capped at `Note.maxLength`) BEFORE soft-deleting absorbed rows and their notes.
    /// - Soft-deletes all `absorbIds` (tombstones preserved for sync; never hard-deleted).
    public func mergeHighlights(
        survivorId: String,
        mergedQuads: [Quad],
        mergedSelectedText: String,
        color: HighlightColor,
        absorbIds: [String],
        now: Int64 = FolioTime.nowMillis()
    ) throws {
        guard !isReadOnly, !mergedQuads.isEmpty else { return }
        let rounded = mergedQuads.map { $0.roundedTo3Decimals() }
        let encodedQuads = String(decoding: try JSONEncoder().encode(rounded), as: UTF8.self)
        let normalizedText = mergedSelectedText.folioNFC
        let uniqueAbsorbIds = absorbIds.filter { $0 != survivorId }

        try dbWriter.write { db in
            guard let survivorRow = try HighlightRecord.fetchOne(db, key: survivorId) else { return }

            // 1. Update survivor geometry, text, color, timestamp
            try db.execute(
                sql: "UPDATE highlights SET quads = ?, selected_text = ?, color = ?, updated_at = ? WHERE id = ?",
                arguments: [encodedQuads, normalizedText, color.rawValue, now, survivorId]
            )

            // 2. Collect non-empty active notes from survivor and absorbed highlights (oldest first)
            var survivorNote = try NoteRecord
                .filter(Column("highlight_id") == survivorId)
                .fetchOne(db)

            var absorbedBodies: [String] = []
            if !uniqueAbsorbIds.isEmpty {
                let absorbedNotes = try NoteRecord
                    .filter(uniqueAbsorbIds.contains(Column("highlight_id")) && Column("deleted_at") == nil)
                    .order(Column("created_at").asc, Column("id").asc)
                    .fetchAll(db)
                for n in absorbedNotes {
                    let trimmed = n.body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        absorbedBodies.append(n.body)
                    }
                }
            }

            if !absorbedBodies.isEmpty {
                var parts: [String] = []
                if let existing = survivorNote, existing.deleted_at == nil {
                    let trimmed = existing.body.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        parts.append(existing.body)
                    }
                }
                for body in absorbedBodies where !parts.contains(body) {
                    parts.append(body)
                }
                let combined = String(parts.joined(separator: "\n\n").folioNFC.prefix(Note.maxLength))
                if var existing = survivorNote {
                    existing.body = combined
                    existing.updated_at = now
                    existing.deleted_at = nil
                    try existing.update(db)
                    survivorNote = existing
                } else {
                    let newNote = Note(
                        highlightId: survivorId,
                        bookId: survivorRow.book_id,
                        body: combined,
                        createdAt: now,
                        updatedAt: now
                    )
                    try NoteRecord(from: newNote).insert(db)
                }
            }

            // 3. Soft-delete absorbed highlights and cascade soft-delete to their notes
            for absorbedId in uniqueAbsorbIds {
                try db.execute(
                    sql: "UPDATE highlights SET deleted_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL",
                    arguments: [now, now, absorbedId]
                )
                try db.execute(
                    sql: "UPDATE notes SET deleted_at = ?, updated_at = ? WHERE highlight_id = ? AND deleted_at IS NULL",
                    arguments: [now, now, absorbedId]
                )
            }
        }
    }

    public func updateHighlightColor(id: String, color: HighlightColor) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE highlights SET color = ?, updated_at = ? WHERE id = ?",
                arguments: [color.rawValue, now, id]
            )
        }
    }

    /// Section 3.3: Soft-deleting a highlight MUST also set `deleted_at` and `updated_at` on its attached note.
    public func softDeleteHighlight(id: String) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE highlights SET deleted_at = ?, updated_at = ? WHERE id = ?",
                arguments: [now, now, id]
            )
            try db.execute(
                sql: "UPDATE notes SET deleted_at = ?, updated_at = ? WHERE highlight_id = ? AND deleted_at IS NULL",
                arguments: [now, now, id]
            )
        }
    }

    public func fetchNotes(bookId: String, includeDeleted: Bool = false) throws -> [Note] {
        try dbWriter.read { db in
            var query = NoteRecord.filter(Column("book_id") == bookId)
            if !includeDeleted {
                query = query.filter(Column("deleted_at") == nil)
            }
            return try query.fetchAll(db).map { $0.toModel() }
        }
    }

    public func saveNote(_ note: Note) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            // One note per highlight (UNIQUE highlight_id): update existing row if present for same highlight
            if var existing = try NoteRecord
                .filter(Column("highlight_id") == note.highlightId)
                .fetchOne(db) {
                existing.body = note.body.folioNFC
                existing.updated_at = note.updatedAt
                existing.deleted_at = note.deletedAt
                try existing.update(db)
            } else {
                try NoteRecord(from: note).insert(db)
            }
        }
    }

    public func softDeleteNote(id: String) throws {
        guard !isReadOnly else { return }
        let now = FolioTime.nowMillis()
        try dbWriter.write { db in
            try db.execute(
                sql: "UPDATE notes SET deleted_at = ?, updated_at = ? WHERE id = ?",
                arguments: [now, now, id]
            )
        }
    }

    // MARK: - JSON Export / Import (Section 3.6)

    public func exportJSON(
        bookId: String? = nil,
        appVersion: String = "1.0.0",
        exportedAt: Int64 = FolioTime.nowMillis()
    ) throws -> FolioExchangeDocument {
        let settings = try readSettings()
        return try dbWriter.read { db in
            let books: [BookRecord]
            if let bookId {
                books = try BookRecord.filter(Column("id") == bookId).fetchAll(db)
            } else {
                books = try BookRecord.order(Column("added_at").asc).fetchAll(db)
            }

            var payloads: [FolioExchangeDocument.BookPayload] = []
            for b in books {
                let progress = try ProgressRecord.fetchOne(db, key: b.id)?.toModel()
                let viewState = try BookViewStateRecord.fetchOne(db, key: b.id)?.toModel()
                let bookmarks = try BookmarkRecord
                    .filter(Column("book_id") == b.id)
                    .order(Column("page_index").asc, Column("created_at").asc)
                    .fetchAll(db)
                    .map { $0.toModel() }
                let highlights = try HighlightRecord
                    .filter(Column("book_id") == b.id)
                    .order(Column("page_index").asc, Column("created_at").asc)
                    .fetchAll(db)
                    .map { $0.toModel() }
                let notes = try NoteRecord
                    .filter(Column("book_id") == b.id)
                    .fetchAll(db)
                    .map { $0.toModel() }
                let notesByHighlight = Dictionary(uniqueKeysWithValues: notes.map { ($0.highlightId, $0) })

                let bmPayloads = bookmarks.map {
                    FolioExchangeDocument.BookmarkPayload(
                        id: $0.id,
                        pageIndex: $0.pageIndex,
                        title: $0.title,
                        createdAt: $0.createdAt,
                        updatedAt: $0.updatedAt,
                        deletedAt: $0.deletedAt
                    )
                }

                let hlPayloads = highlights.map { hl in
                    let notePayload = notesByHighlight[hl.id].map {
                        FolioExchangeDocument.NotePayload(
                            id: $0.id,
                            body: $0.body,
                            createdAt: $0.createdAt,
                            updatedAt: $0.updatedAt,
                            deletedAt: $0.deletedAt
                        )
                    }
                    return FolioExchangeDocument.HighlightPayload(
                        id: hl.id,
                        pageIndex: hl.pageIndex,
                        quads: hl.quads,
                        selectedText: hl.selectedText,
                        color: hl.color,
                        createdAt: hl.createdAt,
                        updatedAt: hl.updatedAt,
                        deletedAt: hl.deletedAt,
                        note: notePayload
                    )
                }

                let progPayload = progress.map {
                    FolioExchangeDocument.ProgressPayload(
                        pageIndex: $0.pageIndex,
                        offsetInPage: $0.offsetInPage,
                        fraction: $0.fraction,
                        deviceId: $0.deviceId,
                        updatedAt: $0.updatedAt
                    )
                }

                let vsPayload = viewState.map {
                    FolioExchangeDocument.ViewStatePayload(
                        layoutMode: $0.layoutMode,
                        coverOffset: $0.coverOffset,
                        zoomMode: $0.zoomMode,
                        zoomScale: $0.zoomScale,
                        rotation: $0.rotation,
                        cropMode: $0.cropMode,
                        cropOdd: $0.cropOdd,
                        cropEven: $0.cropEven,
                        updatedAt: $0.updatedAt
                    )
                }

                payloads.append(
                    FolioExchangeDocument.BookPayload(
                        bookId: b.id,
                        title: b.title,
                        author: b.author,
                        pageCount: b.page_count,
                        fileSize: b.file_size,
                        isScanned: b.is_scanned != 0,
                        addedAt: b.added_at,
                        updatedAt: b.updated_at,
                        deletedAt: b.deleted_at,
                        progress: progPayload,
                        viewState: vsPayload,
                        bookmarks: bmPayloads,
                        highlights: hlPayloads
                    )
                )
            }

            return FolioExchangeDocument(
                exportedAt: exportedAt,
                app: .init(name: "Folio", platform: "macos", version: appVersion),
                deviceId: settings.deviceId,
                books: payloads
            )
        }
    }

    public func importJSON(_ document: FolioExchangeDocument) throws {
        guard !isReadOnly else { return }
        try dbWriter.write { db in
            for bp in document.books {
                let incomingBook = Book(
                    id: bp.bookId,
                    title: bp.title,
                    author: bp.author,
                    pageCount: bp.pageCount,
                    fileSize: bp.fileSize,
                    isScanned: bp.isScanned,
                    hasOutline: false,
                    addedAt: bp.addedAt,
                    lastOpenedAt: nil,
                    updatedAt: bp.updatedAt,
                    deletedAt: bp.deletedAt
                )

                if let existing = try BookRecord.fetchOne(db, key: bp.bookId) {
                    if MergeConflict.incomingWins(
                        localUpdatedAt: existing.updated_at,
                        localId: existing.id,
                        incomingUpdatedAt: bp.updatedAt,
                        incomingId: bp.bookId
                    ) {
                        var updated = BookRecord(from: incomingBook)
                        updated.has_outline = existing.has_outline
                        updated.last_opened_at = existing.last_opened_at
                        try updated.update(db)
                    }
                } else {
                    try BookRecord(from: incomingBook).insert(db)
                }

                if let pp = bp.progress {
                    let incomingProg = ReadingProgress(
                        bookId: bp.bookId,
                        pageIndex: pp.pageIndex,
                        offsetInPage: pp.offsetInPage,
                        fraction: pp.fraction,
                        deviceId: pp.deviceId,
                        updatedAt: pp.updatedAt
                    )
                    if let existing = try ProgressRecord.fetchOne(db, key: bp.bookId) {
                        if pp.updatedAt > existing.updated_at {
                            try ProgressRecord(from: incomingProg).save(db)
                        }
                    } else {
                        try ProgressRecord(from: incomingProg).insert(db)
                    }
                }

                if let vsp = bp.viewState {
                    let incomingVS = BookViewState(
                        bookId: bp.bookId,
                        layoutMode: vsp.layoutMode,
                        coverOffset: vsp.coverOffset,
                        zoomMode: vsp.zoomMode,
                        zoomScale: vsp.zoomScale,
                        rotation: vsp.rotation,
                        cropMode: vsp.cropMode,
                        cropOdd: vsp.cropOdd,
                        cropEven: vsp.cropEven,
                        updatedAt: vsp.updatedAt
                    )
                    if let existing = try BookViewStateRecord.fetchOne(db, key: bp.bookId) {
                        if vsp.updatedAt > existing.updated_at {
                            try BookViewStateRecord(from: incomingVS).save(db)
                        }
                    } else {
                        try BookViewStateRecord(from: incomingVS).insert(db)
                    }
                }

                for bm in bp.bookmarks {
                    let incoming = Bookmark(
                        id: bm.id,
                        bookId: bp.bookId,
                        pageIndex: bm.pageIndex,
                        title: bm.title,
                        createdAt: bm.createdAt,
                        updatedAt: bm.updatedAt,
                        deletedAt: bm.deletedAt
                    )
                    if let existing = try BookmarkRecord.fetchOne(db, key: bm.id) {
                        if MergeConflict.incomingWins(
                            localUpdatedAt: existing.updated_at,
                            localId: existing.id,
                            incomingUpdatedAt: bm.updatedAt,
                            incomingId: bm.id
                        ) {
                            try BookmarkRecord(from: incoming).save(db)
                        }
                    } else {
                        try BookmarkRecord(from: incoming).insert(db)
                    }
                }

                for hl in bp.highlights {
                    let incoming = Highlight(
                        id: hl.id,
                        bookId: bp.bookId,
                        pageIndex: hl.pageIndex,
                        quads: hl.quads,
                        selectedText: hl.selectedText,
                        color: hl.color,
                        createdAt: hl.createdAt,
                        updatedAt: hl.updatedAt,
                        deletedAt: hl.deletedAt
                    )
                    if let existing = try HighlightRecord.fetchOne(db, key: hl.id) {
                        if MergeConflict.incomingWins(
                            localUpdatedAt: existing.updated_at,
                            localId: existing.id,
                            incomingUpdatedAt: hl.updatedAt,
                            incomingId: hl.id
                        ) {
                            try HighlightRecord(from: incoming).save(db)
                        }
                    } else {
                        try HighlightRecord(from: incoming).insert(db)
                    }

                    if let np = hl.note {
                        let incomingNote = Note(
                            id: np.id,
                            highlightId: hl.id,
                            bookId: bp.bookId,
                            body: np.body,
                            createdAt: np.createdAt,
                            updatedAt: np.updatedAt,
                            deletedAt: np.deletedAt
                        )
                        if let existing = try NoteRecord.fetchOne(db, key: np.id)
                            ?? NoteRecord.filter(Column("highlight_id") == hl.id).fetchOne(db) {
                            if MergeConflict.incomingWins(
                                localUpdatedAt: existing.updated_at,
                                localId: existing.id,
                                incomingUpdatedAt: np.updatedAt,
                                incomingId: np.id
                            ) {
                                // Replace if id changed for same highlight_id
                                if existing.id != np.id {
                                    try existing.delete(db)
                                }
                                try NoteRecord(from: incomingNote).save(db)
                            }
                        } else {
                            try NoteRecord(from: incomingNote).insert(db)
                        }
                    }
                }
            }
        }
    }
}
