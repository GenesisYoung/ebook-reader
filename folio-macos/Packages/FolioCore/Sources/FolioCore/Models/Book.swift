import Foundation

public struct Book: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String // 64-char hex book_id
    public var title: String
    public var author: String?
    public var pageCount: Int
    public var fileSize: Int64
    public var isScanned: Bool
    public var hasOutline: Bool
    public var addedAt: Int64
    public var lastOpenedAt: Int64?
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: String,
        title: String,
        author: String? = nil,
        pageCount: Int,
        fileSize: Int64,
        isScanned: Bool = false,
        hasOutline: Bool = false,
        addedAt: Int64 = FolioTime.nowMillis(),
        lastOpenedAt: Int64? = nil,
        updatedAt: Int64 = FolioTime.nowMillis(),
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.title = title.folioNFC
        self.author = author?.folioNFC
        self.pageCount = pageCount
        self.fileSize = fileSize
        self.isScanned = isScanned
        self.hasOutline = hasOutline
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

public struct BookLocation: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: Int64?
    public var bookId: String
    public var path: String
    public var bookmarkData: Data?
    public var fileSize: Int64
    public var fileMtime: Int64
    public var lastSeenAt: Int64
    public var isMissing: Bool

    public init(
        id: Int64? = nil,
        bookId: String,
        path: String,
        bookmarkData: Data? = nil,
        fileSize: Int64,
        fileMtime: Int64,
        lastSeenAt: Int64 = FolioTime.nowMillis(),
        isMissing: Bool = false
    ) {
        self.id = id
        self.bookId = bookId
        self.path = path
        self.bookmarkData = bookmarkData
        self.fileSize = fileSize
        self.fileMtime = fileMtime
        self.lastSeenAt = lastSeenAt
        self.isMissing = isMissing
    }
}

public enum LibrarySortOrder: String, CaseIterable, Codable, Sendable {
    case recentlyRead
    case title
    case author
    case dateAdded
    case progress
}

/// Combined view model for a library row/card.
public struct LibraryBookItem: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { book.id }
    public var book: Book
    public var primaryLocation: BookLocation?
    public var progress: ReadingProgress?

    public init(book: Book, primaryLocation: BookLocation?, progress: ReadingProgress?) {
        self.book = book
        self.primaryLocation = primaryLocation
        self.progress = progress
    }

    public var isMissing: Bool {
        primaryLocation?.isMissing ?? true
    }

    public var progressFraction: Double {
        progress?.fraction ?? 0.0
    }

    public var displayProgressPercent: Int {
        guard let progress else { return 0 }
        return ReadingProgress.displayPercentage(
            pageIndex: progress.pageIndex,
            offsetInPage: progress.offsetInPage,
            pageCount: book.pageCount
        )
    }

    public var isUnread: Bool {
        book.lastOpenedAt == nil && progress == nil
    }

    public var isFinished: Bool {
        guard let progress else { return false }
        return ReadingProgress.isFinished(
            pageIndex: progress.pageIndex,
            fraction: progress.fraction,
            pageCount: book.pageCount
        )
    }
}
