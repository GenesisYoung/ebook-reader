import AppKit
import FolioCore
import SwiftUI

/// Section 4.2: Main reader shell with toolbar, sidebar (TOC/Thumbnails/Annotations),
/// streaming search panel, Go-to-Page popover, and password prompt sheet.
struct ReaderView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var controller: ReaderController
    @ObservedObject var searchController: SearchController

    @State private var goToPageText: String = ""
    @State private var passwordInput: String = ""
    @FocusState private var searchFieldFocused: Bool

    init(appState: AppState) {
        self.appState = appState
        self.controller = appState.readerController
        self.searchController = appState.readerController.searchController
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if !controller.isImmersiveReading {
                    readerToolbar
                    Divider()
                }

                HStack(spacing: 0) {
                    if controller.isSidebarVisible && (!controller.isImmersiveReading || controller.isOverlayToolbarVisible) {
                        sidebarPanel
                            .frame(width: 260)
                        Divider()
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            if controller.isLoaded {
                                FolioPDFViewRepresentable(controller: controller)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                loadingPlaceholder
                            }

                            if let sel = controller.activeTextSelection {
                                SelectionFloatingMenu(
                                    onHighlight: { color in
                                        _ = controller.createHighlightFromCurrentSelection(color: color)
                                    },
                                    onCopy: {
                                        controller.copyActiveSelectionText()
                                        appState.showToast(L10n.t("Copied", lang: appState.settings.uiLanguage))
                                    },
                                    onAddNote: {
                                        _ = controller.createHighlightFromCurrentSelection(openNoteEditor: true)
                                    }
                                )
                                .position(
                                    x: min(max(sel.anchorPointInView.x, 160), max(geo.size.width - 160, 160)),
                                    y: max(sel.anchorPointInView.y - 28, 28)
                                )
                            } else if let hl = controller.selectedHighlight {
                                ExistingHighlightMenu(
                                    highlight: hl,
                                    hasNote: controller.notesByHighlightId[hl.id] != nil,
                                    onChangeColor: { color in
                                        controller.changeHighlightColor(id: hl.id, color: color)
                                    },
                                    onEditNote: {
                                        controller.editingNoteHighlight = hl
                                        controller.selectedHighlight = nil
                                    },
                                    onCopy: {
                                        controller.copyActiveSelectionText()
                                        appState.showToast(L10n.t("Copied", lang: appState.settings.uiLanguage))
                                    },
                                    onDelete: {
                                        controller.deleteHighlight(id: hl.id)
                                    },
                                    onDismiss: {
                                        controller.selectedHighlight = nil
                                    }
                                )
                                .position(
                                    x: min(max(controller.selectedHighlightAnchor.x, 180), max(geo.size.width - 180, 180)),
                                    y: max(controller.selectedHighlightAnchor.y - 30, 28)
                                )
                            }

                            if let preview = controller.hoveredNotePreview,
                               controller.activeTextSelection == nil,
                               controller.selectedHighlight == nil {
                                NoteHoverPreviewCard(bodyText: preview.note.body)
                                    .position(
                                        x: min(max(preview.anchor.x + 120, 140), max(geo.size.width - 140, 140)),
                                        y: min(max(preview.anchor.y - 36, 54), max(geo.size.height - 54, 54))
                                    )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if controller.isSearchVisible {
                        Divider()
                        searchPanel
                            .frame(width: 290)
                    }
                }
            }
            .background(
                Color(nsColor: controller.isFullScreen
                      ? ThemeRenderer.shared.nsBackgroundColor(for: .dark)
                      : ThemeRenderer.shared.nsBackgroundColor(for: appState.effectiveTheme))
            )

            // Invisible top-edge trigger strip in full-screen / focus mode so pointer at top edge reveals toolbar
            if controller.isImmersiveReading && !controller.isOverlayToolbarVisible {
                Color.clear
                    .frame(height: 10)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            controller.revealOverlayToolbar()
                        }
                    }
            }

            // Overlaid floating toolbar in full screen / focus mode (never pushes pages down)
            if controller.isImmersiveReading && controller.isOverlayToolbarVisible {
                VStack(spacing: 0) {
                    readerToolbar
                    Divider()
                }
                .background(.regularMaterial)
                .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
                .onHover { hovering in
                    controller.setHoveringOverlayToolbar(hovering)
                }
                .transition(.opacity)
            }
        }
        .ignoresSafeArea(.all, edges: controller.isImmersiveReading ? .all : [])
        .background(WindowFullScreenBridge(controller: controller))
        .onChange(of: controller.isGoToPagePresented) { _, presented in
            if presented {
                goToPageText = controller.currentPageLabel
            }
        }
        .sheet(isPresented: $controller.needsPassword) {
            passwordPromptSheet
        }
        .sheet(item: $controller.editingNoteHighlight) { hl in
            NoteEditorSheet(
                highlight: hl,
                initialBody: controller.notesByHighlightId[hl.id]?.body ?? "",
                onSave: { body in
                    controller.saveNote(for: hl.id, body: body)
                    controller.editingNoteHighlight = nil
                },
                onDelete: {
                    controller.deleteNote(for: hl.id)
                    controller.editingNoteHighlight = nil
                },
                onCancel: {
                    controller.cancelNoteEditor(for: hl.id)
                }
            )
        }
        .sheet(isPresented: $controller.isManualCropPresented) {
            ManualCropSheet(controller: controller)
        }
    }

    // MARK: - Toolbar

    private var readerToolbar: some View {
        HStack(spacing: 10) {
            Button {
                appState.returnToLibrary()
            } label: {
                Label("Library", systemImage: "books.vertical")
            }
            .help("Back to Library (⇧⌘L)")

            Button {
                controller.toggleSidebar()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help("Toggle Sidebar (⌥⌘0)")

            Divider().frame(height: 18)

            // History Back / Forward
            HStack(spacing: 2) {
                Button {
                    controller.goBackInHistory()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!controller.history.canGoBack)
                .help("Back (⌘[)")

                Button {
                    controller.goForwardInHistory()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!controller.history.canGoForward)
                .help("Forward (⌘])")
            }

            // Page indicator & Go-to-Page Popover
            Button {
                if controller.isGoToPagePresented {
                    controller.isGoToPagePresented = false
                } else {
                    goToPageText = controller.currentPageLabel
                    controller.presentGoToPage()
                }
            } label: {
                Text("\(controller.currentPageLabel) / \(max(controller.pageCount, 1))")
                    .font(.callout.monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Go to Page (⌥⌘G)")
            .popover(isPresented: $controller.isGoToPagePresented, arrowEdge: .bottom) {
                goToPagePopover
            }

            Spacer()

            // Book title
            if let title = controller.currentBook?.title {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            // Layout mode picker (labelsHidden prevents vertical squeezed label in toolbar)
            Picker("Layout", selection: Binding(
                get: { controller.viewState?.layoutMode ?? .continuous },
                set: { controller.setLayoutMode($0) }
            )) {
                Image(systemName: "doc").tag(LayoutMode.single).help("Single Page (⌘1)")
                Image(systemName: "book").tag(LayoutMode.spread).help("Two-Page Spread (⌘2)")
                Image(systemName: "doc.on.doc").tag(LayoutMode.continuous).help("Continuous Scroll (⌘3)")
            }
            .labelsHidden()
            .accessibilityLabel("Layout Mode")
            .pickerStyle(.segmented)
            .fixedSize()

            if controller.viewState?.layoutMode == .spread {
                Toggle(isOn: Binding(
                    get: { controller.viewState?.coverOffset ?? true },
                    set: { _ in controller.toggleCoverOffset() }
                )) {
                    Image(systemName: "book.closed")
                }
                .labelsHidden()
                .accessibilityLabel("Show Cover Separately")
                .toggleStyle(.button)
                .help("Show Cover Separately (⌥⌘2)")
            }

            // Zoom controls
            HStack(spacing: 4) {
                Button { controller.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("Zoom Out")
                    .help("Zoom Out (⌘-)")

                Menu(controller.zoomIndicatorLabel) {
                    Button {
                        controller.setZoomMode(.fitWidth)
                    } label: {
                        HStack {
                            Text("Fit Width (⌘8)")
                            if controller.viewState?.zoomMode == .fitWidth {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        controller.setZoomMode(.fitPage)
                    } label: {
                        HStack {
                            Text("Fit Page (⌘9)")
                            if controller.viewState?.zoomMode == .fitPage {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button("Actual Size 100% (⌘0)") { controller.zoomActualSize() }
                    Divider()
                    ForEach([50, 75, 100, 125, 150, 200, 300], id: \.self) { pct in
                        Button("\(pct)%") {
                            controller.setZoomMode(.custom, customScale: Double(pct) / 100.0)
                        }
                    }
                }
                .accessibilityLabel("Zoom Level")
                .fixedSize()

                Button { controller.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("Zoom In")
                    .help("Zoom In (⌘+)")
            }

            // Crop menu ("Crop Margins" auto-crop default ON in fit modes + Manual Crop override)
            Menu {
                Button {
                    controller.toggleAutoCrop()
                } label: {
                    HStack {
                        Text("Crop Margins (⌥⌘C)")
                        if controller.viewState?.cropMode == .auto {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Button {
                    controller.isManualCropPresented = true
                } label: {
                    HStack {
                        Text("Manual Crop…")
                        if controller.viewState?.cropMode == .manual {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                if (controller.viewState?.cropMode ?? .none) != .none {
                    Divider()
                    Button("Full Page (No Crop)") {
                        controller.clearCrop()
                    }
                }
            } label: {
                if controller.isAutoCropping {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "crop")
                        .foregroundStyle((controller.viewState?.cropMode ?? .none) != .none ? Color.accentColor : Color.primary)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Crop Margins")
            .help("Crop Margins (⌥⌘C)")

            // Theme cycle button
            Button {
                appState.cycleTheme()
            } label: {
                Image(systemName: themeSymbol)
            }
            .accessibilityLabel("Cycle Theme")
            .help("Cycle Theme: Light / Sepia / Dark (⇧⌘T)")

            // Bookmark toggle
            Button {
                controller.toggleBookmarkOnCurrentPage()
            } label: {
                Image(systemName: controller.isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(controller.isCurrentPageBookmarked ? .red : .primary)
            }
            .accessibilityLabel("Toggle Bookmark")
            .help("Toggle Bookmark (⌘D)")

            // Search toggle
            Button {
                if controller.isSearchVisible {
                    controller.closeSearchBar()
                } else {
                    controller.openSearchBar()
                    searchFieldFocused = true
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(controller.isSearchVisible ? Color.accentColor : Color.primary)
            }
            .accessibilityLabel("Search in Book")
            .help("Search in Book (⌘F)")

            // Full-screen toggle
            Button {
                controller.toggleFullScreen()
            } label: {
                Image(systemName: controller.isFullScreen
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel("Toggle Full Screen")
            .help("Toggle Full Screen (⌃⌘F)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(controller.isImmersiveReading ? Color.clear : Color(nsColor: .windowBackgroundColor))
    }

    private var themeSymbol: String {
        switch appState.effectiveTheme {
        case .light: return "sun.max"
        case .sepia: return "doc.plaintext"
        case .dark:  return "moon.fill"
        }
    }

    // MARK: - Sidebar

    private var sidebarPanel: some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $controller.selectedSidebarTab) {
                Image(systemName: "list.bullet.indent").tag(SidebarTab.outline).help("Table of Contents (⌥⌘1)")
                Image(systemName: "square.grid.2x2").tag(SidebarTab.thumbnails).help("Thumbnails (⌥⌘3)")
                Image(systemName: "bookmark").tag(SidebarTab.annotations).help("Bookmarks & Annotations (⌥⌘4)")
            }
            .labelsHidden()
            .accessibilityLabel("Sidebar Tab")
            .pickerStyle(.segmented)
            .padding(8)

            Divider()

            switch controller.selectedSidebarTab {
            case .outline:
                OutlineView(controller: controller)
            case .thumbnails:
                ThumbnailGridView(controller: controller)
            case .annotations:
                AnnotationListView(controller: controller)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    // MARK: - Search Panel (Section 2.6)

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Search")
                    .font(.headline)
                Spacer()
                Button {
                    controller.closeSearchBar()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help("Close Search (Esc)")
            }

            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Find in book…", text: $searchController.query)
                    .textFieldStyle(.plain)
                    .focused($searchFieldFocused)
                    .onSubmit {
                        controller.nextSearchResult()
                    }
                if !searchController.query.isEmpty {
                    Button {
                        searchController.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))

            HStack(spacing: 10) {
                Toggle("Match Case", isOn: $searchController.matchCase)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Toggle("Whole Words", isOn: $searchController.wholeWords)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }

            if searchController.hasNoTextLayer {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("This is a scanned book with no searchable text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .background(.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            HStack {
                if searchController.isSearching {
                    Text("Searching… \(searchController.scannedPages) / \(searchController.totalPages) pages scanned")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !searchController.matches.isEmpty, let cur = searchController.currentMatchIndex {
                    Text("\(cur + 1) of \(searchController.matches.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if !searchController.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No matches")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { controller.previousSearchResult() } label: { Image(systemName: "chevron.up") }
                    .disabled(searchController.matches.isEmpty)
                    .help("Previous Result (⇧⌘G)")
                Button { controller.nextSearchResult() } label: { Image(systemName: "chevron.down") }
                    .disabled(searchController.matches.isEmpty)
                    .help("Next Result (⌘G)")
            }

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(searchController.matches.enumerated()), id: \.element.id) { idx, match in
                        let isSelected = (idx == searchController.currentMatchIndex)
                        Button {
                            controller.jumpToSearchResult(at: idx)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Page \(match.pageLabel)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                (Text(match.prefix) + Text(match.matchedText).bold() + Text(match.suffix))
                                    .font(.caption)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(isSelected ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor).opacity(0.5))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .onAppear {
            searchFieldFocused = true
        }
    }

    // MARK: - Popovers & Sheets

    private var goToPagePopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Go to Page")
                .font(.headline)
            Text("Enter a page number (1–\(max(controller.pageCount, 1))) or label (e.g. xii):")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("Page", text: $goToPageText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .onSubmit {
                        if controller.goToPageInput(goToPageText) {
                            controller.isGoToPagePresented = false
                        }
                    }
                Button("Go") {
                    if controller.goToPageInput(goToPageText) {
                        controller.isGoToPagePresented = false
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            if let err = controller.goToPageError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    private var passwordPromptSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Password Required")
                .font(.title3.weight(.semibold))
            Text("\"\(controller.currentBook?.title ?? "This PDF")\" is password-protected. Enter the password to open it (passwords are never saved).")
                .font(.callout)
                .foregroundStyle(.secondary)
            SecureField("Password", text: $passwordInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if controller.submitPassword(passwordInput) {
                        passwordInput = ""
                    }
                }
            if let err = controller.passwordError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    passwordInput = ""
                    controller.cancelPasswordPrompt()
                    appState.returnToLibrary()
                }
                Button("Unlock") {
                    if controller.submitPassword(passwordInput) {
                        passwordInput = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var loadingPlaceholder: some View {
        let bg = ThemeRenderer.shared.nsBackgroundColor(for: appState.effectiveTheme)
        return ZStack {
            Color(nsColor: bg)
            VStack(spacing: 14) {
                if let cover = controller.coverPlaceholder {
                    Image(nsImage: cover)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 420)
                        .shadow(radius: 8)
                }
                ProgressView("Opening PDF…")
            }
        }
    }
}

/// Bridges native macOS NSWindow full-screen notifications, remembered per-window full-screen
/// restoration, top-edge hover detection, and reliable Escape handling to `ReaderController`.
private struct WindowFullScreenBridge: NSViewRepresentable {
    @ObservedObject var controller: ReaderController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> BridgeNSView {
        let view = BridgeNSView()
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: BridgeNSView, context: Context) {
        context.coordinator.controller = controller
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    static func dismantleNSView(_ nsView: BridgeNSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeNSView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor
    final class Coordinator {
        var controller: ReaderController
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var keyDownMonitor: Any?
        private var mouseMovedMonitor: Any?
        private var didAttemptInitialFullScreen = false

        init(controller: ReaderController) {
            self.controller = controller
        }

        deinit {
            MainActor.assumeIsolated {
                detach()
            }
        }

        func attach(to window: NSWindow?) {
            guard let window else {
                detach()
                return
            }
            if observedWindow === window {
                return
            }
            detach()
            observedWindow = window

            window.collectionBehavior.insert(.fullScreenPrimary)

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.controller.handleFullScreenChanged(isFullScreen: true, window: window, isTransitionFinished: false)
                }
            })

            observers.append(nc.addObserver(
                forName: NSWindow.didEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.controller.handleFullScreenChanged(isFullScreen: true, window: window, isTransitionFinished: true)
                }
            })

            observers.append(nc.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.controller.handleFullScreenChanged(isFullScreen: false, window: window, isTransitionFinished: false)
                }
            })

            observers.append(nc.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.controller.handleFullScreenChanged(isFullScreen: false, window: window, isTransitionFinished: true)
                }
            })

            // Reliable Escape handling for leaving full screen / closing panels even when PDFView is not first responder
            keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
                guard let self, let window,
                      event.window === window,
                      event.keyCode == 53,
                      window.attachedSheet == nil else {
                    return event
                }
                let hasActiveTextField = (window.firstResponder is NSTextView) || (window.firstResponder is NSTextField)
                if hasActiveTextField && !self.controller.isSearchVisible && !self.controller.isGoToPagePresented {
                    return event
                }
                self.controller.handleEscape()
                return nil
            }

            // Detect top-edge pointer hover and pointer movement anywhere in full screen / focus mode
            mouseMovedMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self, weak window] event in
                guard let self, let window,
                      event.window === window,
                      self.controller.isImmersiveReading else {
                    return event
                }
                self.controller.notePointerActivity()
                let distFromTop = window.frame.height - event.locationInWindow.y
                if distFromTop <= 18.0 {
                    self.controller.revealOverlayToolbar()
                }
                return event
            }

            // Sync initial state or restore remembered per-window full-screen state
            if window.styleMask.contains(.fullScreen) {
                controller.handleFullScreenChanged(isFullScreen: true, window: window, isTransitionFinished: true)
            } else if !didAttemptInitialFullScreen && controller.shouldRestoreFullScreen(for: window) {
                didAttemptInitialFullScreen = true
                DispatchQueue.main.async { [weak window] in
                    guard let window, !window.styleMask.contains(.fullScreen) else { return }
                    window.toggleFullScreen(nil)
                }
            } else {
                controller.isFullScreen = false
            }
        }

        func detach() {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
            observers.removeAll()
            if let keyDownMonitor {
                NSEvent.removeMonitor(keyDownMonitor)
                self.keyDownMonitor = nil
            }
            if let mouseMovedMonitor {
                NSEvent.removeMonitor(mouseMovedMonitor)
                self.mouseMovedMonitor = nil
            }
            observedWindow = nil
        }
    }
}
