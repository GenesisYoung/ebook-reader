import FolioCore
import SwiftUI

/// Section 2.7 & 4.2: Floating menu above a text selection (5 color dots, Copy, Add Note).
struct SelectionFloatingMenu: View {
    let onHighlight: (HighlightColor) -> Void
    let onCopy: () -> Void
    let onAddNote: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(HighlightColor.allCases.enumerated()), id: \.element) { idx, color in
                Button {
                    onHighlight(color)
                } label: {
                    Circle()
                        .fill(color.swiftUIColor)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Highlight \(color.rawValue.capitalized) (\(idx + 1))")
                .accessibilityLabel("Highlight \(color.rawValue)")
            }

            Divider().frame(height: 16)

            Button(action: onCopy) {
                Label("Copy", systemImage: "doc.on.doc")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .help("Copy selected text (⌘C)")

            Divider().frame(height: 16)

            Button(action: onAddNote) {
                Label("Add Note", systemImage: "note.text.badge.plus")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .help("Highlight and add note (⇧⌘N)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
    }
}

/// Section 2.7: Floating menu when clicking an existing highlight (change color, edit note, copy, delete).
struct ExistingHighlightMenu: View {
    let highlight: Highlight
    let hasNote: Bool
    let onChangeColor: (HighlightColor) -> Void
    let onEditNote: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(HighlightColor.allCases, id: \.self) { color in
                Button {
                    onChangeColor(color)
                } label: {
                    ZStack {
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary.opacity(0.28), lineWidth: 1))
                        if color == highlight.color {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.black.opacity(0.75))
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Change to \(color.rawValue.capitalized)")
            }

            Divider().frame(height: 16)

            Button(action: onEditNote) {
                Label(hasNote ? "Edit Note" : "Add Note", systemImage: "note.text")
                    .font(.caption)
            }
            .buttonStyle(.plain)

            Button(action: onCopy) {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .help("Copy highlighted text")

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Delete highlight (⌫)")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
    }
}

/// Hover preview card for highlights with attached notes (Section 2.7).
struct NoteHoverPreviewCard: View {
    let bodyText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "note.text")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Note")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(bodyText)
                .font(.caption)
                .lineLimit(6)
                .multilineTextAlignment(.leading)
        }
        .padding(10)
        .frame(maxWidth: 260, alignment: .leading)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .allowsHitTesting(false)
    }
}

/// Modal editor for attaching/editing a note on a highlight (max 10,000 characters, Section 2.7).
struct NoteEditorSheet: View {
    let highlight: Highlight
    let initialBody: String
    let onSave: (String) -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void

    @State private var text: String

    init(
        highlight: Highlight,
        initialBody: String,
        onSave: @escaping (String) -> Void,
        onDelete: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.highlight = highlight
        self.initialBody = initialBody
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
        self._text = State(initialValue: initialBody)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(highlight.color.swiftUIColor)
                    .frame(width: 10, height: 10)
                Text(initialBody.isEmpty ? "Add Note" : "Edit Note")
                    .font(.headline)
                Spacer()
                Text("\(text.count) / \(Note.maxLength)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(text.count > Note.maxLength ? .red : .secondary)
            }

            Text("“\(highlight.selectedText)”")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(highlight.color.swiftUIColor.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 140)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                .onChange(of: text) { _, newValue in
                    if newValue.count > Note.maxLength {
                        text = String(newValue.prefix(Note.maxLength))
                    }
                }

            HStack {
                if !initialBody.isEmpty {
                    Button("Delete Note", role: .destructive) {
                        onDelete()
                    }
                }
                Spacer()
                Button("Cancel") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(text)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440, height: 320)
    }
}

public extension HighlightColor {
    var swiftUIColor: Color {
        let c = rgb
        return Color(red: c.r, green: c.g, blue: c.b)
    }
}
