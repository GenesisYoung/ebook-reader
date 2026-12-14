import Foundation

public enum JSONExchangeError: Error, LocalizedError, Equatable, Sendable {
    case invalidFormat(String)
    case unsupportedFutureVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidFormat(let fmt):
            return "Unrecognized Folio export format: \(fmt)"
        case .unsupportedFutureVersion(let ver):
            return "Please update the app (unsupported export format version \(ver))"
        }
    }
}

/// Section 3.6 `.folio.json` wire format.
public struct FolioExchangeDocument: Codable, Equatable, Sendable {
    public static let expectedFormat = "folio-annotations"
    public static let supportedVersion = 1

    public struct AppInfo: Codable, Equatable, Sendable {
        public var name: String
        public var platform: String
        public var version: String

        public init(name: String = "Folio", platform: String = "macos", version: String = "1.0.0") {
            self.name = name
            self.platform = platform
            self.version = version
        }
    }

    public struct ProgressPayload: Codable, Equatable, Sendable {
        public var pageIndex: Int
        public var offsetInPage: Double
        public var fraction: Double
        public var deviceId: String
        public var updatedAt: Int64

        enum CodingKeys: String, CodingKey {
            case pageIndex = "page_index"
            case offsetInPage = "offset_in_page"
            case fraction
            case deviceId = "device_id"
            case updatedAt = "updated_at"
        }

        public init(pageIndex: Int, offsetInPage: Double, fraction: Double, deviceId: String, updatedAt: Int64) {
            self.pageIndex = pageIndex
            self.offsetInPage = offsetInPage
            self.fraction = fraction
            self.deviceId = deviceId
            self.updatedAt = updatedAt
        }
    }

    public struct ViewStatePayload: Codable, Equatable, Sendable {
        public var layoutMode: LayoutMode
        public var coverOffset: Bool
        public var zoomMode: ZoomMode
        public var zoomScale: Double
        public var rotation: Int
        public var cropMode: CropMode
        public var cropOdd: CropRect?
        public var cropEven: CropRect?
        public var updatedAt: Int64

        enum CodingKeys: String, CodingKey {
            case layoutMode = "layout_mode"
            case coverOffset = "cover_offset"
            case zoomMode = "zoom_mode"
            case zoomScale = "zoom_scale"
            case rotation
            case cropMode = "crop_mode"
            case cropOdd = "crop_odd"
            case cropEven = "crop_even"
            case updatedAt = "updated_at"
        }

        public init(
            layoutMode: LayoutMode,
            coverOffset: Bool,
            zoomMode: ZoomMode,
            zoomScale: Double,
            rotation: Int,
            cropMode: CropMode,
            cropOdd: CropRect?,
            cropEven: CropRect?,
            updatedAt: Int64
        ) {
            self.layoutMode = layoutMode
            self.coverOffset = coverOffset
            self.zoomMode = zoomMode
            self.zoomScale = zoomScale
            self.rotation = rotation
            self.cropMode = cropMode
            self.cropOdd = cropOdd?.roundedTo3Decimals()
            self.cropEven = cropEven?.roundedTo3Decimals()
            self.updatedAt = updatedAt
        }
    }

    public struct BookmarkPayload: Codable, Equatable, Sendable {
        public var id: String
        public var pageIndex: Int
        public var title: String
        public var createdAt: Int64
        public var updatedAt: Int64
        public var deletedAt: Int64?

        enum CodingKeys: String, CodingKey {
            case id
            case pageIndex = "page_index"
            case title
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case deletedAt = "deleted_at"
        }

        public init(id: String, pageIndex: Int, title: String, createdAt: Int64, updatedAt: Int64, deletedAt: Int64?) {
            self.id = id
            self.pageIndex = pageIndex
            self.title = title
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.deletedAt = deletedAt
        }
    }

    public struct NotePayload: Codable, Equatable, Sendable {
        public var id: String
        public var body: String
        public var createdAt: Int64
        public var updatedAt: Int64
        public var deletedAt: Int64?

        enum CodingKeys: String, CodingKey {
            case id, body
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case deletedAt = "deleted_at"
        }

        public init(id: String, body: String, createdAt: Int64, updatedAt: Int64, deletedAt: Int64?) {
            self.id = id
            self.body = body
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.deletedAt = deletedAt
        }
    }

    public struct HighlightPayload: Codable, Equatable, Sendable {
        public var id: String
        public var pageIndex: Int
        public var quads: [Quad]
        public var selectedText: String
        public var color: HighlightColor
        public var createdAt: Int64
        public var updatedAt: Int64
        public var deletedAt: Int64?
        public var note: NotePayload?

        enum CodingKeys: String, CodingKey {
            case id
            case pageIndex = "page_index"
            case quads
            case selectedText = "selected_text"
            case color
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case deletedAt = "deleted_at"
            case note
        }

        public init(
            id: String,
            pageIndex: Int,
            quads: [Quad],
            selectedText: String,
            color: HighlightColor,
            createdAt: Int64,
            updatedAt: Int64,
            deletedAt: Int64?,
            note: NotePayload?
        ) {
            self.id = id
            self.pageIndex = pageIndex
            self.quads = quads.map { $0.roundedTo3Decimals() }
            self.selectedText = selectedText
            self.color = color
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.deletedAt = deletedAt
            self.note = note
        }
    }

    public struct BookPayload: Codable, Equatable, Sendable {
        public var bookId: String
        public var title: String
        public var author: String?
        public var pageCount: Int
        public var fileSize: Int64
        public var isScanned: Bool
        public var addedAt: Int64
        public var updatedAt: Int64
        public var deletedAt: Int64?
        public var progress: ProgressPayload?
        public var viewState: ViewStatePayload?
        public var bookmarks: [BookmarkPayload]
        public var highlights: [HighlightPayload]

        enum CodingKeys: String, CodingKey {
            case bookId = "book_id"
            case title, author
            case pageCount = "page_count"
            case fileSize = "file_size"
            case isScanned = "is_scanned"
            case addedAt = "added_at"
            case updatedAt = "updated_at"
            case deletedAt = "deleted_at"
            case progress
            case viewState = "view_state"
            case bookmarks
            case highlights
        }

        public init(
            bookId: String,
            title: String,
            author: String?,
            pageCount: Int,
            fileSize: Int64,
            isScanned: Bool,
            addedAt: Int64,
            updatedAt: Int64,
            deletedAt: Int64?,
            progress: ProgressPayload?,
            viewState: ViewStatePayload?,
            bookmarks: [BookmarkPayload],
            highlights: [HighlightPayload]
        ) {
            self.bookId = bookId
            self.title = title
            self.author = author
            self.pageCount = pageCount
            self.fileSize = fileSize
            self.isScanned = isScanned
            self.addedAt = addedAt
            self.updatedAt = updatedAt
            self.deletedAt = deletedAt
            self.progress = progress
            self.viewState = viewState
            self.bookmarks = bookmarks
            self.highlights = highlights
        }
    }

    public var format: String
    public var version: Int
    public var exportedAt: Int64
    public var app: AppInfo
    public var deviceId: String
    public var books: [BookPayload]

    enum CodingKeys: String, CodingKey {
        case format, version
        case exportedAt = "exported_at"
        case app
        case deviceId = "device_id"
        case books
    }

    public init(
        format: String = expectedFormat,
        version: Int = supportedVersion,
        exportedAt: Int64 = FolioTime.nowMillis(),
        app: AppInfo = AppInfo(),
        deviceId: String,
        books: [BookPayload]
    ) {
        self.format = format
        self.version = version
        self.exportedAt = exportedAt
        self.app = app
        self.deviceId = deviceId
        self.books = books
    }

    public static func decode(from data: Data) throws -> FolioExchangeDocument {
        // First inspect header fields so future versions are cleanly rejected even if inner schemas changed.
        struct Header: Decodable {
            let format: String
            let version: Int
        }
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard header.format == expectedFormat else {
            throw JSONExchangeError.invalidFormat(header.format)
        }
        guard header.version <= supportedVersion else {
            throw JSONExchangeError.unsupportedFutureVersion(header.version)
        }
        return try JSONDecoder().decode(FolioExchangeDocument.self, from: data)
    }

    public func encodePretty() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Section 3.1 conflict resolution helper: larger `updated_at` wins; on a tie, lexicographically larger `id` wins.
public enum MergeConflict {
    public static func incomingWins(
        localUpdatedAt: Int64,
        localId: String,
        incomingUpdatedAt: Int64,
        incomingId: String
    ) -> Bool {
        if incomingUpdatedAt != localUpdatedAt {
            return incomingUpdatedAt > localUpdatedAt
        }
        return incomingId > localId
    }
}
