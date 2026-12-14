import AppKit
import FolioCore
import SwiftUI

struct BookCardView: View {
    let item: LibraryBookItem
    var isSelected: Bool = false
    var onSelect: () -> Void = {}
    let onOpen: () -> Void
    let onLocate: () -> Void
    let onEditMetadata: () -> Void
    let onRemove: () -> Void

    @State private var coverImage: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                coverThumbnail
                    .frame(height: 210)
                    .frame(maxWidth: .infinity)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.08), radius: 3, y: 2)

                if item.isMissing {
                    Label("File missing", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.red.opacity(0.9))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .padding(6)
                } else if item.book.isScanned {
                    Text("Scan")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.6))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .padding(6)
                }
            }

            Text(item.book.title)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(height: 36, alignment: .topLeading)

            Text(item.book.author ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: item.isFinished ? 1.0 : item.progressFraction)
                    .progressViewStyle(.linear)

                HStack {
                    Text(progressLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(item.book.pageCount) p.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(10)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.14)
                : Color(nsColor: .windowBackgroundColor).opacity(0.6)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onOpen() }
        .onTapGesture { onSelect() }
        .contextMenu {
            Button("Open") { onOpen() }
            if item.isMissing {
                Button("Locate…") { onLocate() }
            }
            Button("Edit Metadata…") { onEditMetadata() }
            Divider()
            Button("Remove from Library", role: .destructive) { onRemove() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.book.title), \(progressLabel)")
        .task(id: item.book.id) {
            await loadCover()
        }
    }

    @ViewBuilder
    private var coverThumbnail: some View {
        if let coverImage {
            Image(nsImage: coverImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(4)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "doc.richtext")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("PDF")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var progressLabel: String {
        if item.isUnread { return "Unread" }
        if item.isFinished { return "Finished" }
        return "\(item.displayProgressPercent)%"
    }

    private func loadCover() async {
        let bookId = item.book.id
        if let cached = CoverGenerator.loadCachedCover(bookId: bookId) {
            self.coverImage = cached
            return
        }
        // Retry briefly if background cover generation just started during import
        try? await Task.sleep(for: .milliseconds(450))
        if let cached = CoverGenerator.loadCachedCover(bookId: bookId) {
            self.coverImage = cached
        }
    }
}
