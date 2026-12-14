import Foundation

public struct Bookmark: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var bookId: String
    public var pageIndex: Int
    public var title: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: String = FolioUUID.generate(),
        bookId: String,
        pageIndex: Int,
        title: String,
        createdAt: Int64 = FolioTime.nowMillis(),
        updatedAt: Int64 = FolioTime.nowMillis(),
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.bookId = bookId
        self.pageIndex = max(0, pageIndex)
        self.title = title.folioNFC
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}
