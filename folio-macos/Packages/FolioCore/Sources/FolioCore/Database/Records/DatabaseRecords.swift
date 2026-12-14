import Foundation
import GRDB

public struct BookRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "books"

    public var id: String
    public var title: String
    public var author: String?
    public var page_count: Int
    public var file_size: Int64
    public var is_scanned: Int
    public var has_outline: Int
    public var added_at: Int64
    public var last_opened_at: Int64?
    public var updated_at: Int64
    public var deleted_at: Int64?

    public init(from book: Book) {
        self.id = book.id
        self.title = book.title.folioNFC
        self.author = book.author?.folioNFC
        self.page_count = book.pageCount
        self.file_size = book.fileSize
        self.is_scanned = book.isScanned ? 1 : 0
        self.has_outline = book.hasOutline ? 1 : 0
        self.added_at = book.addedAt
        self.last_opened_at = book.lastOpenedAt
        self.updated_at = book.updatedAt
        self.deleted_at = book.deletedAt
    }

    public func toModel() -> Book {
        Book(
            id: id,
            title: title,
            author: author,
            pageCount: page_count,
            fileSize: file_size,
            isScanned: is_scanned != 0,
            hasOutline: has_outline != 0,
            addedAt: added_at,
            lastOpenedAt: last_opened_at,
            updatedAt: updated_at,
            deletedAt: deleted_at
        )
    }
}

public struct BookLocationRecord: Codable, FetchableRecord, MutablePersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "book_locations"

    public var id: Int64?
    public var book_id: String
    public var path: String
    public var bookmark_data: Data?
    public var file_size: Int64
    public var file_mtime: Int64
    public var last_seen_at: Int64
    public var is_missing: Int

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public init(from loc: BookLocation) {
        self.id = loc.id
        self.book_id = loc.bookId
        self.path = loc.path
        self.bookmark_data = loc.bookmarkData
        self.file_size = loc.fileSize
        self.file_mtime = loc.fileMtime
        self.last_seen_at = loc.lastSeenAt
        self.is_missing = loc.isMissing ? 1 : 0
    }

    public func toModel() -> BookLocation {
        BookLocation(
            id: id,
            bookId: book_id,
            path: path,
            bookmarkData: bookmark_data,
            fileSize: file_size,
            fileMtime: file_mtime,
            lastSeenAt: last_seen_at,
            isMissing: is_missing != 0
        )
    }
}

public struct ProgressRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "progress"

    public var book_id: String
    public var page_index: Int
    public var offset_in_page: Double
    public var fraction: Double
    public var device_id: String
    public var updated_at: Int64

    public init(from progress: ReadingProgress) {
        self.book_id = progress.bookId
        self.page_index = progress.pageIndex
        self.offset_in_page = ReadingProgress.clampOffset(progress.offsetInPage)
        self.fraction = min(max(progress.fraction, 0.0), 1.0)
        self.device_id = progress.deviceId
        self.updated_at = progress.updatedAt
    }

    public func toModel() -> ReadingProgress {
        ReadingProgress(
            bookId: book_id,
            pageIndex: page_index,
            offsetInPage: offset_in_page,
            fraction: fraction,
            deviceId: device_id,
            updatedAt: updated_at
        )
    }
}

public struct BookViewStateRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "book_view_state"

    public var book_id: String
    public var layout_mode: String
    public var cover_offset: Int
    public var zoom_mode: String
    public var zoom_scale: Double
    public var rotation: Int
    public var crop_mode: String
    public var crop_odd: String?
    public var crop_even: String?
    public var updated_at: Int64

    public init(from state: BookViewState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.book_id = state.bookId
        self.layout_mode = state.layoutMode.rawValue
        self.cover_offset = state.coverOffset ? 1 : 0
        self.zoom_mode = state.zoomMode.rawValue
        self.zoom_scale = ZoomSteps.clamp(state.zoomScale)
        self.rotation = BookViewState.normalizeRotation(state.rotation)
        self.crop_mode = state.cropMode.rawValue
        self.crop_odd = try state.cropOdd.map {
            String(decoding: try encoder.encode($0.roundedTo3Decimals()), as: UTF8.self)
        }
        self.crop_even = try state.cropEven.map {
            String(decoding: try encoder.encode($0.roundedTo3Decimals()), as: UTF8.self)
        }
        self.updated_at = state.updatedAt
    }

    public func toModel() -> BookViewState {
        let decoder = JSONDecoder()
        let odd = crop_odd.flatMap { try? decoder.decode(CropRect.self, from: Data($0.utf8)) }
        let even = crop_even.flatMap { try? decoder.decode(CropRect.self, from: Data($0.utf8)) }
        return BookViewState(
            bookId: book_id,
            layoutMode: LayoutMode(rawValue: layout_mode) ?? .continuous,
            coverOffset: cover_offset != 0,
            zoomMode: ZoomMode(rawValue: zoom_mode) ?? .fitWidth,
            zoomScale: zoom_scale,
            rotation: rotation,
            cropMode: CropMode(rawValue: crop_mode) ?? .none,
            cropOdd: odd,
            cropEven: even,
            updatedAt: updated_at
        )
    }
}

public struct BookmarkRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "bookmarks"

    public var id: String
    public var book_id: String
    public var page_index: Int
    public var title: String
    public var created_at: Int64
    public var updated_at: Int64
    public var deleted_at: Int64?

    public init(from bookmark: Bookmark) {
        self.id = bookmark.id
        self.book_id = bookmark.bookId
        self.page_index = bookmark.pageIndex
        self.title = bookmark.title.folioNFC
        self.created_at = bookmark.createdAt
        self.updated_at = bookmark.updatedAt
        self.deleted_at = bookmark.deletedAt
    }

    public func toModel() -> Bookmark {
        Bookmark(
            id: id,
            bookId: book_id,
            pageIndex: page_index,
            title: title,
            createdAt: created_at,
            updatedAt: updated_at,
            deletedAt: deleted_at
        )
    }
}

public struct HighlightRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "highlights"

    public var id: String
    public var book_id: String
    public var page_index: Int
    public var quads: String
    public var selected_text: String
    public var color: String
    public var created_at: Int64
    public var updated_at: Int64
    public var deleted_at: Int64?

    public init(from highlight: Highlight) throws {
        let encoder = JSONEncoder()
        self.id = highlight.id
        self.book_id = highlight.bookId
        self.page_index = highlight.pageIndex
        self.quads = String(decoding: try encoder.encode(highlight.quads.map { $0.roundedTo3Decimals() }), as: UTF8.self)
        self.selected_text = highlight.selectedText.folioNFC
        self.color = highlight.color.rawValue
        self.created_at = highlight.createdAt
        self.updated_at = highlight.updatedAt
        self.deleted_at = highlight.deletedAt
    }

    public func toModel() -> Highlight {
        let decodedQuads = (try? JSONDecoder().decode([Quad].self, from: Data(quads.utf8))) ?? []
        return Highlight(
            id: id,
            bookId: book_id,
            pageIndex: page_index,
            quads: decodedQuads,
            selectedText: selected_text,
            color: HighlightColor(rawValue: color) ?? .yellow,
            createdAt: created_at,
            updatedAt: updated_at,
            deletedAt: deleted_at
        )
    }
}

public struct NoteRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "notes"

    public var id: String
    public var highlight_id: String
    public var book_id: String
    public var body: String
    public var created_at: Int64
    public var updated_at: Int64
    public var deleted_at: Int64?

    public init(from note: Note) {
        self.id = note.id
        self.highlight_id = note.highlightId
        self.book_id = note.bookId
        self.body = note.body.folioNFC
        self.created_at = note.createdAt
        self.updated_at = note.updatedAt
        self.deleted_at = note.deletedAt
    }

    public func toModel() -> Note {
        Note(
            id: id,
            highlightId: highlight_id,
            bookId: book_id,
            body: body,
            createdAt: created_at,
            updatedAt: updated_at,
            deletedAt: deleted_at
        )
    }
}

public struct SettingRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "settings"

    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct PageTextRecord: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    public static let databaseTableName = "page_text"

    public var book_id: String
    public var page_index: Int
    public var source: String
    public var text: String
    public var words: String?
    public var created_at: Int64
}
