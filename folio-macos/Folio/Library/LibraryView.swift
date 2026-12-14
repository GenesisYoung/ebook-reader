import FolioCore
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var appState: AppState
    @State private var isDropTargeted = false
    @State private var editingBookItem: LibraryBookItem?
    @State private var selectedBookId: String?

    private var lang: UILanguage { appState.settings.uiLanguage }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 170, maximum: 210), spacing: 18)
    ]

    var body: some View {
        VStack(spacing: 0) {
            if let banner = appState.dbRecoveryBanner {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(banner)
                        .font(.callout)
                    Spacer()
                }
                .padding(10)
                .background(.orange.opacity(0.2))
            }

            if let progress = appState.importProgress {
                HStack(spacing: 12) {
                    ProgressView(value: Double(progress.processed), total: Double(max(progress.total, 1)))
                        .frame(width: 180)
                    Text("Importing \(progress.processed) / \(progress.total): \(progress.currentFileName)")
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") {
                        appState.cancelImport()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }

            topBar
            Divider()

            if appState.libraryItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           !appState.recentlyRead.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L10n.t("Continue Reading", lang: lang))
                                    .font(.title3.weight(.semibold))
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 16) {
                                        ForEach(appState.recentlyRead) { item in
                                            BookCardView(
                                                item: item,
                                                isSelected: selectedBookId == item.id,
                                                onSelect: { selectedBookId = item.id },
                                                onOpen: { appState.openBook(item) },
                                                onLocate: { appState.locateMissingBook(item) },
                                                onEditMetadata: { editingBookItem = item },
                                                onRemove: { appState.removeBook(item) }
                                            )
                                            .frame(width: 175)
                                        }
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            Text("\(L10n.t("All Books", lang: lang)) (\(appState.libraryItems.count))")
                                .font(.title3.weight(.semibold))

                            if appState.isGridView {
                                LazyVGrid(columns: gridColumns, spacing: 18) {
                                    ForEach(appState.libraryItems) { item in
                                        BookCardView(
                                            item: item,
                                            isSelected: selectedBookId == item.id,
                                            onSelect: { selectedBookId = item.id },
                                            onOpen: { appState.openBook(item) },
                                            onLocate: { appState.locateMissingBook(item) },
                                            onEditMetadata: { editingBookItem = item },
                                            onRemove: { appState.removeBook(item) }
                                        )
                                    }
                                }
                            } else {
                                LazyVStack(spacing: 4) {
                                    ForEach(appState.libraryItems) { item in
                                        libraryListRow(item)
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .focusable()
        .onKeyPress(.rightArrow) { moveLibrarySelection(by: 1); return .handled }
        .onKeyPress(.leftArrow) { moveLibrarySelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveLibrarySelection(by: appState.isGridView ? 3 : 1); return .handled }
        .onKeyPress(.upArrow) { moveLibrarySelection(by: appState.isGridView ? -3 : -1); return .handled }
        .onKeyPress(.return) {
            if let id = selectedBookId,
               let item = appState.libraryItems.first(where: { $0.id == id }) {
                appState.openBook(item)
                return .handled
            }
            return .ignored
        }
        .sheet(item: $editingBookItem) { item in
            EditBookMetadataSheet(
                book: item.book,
                onSave: { newTitle, newAuthor in
                    appState.updateBookMetadata(bookId: item.book.id, title: newTitle, author: newAuthor)
                    editingBookItem = nil
                },
                onCancel: {
                    editingBookItem = nil
                }
            )
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search title, author, or file name", text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search library")
                if !appState.searchQuery.isEmpty {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            .frame(maxWidth: 320)

            Spacer()

            Picker("Sort", selection: $appState.sortOrder) {
                Text("Recently Read").tag(LibrarySortOrder.recentlyRead)
                Text("Title").tag(LibrarySortOrder.title)
                Text("Author").tag(LibrarySortOrder.author)
                Text("Date Added").tag(LibrarySortOrder.dateAdded)
                Text("Progress").tag(LibrarySortOrder.progress)
            }
            .labelsHidden()
            .accessibilityLabel("Sort Books")
            .pickerStyle(.menu)
            .frame(width: 150)

            Picker("View", selection: $appState.isGridView) {
                Image(systemName: "square.grid.2x2").tag(true).help("Grid View")
                Image(systemName: "list.bullet").tag(false).help("List View")
            }
            .labelsHidden()
            .accessibilityLabel("Library View Mode")
            .pickerStyle(.segmented)
            .fixedSize()

            Button {
                appState.openFilePanel()
            } label: {
                Label("Open PDF…", systemImage: "plus")
            }
            .help("Open or import PDF files (⌘O)")

            Button {
                appState.importFolderPanel()
            } label: {
                Label("Import Folder…", systemImage: "folder.badge.plus")
            }
            .help("Recursively import PDFs from a folder (⇧⌘O)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("Your Folio Library is Empty")
                .font(.title2.weight(.semibold))
            Text("Drop PDF files or folders here, or click Open PDF… to start reading.")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Open PDF…") { appState.openFilePanel() }
                    .buttonStyle(.borderedProminent)
                Button("Import Folder…") { appState.importFolderPanel() }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func libraryListRow(_ item: LibraryBookItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.isMissing ? "exclamationmark.triangle.fill" : "doc.richtext")
                .foregroundStyle(item.isMissing ? .red : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.book.title)
                    .font(.headline)
                    .lineLimit(1)
                if let author = item.book.author, !author.isEmpty {
                    Text(author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text("\(item.book.pageCount) pages")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
            ProgressView(value: item.isFinished ? 1.0 : item.progressFraction)
                .frame(width: 80)
            Text(item.isUnread ? "Unread" : (item.isFinished ? "Finished" : "\(item.displayProgressPercent)%"))
                .font(.caption.monospacedDigit())
                .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            selectedBookId == item.id
                ? Color.accentColor.opacity(0.16)
                : Color(nsColor: .controlBackgroundColor).opacity(0.45)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(selectedBookId == item.id ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { appState.openBook(item) }
        .onTapGesture { selectedBookId = item.id }
        .contextMenu {
            Button("Open") { appState.openBook(item) }
            if item.isMissing {
                Button("Locate…") { appState.locateMissingBook(item) }
            }
            Button("Edit Metadata…") { editingBookItem = item }
            Divider()
            Button("Remove from Library", role: .destructive) { appState.removeBook(item) }
        }
    }

    private func moveLibrarySelection(by delta: Int) {
        let items = appState.libraryItems
        guard !items.isEmpty else { return }
        if let currentId = selectedBookId,
           let idx = items.firstIndex(where: { $0.id == currentId }) {
            let next = min(max(idx + delta, 0), items.count - 1)
            selectedBookId = items[next].id
        } else {
            selectedBookId = items[0].id
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in matching {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await MainActor.run {
                    appState.importURLs(urls, openFirst: urls.count == 1)
                }
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct EditBookMetadataSheet: View {
    let book: Book
    let onSave: (String, String?) -> Void
    let onCancel: () -> Void

    @State private var title: String
    @State private var author: String

    init(book: Book, onSave: @escaping (String, String?) -> Void, onCancel: @escaping () -> Void) {
        self.book = book
        self.onSave = onSave
        self.onCancel = onCancel
        self._title = State(initialValue: book.title)
        self._author = State(initialValue: book.author ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Book Metadata")
                .font(.headline)

            Form {
                TextField("Title", text: $title)
                TextField("Author", text: $author)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedTitle.isEmpty else { return }
                    let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(trimmedTitle, trimmedAuthor.isEmpty ? nil : trimmedAuthor)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
