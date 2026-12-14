import Foundation

/// Section 2.7 Markdown export (must match `shared/export_example.md` word for word).
public enum MarkdownExporter {
    public static func export(
        book: Book,
        bookmarks: [Bookmark],
        highlights: [Highlight],
        notesByHighlightId: [String: Note],
        pageLabels: [Int: String] = [:],
        exportedAt: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let exportedString = formatter.string(from: exportedAt)

        let authorText: String
        if let author = book.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            authorText = author
        } else {
            authorText = "Unknown"
        }

        func label(for pageIndex: Int) -> String {
            if let custom = pageLabels[pageIndex], !custom.isEmpty {
                return custom
            }
            return "\(pageIndex + 1)"
        }

        var sections: [String] = []

        let header = """
        # \(book.title)

        - Author: \(authorText)
        - Pages: \(book.pageCount)
        - Exported: \(exportedString)
        """
        sections.append(header)

        let activeBookmarks = bookmarks
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
                return lhs.createdAt < rhs.createdAt
            }

        if !activeBookmarks.isEmpty {
            var lines = ["## Bookmarks", ""]
            for bm in activeBookmarks {
                lines.append("- Page \(label(for: bm.pageIndex)): \(bm.title)")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        let activeHighlights = highlights
            .filter { $0.deletedAt == nil }
            .sorted { lhs, rhs in
                if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
                // Within a page, sort by top edge of the first quad, top to bottom (larger PDF Y = higher on page)
                let ly = lhs.quads.first?.topEdgeY ?? 0
                let ry = rhs.quads.first?.topEdgeY ?? 0
                if ly != ry { return ly > ry }
                return lhs.createdAt < rhs.createdAt
            }

        if !activeHighlights.isEmpty {
            var blocks = ["## Highlights and Notes"]
            for hl in activeHighlights {
                let singleLineQuote = hl.selectedText
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")

                var entryParts = [
                    "### Page \(label(for: hl.pageIndex))",
                    "> \(singleLineQuote)"
                ]
                if let note = notesByHighlightId[hl.id], note.deletedAt == nil, !note.body.isEmpty {
                    entryParts.append(note.body)
                }
                entryParts.append("<!-- folio:highlight id=\(hl.id) color=\(hl.color.rawValue) -->")
                blocks.append(entryParts.joined(separator: "\n\n"))
            }
            sections.append(blocks.joined(separator: "\n\n"))
        }

        return sections.joined(separator: "\n\n") + "\n"
    }
}
