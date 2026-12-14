import Foundation

public struct Note: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let maxLength = 10_000

    public var id: String
    public var highlightId: String
    public var bookId: String
    public var body: String
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: String = FolioUUID.generate(),
        highlightId: String,
        bookId: String,
        body: String,
        createdAt: Int64 = FolioTime.nowMillis(),
        updatedAt: Int64 = FolioTime.nowMillis(),
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.highlightId = highlightId
        self.bookId = bookId
        let normalized = body.folioNFC
        if normalized.count > Self.maxLength {
            self.body = String(normalized.prefix(Self.maxLength))
        } else {
            self.body = normalized
        }
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}
