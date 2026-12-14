import AppKit
import FolioCore
import SwiftUI

/// Section 2.7: Annotations sidebar with Bookmarks / Highlights tabs, color filtering,
/// page + top-to-bottom sorting, note preview, and click-to-jump (pushes history).
struct AnnotationListView: View {
    @ObservedObject var controller: ReaderController
    @State private var selectedSection: Int = 0
    @State private var editingBookmarkId: String?
    @State private var editingTitle: String = ""
    @State private var colorFilter: HighlightColor? = nil

    private var filteredHighlights: [Highlight] {
        let base = controller.highlights.filter { hl in
            guard let filter = colorFilter else { return true }
            return hl.color == filter
        }
        return base.sorted { lhs, rhs in
            if lhs.pageIndex != rhs.pageIndex { return lhs.pageIndex < rhs.pageIndex }
            let ly = lhs.quads.first?.topEdgeY ?? 0
            let ry = rhs.quads.first?.topEdgeY ?? 0
            if ly != ry { return ly > ry }
            return lhs.createdAt < rhs.createdAt
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Annotation Section", selection: $selectedSection) {
                Text("Bookmarks (\(controller.bookmarks.count))").tag(0)
                Text("Highlights (\(controller.highlights.count))").tag(1)
            }
            .labelsHidden()
            .accessibilityLabel("Annotation Section")
            .pickerStyle(.segmented)
            .padding(8)

            Divider()

            if selectedSection == 0 {
                bookmarksList
            } else {
                highlightsPane
            }
        }
    }

    // MARK: - Bookmarks Tab

    @ViewBuilder
    private var bookmarksList: some View {
        if controller.bookmarks.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "bookmark")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("No bookmarks yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Press ⌘D to bookmark the current page.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(controller.bookmarks) { bm in
                        bookmarkRow(bm)
                    }
                }
                .padding(8)
            }
        }
    }

    @ViewBuilder
    private func bookmarkRow(_ bm: Bookmark) -> some View {
        if editingBookmarkId == bm.id {
            HStack(spacing: 6) {
                TextField("Bookmark title", text: $editingTitle, onCommit: {
                    controller.renameBookmark(id: bm.id, title: editingTitle)
                    editingBookmarkId = nil
                })
                .textFieldStyle(.roundedBorder)
                Button("Save") {
                    controller.renameBookmark(id: bm.id, title: editingTitle)
                    editingBookmarkId = nil
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(6)
        } else {
            Button {
                controller.jumpToPage(bm.pageIndex, offsetInPage: 0, recordHistory: true)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "bookmark.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bm.title)
                            .font(.callout)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text("Page \(controller.pageLabel(for: bm.pageIndex))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Jump to Page") {
                    controller.jumpToPage(bm.pageIndex, offsetInPage: 0, recordHistory: true)
                }
                Button("Rename…") {
                    editingBookmarkId = bm.id
                    editingTitle = bm.title
                }
                Divider()
                Button("Delete Bookmark", role: .destructive) {
                    controller.deleteBookmark(id: bm.id)
                }
            }
        }
    }

    // MARK: - Highlights Tab (with Color Filter)

    private var highlightsPane: some View {
        VStack(spacing: 0) {
            colorFilterBar
            Divider()
            if filteredHighlights.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "highlighter")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(controller.highlights.isEmpty ? "No highlights yet" : "No highlights matching filter")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if controller.highlights.isEmpty {
                        Text("Select text to highlight (1–5 or ⇧⌘H).")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredHighlights) { hl in
                            highlightRow(hl)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private var colorFilterBar: some View {
        HStack(spacing: 6) {
            Button {
                colorFilter = nil
            } label: {
                Text("All")
                    .font(.caption.weight(colorFilter == nil ? .semibold : .regular))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(colorFilter == nil ? Color.accentColor.opacity(0.18) : Color.clear)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            ForEach(HighlightColor.allCases, id: \.self) { c in
                Button {
                    colorFilter = (colorFilter == c) ? nil : c
                } label: {
                    Circle()
                        .fill(c.swiftUIColor)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .stroke(colorFilter == c ? Color.primary : Color.primary.opacity(0.25),
                                        lineWidth: colorFilter == c ? 2 : 1)
                        )
                }
                .buttonStyle(.plain)
                .help("Filter by \(c.rawValue.capitalized)")
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func highlightRow(_ hl: Highlight) -> some View {
        let note = controller.notesByHighlightId[hl.id]
        return Button {
            controller.jumpToHighlight(hl)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(hl.color.swiftUIColor)
                        .frame(width: 8, height: 8)
                    Text("Page \(controller.pageLabel(for: hl.pageIndex))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if note != nil {
                        Image(systemName: "note.text")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(hl.selectedText)
                    .font(.callout)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)

                if let note, !note.body.isEmpty {
                    Text(note.body)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Jump to Highlight") {
                controller.jumpToHighlight(hl)
            }
            Menu("Change Color") {
                ForEach(HighlightColor.allCases, id: \.self) { c in
                    Button(c.rawValue.capitalized) {
                        controller.changeHighlightColor(id: hl.id, color: c)
                    }
                }
            }
            Button(note == nil ? "Add Note…" : "Edit Note…") {
                controller.editingNoteHighlight = hl
            }
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hl.selectedText, forType: .string)
            }
            Divider()
            Button("Delete Highlight", role: .destructive) {
                controller.deleteHighlight(id: hl.id)
            }
        }
    }
}
