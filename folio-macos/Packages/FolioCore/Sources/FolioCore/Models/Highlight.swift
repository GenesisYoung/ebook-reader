import Foundation

/// Section 2.7: Exactly 5 highlight colors, identical across macOS and Linux.
public enum HighlightColor: String, Codable, CaseIterable, Sendable {
    case yellow
    case green
    case blue
    case pink
    case purple

    public var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .yellow: return (0xFF / 255.0, 0xD6 / 255.0, 0x0A / 255.0) // #FFD60A
        case .green:  return (0x30 / 255.0, 0xD1 / 255.0, 0x58 / 255.0) // #30D158
        case .blue:   return (0x64 / 255.0, 0xD2 / 255.0, 0xFF / 255.0) // #64D2FF
        case .pink:   return (0xFF / 255.0, 0x64 / 255.0, 0x82 / 255.0) // #FF6482
        case .purple: return (0xBF / 255.0, 0x5A / 255.0, 0xF2 / 255.0) // #BF5AF2
        }
    }

    public var hex: String {
        switch self {
        case .yellow: return "#FFD60A"
        case .green:  return "#30D158"
        case .blue:   return "#64D2FF"
        case .pink:   return "#FF6482"
        case .purple: return "#BF5AF2"
        }
    }

    /// Multiply alpha in light/sepia mode (Section 2.7).
    public static let lightAlpha: Double = 0.40
    /// Normal blending alpha in dark mode (Section 2.7).
    public static let darkAlpha: Double = 0.35

    /// Digit shortcut 1–5 mapping (Section 2.8.4).
    public static func fromShortcutDigit(_ digit: Int) -> HighlightColor? {
        switch digit {
        case 1: return .yellow
        case 2: return .green
        case 3: return .blue
        case 4: return .pink
        case 5: return .purple
        default: return nil
        }
    }
}

public struct Highlight: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var bookId: String
    public var pageIndex: Int
    public var quads: [Quad]
    public var selectedText: String
    public var color: HighlightColor
    public var createdAt: Int64
    public var updatedAt: Int64
    public var deletedAt: Int64?

    public init(
        id: String = FolioUUID.generate(),
        bookId: String,
        pageIndex: Int,
        quads: [Quad],
        selectedText: String,
        color: HighlightColor = .yellow,
        createdAt: Int64 = FolioTime.nowMillis(),
        updatedAt: Int64 = FolioTime.nowMillis(),
        deletedAt: Int64? = nil
    ) {
        self.id = id
        self.bookId = bookId
        self.pageIndex = max(0, pageIndex)
        self.quads = quads.map { $0.roundedTo3Decimals() }
        self.selectedText = selectedText.folioNFC
        self.color = color
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}
