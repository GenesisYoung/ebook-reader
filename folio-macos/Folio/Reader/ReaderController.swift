import AppKit
import Combine
import FolioCore
import Foundation
import PDFKit

public enum SidebarTab: String, CaseIterable, Sendable {
    case outline
    case thumbnails
    case annotations
}

public struct OutlineNode: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let pageIndex: Int?
    public let destinationPoint: CGPoint?
    public let children: [OutlineNode]
}

public enum ManualCropTarget: String, CaseIterable, Sendable {
    case oddPages
    case evenPages
    case allPages
}

public struct ActiveTextSelection: Equatable, Sendable {
    public var pageIndex: Int
    public var quads: [Quad]
    public var selectedText: String
    public var anchorPointInView: CGPoint
}

@MainActor
public final class ReaderController: ObservableObject, FolioPageAnnotationProvider {
    public let database: AppDatabase
    public var onSettingsChanged: ((AppSettings) -> Void)?
    public var onProgressSaved: (() -> Void)?
    public var onToast: ((String) -> Void)?
    public var onError: ((String) -> Void)?

    // Active book state
    @Published public private(set) var currentBook: Book?
    @Published public private(set) var currentLocation: BookLocation?
    @Published public private(set) var resolvedFileURL: URL?
    @Published public private(set) var pdfDocument: PDFDocument?
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var isLoaded: Bool = false
    @Published public private(set) var coverPlaceholder: NSImage?

    // Password prompt state (Section 2.13)
    @Published public var needsPassword: Bool = false
    @Published public var passwordError: String?

    // Reading position
    @Published public private(set) var currentPageIndex: Int = 0
    @Published public private(set) var currentOffsetInPage: Double = 0.0
    @Published public private(set) var pageCount: Int = 0
    @Published public private(set) var pageLabels: [String] = []

    // View state
    @Published public private(set) var viewState: BookViewState?
    @Published public private(set) var effectiveScaleFactor: Double = 1.0
    @Published public private(set) var isAutoCropping: Bool = false

    // Theme & App settings
    @Published public private(set) var effectiveTheme: EffectiveTheme = .light
    @Published public private(set) var darkPageMode: DarkPageMode = .invert
    @Published public private(set) var appSettings: AppSettings

    // Navigation & UI panels
    @Published public private(set) var history = NavigationHistory()
    @Published public private(set) var outlineNodes: [OutlineNode] = []
    @Published public private(set) var bookmarks: [Bookmark] = []
    @Published public private(set) var highlights: [Highlight] = []
    @Published public private(set) var notesByHighlightId: [String: Note] = [:]
    @Published public var isSidebarVisible: Bool = true
    @Published public var selectedSidebarTab: SidebarTab = .outline
    @Published public var isSearchVisible: Bool = false
    @Published public var isGoToPagePresented: Bool = false
    @Published public var goToPageError: String?
    @Published public var isFocusMode: Bool = false
    @Published public var isFullScreen: Bool = false
    @Published public var isOverlayToolbarVisible: Bool = false
    @Published public var isHoveringOverlayToolbar: Bool = false
    @Published public var isManualCropPresented: Bool = false

    /// True whenever the reader is in edge-to-edge immersive mode (native full screen OR focus mode).
    public var isImmersiveReading: Bool { isFullScreen || isFocusMode }

    /// Per-window remembered full-screen preference (restored when a book is reopened in that window).
    private static let preferFullScreenDefaultsKey = "folio.reader.preferFullScreen"
    private var rememberedFullScreenByWindow: [Int: Bool] = [:]
    private var autoHideOverlayTask: Task<Void, Never>?
    private var isClosingBookForLibrary = false

    // Highlights & selection menus (Section 2.7)
    @Published public var activeTextSelection: ActiveTextSelection?
    @Published public var selectedHighlight: Highlight?
    @Published public var selectedHighlightAnchor: CGPoint = .zero
    @Published public var hoveredNotePreview: (note: Note, anchor: CGPoint)?
    @Published public var editingNoteHighlight: Highlight?

    // Search
    public let searchController = SearchController()

    // Bridge to FolioPDFNSView
    public weak var pdfView: FolioPDFNSView?

    private let documentDelegate = FolioPDFDocumentDelegate()
    private var isAccessingSecurityScopedURL: Bool = false
    private var unlockedPassword: String?
    private var pendingRestoreLocation: HistoryLocation?
    private var progressDebounceTask: Task<Void, Never>?
    private var autoCropTask: Task<Void, Never>?
    private var openStartTime: CFAbsoluteTime = 0
    private var hasRecordedFirstPageMetric: Bool = false

    private struct RenderSnapshot: Sendable {
        var highlightsByPage: [Int: [Highlight]] = [:]
        var notesByHighlightId: [String: Note] = [:]
        var bookmarkedPageSet: Set<Int> = []
        var effectiveTheme: EffectiveTheme = .light
        var darkPageMode: DarkPageMode = .invert
        var preserveDarkModeImages: Bool = false
        var useHighContrastOutlines: Bool = false
    }

    private let renderSnapshotLock = NSLock()
    private nonisolated(unsafe) var renderSnapshot = RenderSnapshot()

    private var bookmarkedPageSet: Set<Int> = []
    private var highlightsByPage: [Int: [Highlight]] = [:]
    private var pagesWithOnScreenHighlights: Set<Int> = []
    private var transientAddNoteHighlightId: String?

    private func syncRenderSnapshot() {
        let snap = RenderSnapshot(
            highlightsByPage: highlightsByPage,
            notesByHighlightId: notesByHighlightId,
            bookmarkedPageSet: bookmarkedPageSet,
            effectiveTheme: effectiveTheme,
            darkPageMode: darkPageMode,
            preserveDarkModeImages: appSettings.darkPreserveImages && !(currentBook?.isScanned ?? false),
            useHighContrastOutlines: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        renderSnapshotLock.lock()
        renderSnapshot = snap
        renderSnapshotLock.unlock()
    }

    public init(database: AppDatabase, settings: AppSettings) {
        self.database = database
        self.appSettings = settings
        self.darkPageMode = settings.darkPageMode
        self.documentDelegate.annotationProvider = self
        syncRenderSnapshot()
    }

    public var currentPageLabel: String {
        guard currentPageIndex >= 0, currentPageIndex < pageLabels.count else {
            return "\(currentPageIndex + 1)"
        }
        return pageLabels[currentPageIndex]
    }

    public var isCurrentPageBookmarked: Bool {
        bookmarkedPageSet.contains(bookmarkTargetPageIndex())
    }

    public var currentChapterTitle: String? {
        findCurrentChapter(in: outlineNodes, currentPage: currentPageIndex)
    }

    /// Toolbar zoom label showing active fit mode plus real effective scale percentage.
    public var zoomIndicatorLabel: String {
        let pct = Int((effectiveScaleFactor * 100.0).rounded())
        switch viewState?.zoomMode ?? .fitWidth {
        case .fitWidth:
            return "Fit Width · \(pct)%"
        case .fitPage:
            return "Fit Page · \(pct)%"
        case .custom:
            return "\(pct)%"
        }
    }

    // MARK: - Open / Close Lifecycle

    public func openBook(
        item: LibraryBookItem,
        effectiveTheme: EffectiveTheme,
        darkPageMode: DarkPageMode,
        onMissingFile: @escaping () -> Void,
        onOpenError: @escaping (String) -> Void
    ) {
        closeCurrentBook()

        self.openStartTime = CFAbsoluteTimeGetCurrent()
        self.hasRecordedFirstPageMetric = false
        self.effectiveTheme = effectiveTheme
        self.darkPageMode = darkPageMode
        self.currentBook = item.book
        self.pageCount = item.book.pageCount
        self.coverPlaceholder = CoverGenerator.loadCachedCover(bookId: item.book.id)
        self.isLoading = true
        self.isLoaded = false
        self.history.clear()

        // Resolve security-scoped location without rehashing (Section 4.3 / 4.4)
        let locations = (try? database.fetchLocations(bookId: item.book.id)) ?? []
        var resolved: (url: URL, isSecurityScoped: Bool)?
        var matchedLocation: BookLocation?
        for loc in locations {
            if let r = ImportController.resolveBookLocation(loc, database: database) {
                resolved = r
                matchedLocation = loc
                break
            }
        }

        guard let resolved, let matchedLocation else {
            self.isLoading = false
            onMissingFile()
            return
        }

        self.currentLocation = matchedLocation
        self.resolvedFileURL = resolved.url
        self.isAccessingSecurityScopedURL = resolved.isSecurityScoped

        // Load saved view state, progress, bookmarks, highlights
        // Default "Crop margins" ON for fit modes (per-book remembered in book_view_state).
        let defaultCrop: CropMode = (appSettings.defaultZoom != .custom || (item.book.isScanned && appSettings.autoCropScanned)) ? .auto : .none
        let savedVS = (try? database.fetchViewState(bookId: item.book.id)) ?? BookViewState(
            bookId: item.book.id,
            layoutMode: appSettings.defaultLayout,
            coverOffset: appSettings.defaultCoverOffset,
            zoomMode: appSettings.defaultZoom,
            zoomScale: 1.0,
            rotation: 0,
            cropMode: defaultCrop
        )
        self.viewState = savedVS

        if let savedProg = try? database.fetchProgress(bookId: item.book.id) {
            self.pendingRestoreLocation = HistoryLocation(
                pageIndex: min(savedProg.pageIndex, max(0, item.book.pageCount - 1)),
                offsetInPage: savedProg.offsetInPage
            )
            self.currentPageIndex = self.pendingRestoreLocation!.pageIndex
            self.currentOffsetInPage = self.pendingRestoreLocation!.offsetInPage
        } else {
            self.pendingRestoreLocation = HistoryLocation(pageIndex: 0, offsetInPage: 0)
            self.currentPageIndex = 0
            self.currentOffsetInPage = 0
        }

        reloadAnnotationsFromDB(bookId: item.book.id)
        syncRenderSnapshot()
        try? database.markBookOpened(bookId: item.book.id)

        // Initialize PDFDocument OFF the main thread (Section 4.3 PERF-1)
        let fileURL = resolved.url
        let bookId = item.book.id
        Task { [weak self] in
            let doc = await Task.detached(priority: .userInitiated) {
                PDFDocument(url: fileURL)
            }.value

            guard let self, self.currentBook?.id == bookId else { return }
            guard let doc else {
                self.isLoading = false
                onOpenError("Unable to open this PDF: the file appears corrupted or unreadable.")
                return
            }

            doc.delegate = self.documentDelegate
            self.pdfDocument = doc

            if doc.isLocked {
                self.isLoading = false
                self.needsPassword = true
                self.passwordError = nil
                return
            }

            self.finishOpeningUnlockedDocument(doc)
        }
    }

    public func submitPassword(_ password: String) -> Bool {
        guard let doc = pdfDocument else { return false }
        if doc.unlock(withPassword: password) {
            self.unlockedPassword = password
            self.needsPassword = false
            self.passwordError = nil
            finishOpeningUnlockedDocument(doc)
            return true
        } else {
            self.passwordError = "Incorrect password. Please try again."
            return false
        }
    }

    public func cancelPasswordPrompt() {
        needsPassword = false
        passwordError = nil
        closeCurrentBook()
    }

    private func finishOpeningUnlockedDocument(_ doc: PDFDocument) {
        self.pageCount = doc.pageCount
        self.pageLabels = (0..<doc.pageCount).map { idx in
            if let lbl = doc.page(at: idx)?.label, !lbl.isEmpty {
                return lbl
            }
            return "\(idx + 1)"
        }
        self.outlineNodes = Self.buildOutlineTree(from: doc.outlineRoot, in: doc)

        // Attach annotation provider & existing crop/rotation to pages lazily or on initial window
        configureDocumentPages(doc)

        // Safely re-anchor any legacy highlights whose stored quads drifted (> 2 pt) due to the old
        // characterBounds(at:) bug, backing up the SQLite DB first and preserving all Linux-compatible fields.
        if let book = currentBook, !highlights.isEmpty {
            let entries = HighlightAnnotationFactory.verifyHighlights(
                forBook: book,
                in: doc,
                highlights: highlights,
                database: database,
                repair: true
            )
            if entries.contains(where: { $0.status == .repaired }) {
                reloadAnnotationsFromDB(bookId: book.id)
            }

            // Section 4.4: Idempotent load-time cleanup of any pre-existing overlapping duplicate highlights
            let dedupeSummary = HighlightAnnotationFactory.deduplicateBookHighlights(
                forBook: book,
                in: doc,
                highlights: highlights,
                database: database
            )
            if dedupeSummary.clustersMerged > 0 {
                reloadAnnotationsFromDB(bookId: book.id)
            }
        }

        // Install view-only native PDFAnnotation(.highlight) instances for all saved highlights
        syncHighlightAnnotations(in: doc)

        // Configure search controller
        if let url = resolvedFileURL {
            searchController.configure(
                url: url,
                password: unlockedPassword,
                pageCount: doc.pageCount,
                pageLabels: pageLabels,
                isKnownScanned: currentBook?.isScanned ?? false
            )
        }

        self.isLoading = false
        self.isLoaded = true

        // Apply document to PDFView immediately and jump to saved location
        if let pdfView {
            pdfView.attachDocument(doc, controller: self, restoreLocation: pendingRestoreLocation)
        }

        // Kick off background auto-crop if auto mode is enabled and crop boxes are not yet cached
        if let vs = viewState, vs.cropMode == .auto, vs.cropOdd == nil && vs.cropEven == nil {
            runBackgroundAutoCrop()
        }
    }

    public func recordFirstPageRenderedIfNeeded() {
        guard !hasRecordedFirstPageMetric, openStartTime > 0 else { return }
        hasRecordedFirstPageMetric = true
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - openStartTime) * 1000.0
        PerfLogger.shared.record(
            metric: "perf.open_first_page_ms",
            valueMs: elapsedMs,
            detail: "\(currentBook?.title ?? "") (\(pageCount)p)"
        )
    }

    public func closeCurrentBook() {
        flushProgressImmediately()
        progressDebounceTask?.cancel()
        progressDebounceTask = nil
        autoCropTask?.cancel()
        autoCropTask = nil
        autoHideOverlayTask?.cancel()
        autoHideOverlayTask = nil
        NSCursor.unhide()
        isOverlayToolbarVisible = false
        isHoveringOverlayToolbar = false
        searchController.reset()

        pdfView?.document = nil
        pdfDocument = nil
        outlineNodes = []
        bookmarks = []
        highlights = []
        notesByHighlightId = [:]
        bookmarkedPageSet = []
        highlightsByPage = [:]
        pagesWithOnScreenHighlights = []
        transientAddNoteHighlightId = nil
        activeTextSelection = nil
        selectedHighlight = nil
        hoveredNotePreview = nil
        editingNoteHighlight = nil
        isManualCropPresented = false
        pageLabels = []
        history.clear()
        unlockedPassword = nil
        needsPassword = false
        passwordError = nil
        isLoaded = false
        isLoading = false
        isSearchVisible = false
        isGoToPagePresented = false

        if isAccessingSecurityScopedURL, let url = resolvedFileURL {
            url.stopAccessingSecurityScopedResource()
        }
        isAccessingSecurityScopedURL = false
        resolvedFileURL = nil
        currentLocation = nil
        currentBook = nil
        viewState = nil
        syncRenderSnapshot()
    }

    // MARK: - Page Geometry & Auto-Crop

    private func configureDocumentPages(_ doc: PDFDocument) {
        guard let vs = viewState else { return }
        let total = doc.pageCount
        // Note: For large 500-page books, we only touch pages on-demand or quickly configure crop/rotation
        // without parsing content streams (bounds(for:.cropBox) is cheap O(1) dictionary metadata).
        for i in 0..<total {
            if let page = doc.page(at: i) as? FolioPDFPage {
                page.annotationProvider = self
                page.pageIndexHint = i
                page.ensureOriginalGeometryCaptured()
                page.applyInAppRotation(vs.rotation)
                page.applyNormalizedCrop(vs.activeCropRect(forPageIndex: i))
            }
        }
    }

    public func applyCurrentCropToPages(preservingPosition: Bool = true) {
        guard let doc = pdfDocument, let vs = viewState else { return }
        let savedLoc = HistoryLocation(pageIndex: currentPageIndex, offsetInPage: currentOffsetInPage)
        for i in 0..<doc.pageCount {
            if let page = doc.page(at: i) as? FolioPDFPage {
                page.annotationProvider = self
                page.pageIndexHint = i
                page.applyNormalizedCrop(vs.activeCropRect(forPageIndex: i))
            }
        }
        pdfView?.layoutDocumentView()
        pdfView?.recomputeScaleForCurrentMode()
        if preservingPosition {
            pdfView?.scrollTo(location: savedLoc, animated: false)
        }
    }

    public func toggleAutoCrop() {
        guard var vs = viewState else { return }
        if vs.cropMode == .auto {
            vs.cropMode = .none
            vs.updatedAt = FolioTime.nowMillis()
            self.viewState = vs
            try? database.saveViewState(vs)
            applyCurrentCropToPages(preservingPosition: true)
        } else {
            let wasManual = (vs.cropMode == .manual)
            vs.cropMode = .auto
            vs.updatedAt = FolioTime.nowMillis()
            self.viewState = vs
            try? database.saveViewState(vs)
            if !wasManual && (vs.cropOdd != nil || vs.cropEven != nil) {
                applyCurrentCropToPages(preservingPosition: true)
            } else {
                runBackgroundAutoCrop()
            }
        }
        if isImmersiveReading { revealOverlayToolbar() }
    }

    private func runBackgroundAutoCrop() {
        guard let url = resolvedFileURL, let bookId = currentBook?.id else { return }
        let password = unlockedPassword
        let isScanned = currentBook?.isScanned ?? false
        autoCropTask?.cancel()
        isAutoCropping = true
        autoCropTask = Task { [weak self] in
            let result = await AutoCropService.analyzeBook(url: url, password: password, isScanned: isScanned)
            guard let self, !Task.isCancelled, self.currentBook?.id == bookId else { return }
            self.isAutoCropping = false
            guard let result else { return }
            if var vs = self.viewState {
                vs.cropOdd = result.cropOdd
                vs.cropEven = result.cropEven
                vs.updatedAt = FolioTime.nowMillis()
                self.viewState = vs
                try? self.database.saveViewState(vs)
                if vs.cropMode == .auto {
                    self.applyCurrentCropToPages(preservingPosition: true)
                }
            }
        }
    }

    // MARK: - Layout, Zoom, Rotation, Theme

    public func setLayoutMode(_ mode: LayoutMode) {
        guard var vs = viewState else { return }
        let loc = HistoryLocation(pageIndex: currentPageIndex, offsetInPage: currentOffsetInPage)
        vs.layoutMode = mode
        vs.updatedAt = FolioTime.nowMillis()
        self.viewState = vs
        try? database.saveViewState(vs)
        pdfView?.applyViewState(vs, pageGapPt: appSettings.pageGapPt)
        pdfView?.scrollTo(location: loc, animated: false)
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func toggleCoverOffset() {
        guard var vs = viewState else { return }
        vs.coverOffset.toggle()
        vs.updatedAt = FolioTime.nowMillis()
        self.viewState = vs
        try? database.saveViewState(vs)
        pdfView?.applyViewState(vs, pageGapPt: appSettings.pageGapPt)
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func setZoomMode(_ mode: ZoomMode, customScale: Double? = nil) {
        guard var vs = viewState else { return }
        vs.zoomMode = mode
        if let customScale {
            vs.zoomScale = ZoomSteps.clamp(customScale)
        }
        vs.updatedAt = FolioTime.nowMillis()
        self.viewState = vs
        try? database.saveViewState(vs)
        pdfView?.applyZoom(mode: vs.zoomMode, customScale: vs.zoomScale, anchorInView: nil)
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func zoomIn() {
        let base = effectiveScaleFactor
        let next = ZoomSteps.nextZoomIn(from: base)
        setZoomMode(.custom, customScale: next)
    }

    public func zoomOut() {
        let base = effectiveScaleFactor
        let next = ZoomSteps.nextZoomOut(from: base)
        setZoomMode(.custom, customScale: next)
    }

    public func zoomActualSize() {
        setZoomMode(.custom, customScale: 1.0)
    }

    public func rotateLeft() {
        rotateBy(-90)
    }

    public func rotateRight() {
        rotateBy(90)
    }

    private func rotateBy(_ delta: Int) {
        guard var vs = viewState, let doc = pdfDocument else { return }
        vs.rotation = BookViewState.normalizeRotation(vs.rotation + delta)
        vs.updatedAt = FolioTime.nowMillis()
        self.viewState = vs
        try? database.saveViewState(vs)
        for i in 0..<doc.pageCount {
            if let page = doc.page(at: i) as? FolioPDFPage {
                page.applyInAppRotation(vs.rotation)
            }
        }
        pdfView?.layoutDocumentView()
        pdfView?.recomputeScaleForCurrentMode()
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func updateScaleReportedByView(_ newScale: Double, isUserGesture: Bool) {
        self.effectiveScaleFactor = newScale
        if isUserGesture, var vs = viewState {
            vs.zoomMode = .custom
            vs.zoomScale = ZoomSteps.clamp(newScale)
            vs.updatedAt = FolioTime.nowMillis()
            self.viewState = vs
            try? database.saveViewState(vs)
        }
    }

    public func applyTheme(_ theme: EffectiveTheme, darkPageMode: DarkPageMode) {
        self.effectiveTheme = theme
        self.darkPageMode = darkPageMode
        syncRenderSnapshot()
        if let doc = pdfDocument {
            syncHighlightAnnotations(in: doc)
        }
        pdfView?.applyTheme(theme, darkPageMode: darkPageMode)
    }

    public func updateAppSettings(_ settings: AppSettings, effectiveTheme: EffectiveTheme) {
        self.appSettings = settings
        self.effectiveTheme = effectiveTheme
        self.darkPageMode = settings.darkPageMode
        syncRenderSnapshot()
        if let doc = pdfDocument {
            syncHighlightAnnotations(in: doc)
        }
        pdfView?.applyTheme(effectiveTheme, darkPageMode: settings.darkPageMode)
        if let vs = viewState {
            pdfView?.applyViewState(vs, pageGapPt: settings.pageGapPt)
        }
    }

    // MARK: - Navigation & History (Section 2.5)

    /// Jump to a destination page (pushes current location onto back stack per Section 2.5).
    public func jumpToPage(_ targetPageIndex: Int, offsetInPage: Double = 0.0, recordHistory: Bool = true) {
        guard pageCount > 0 else { return }
        let clamped = min(max(targetPageIndex, 0), pageCount - 1)
        if recordHistory {
            let origin = HistoryLocation(pageIndex: currentPageIndex, offsetInPage: currentOffsetInPage)
            if origin.pageIndex != clamped || abs(origin.offsetInPage - offsetInPage) > 0.02 {
                history.recordJump(from: origin)
            }
        }
        let dest = HistoryLocation(pageIndex: clamped, offsetInPage: offsetInPage)
        self.currentPageIndex = dest.pageIndex
        self.currentOffsetInPage = dest.offsetInPage
        pdfView?.scrollTo(location: dest, animated: false)
        scheduleProgressSave()
    }

    public func jumpToOutlineNode(_ node: OutlineNode) {
        guard let pageIdx = node.pageIndex else { return }
        if let doc = pdfDocument, let page = doc.page(at: pageIdx), let pt = node.destinationPoint {
            let bounds = page.bounds(for: .cropBox)
            let offset: Double
            if bounds.height > 0 {
                offset = ReadingProgress.clampOffset(Double((bounds.maxY - pt.y) / bounds.height))
            } else {
                offset = 0
            }
            jumpToPage(pageIdx, offsetInPage: offset, recordHistory: true)
        } else {
            jumpToPage(pageIdx, offsetInPage: 0, recordHistory: true)
        }
    }

    public func jumpToFirstPage() {
        jumpToPage(0, offsetInPage: 0, recordHistory: true)
    }

    public func jumpToLastPage() {
        jumpToPage(max(0, pageCount - 1), offsetInPage: 0, recordHistory: true)
    }

    public func goBackInHistory() {
        let current = HistoryLocation(pageIndex: currentPageIndex, offsetInPage: currentOffsetInPage)
        guard let dest = history.goBack(from: current) else { return }
        jumpToPage(dest.pageIndex, offsetInPage: dest.offsetInPage, recordHistory: false)
    }

    public func goForwardInHistory() {
        let current = HistoryLocation(pageIndex: currentPageIndex, offsetInPage: currentOffsetInPage)
        guard let dest = history.goForward(from: current) else { return }
        jumpToPage(dest.pageIndex, offsetInPage: dest.offsetInPage, recordHistory: false)
    }

    public func recordExternalJumpOrigin() {
        history.recordJump(from: HistoryLocation(pageIndex: currentPageIndex, offsetInPage: currentOffsetInPage))
    }

    /// Section 2.5 Go to Page: exact PageLabel match first (case-insensitive), then 1-based numeric fallback.
    @discardableResult
    public func goToPageInput(_ rawInput: String) -> Bool {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, pageCount > 0 else {
            goToPageError = "Enter a page number or label."
            return false
        }

        // 1. Exact page label match (first exact case-sensitive, then case-insensitive)
        if let idx = pageLabels.firstIndex(of: trimmed) {
            goToPageError = nil
            jumpToPage(idx, offsetInPage: 0, recordHistory: true)
            return true
        }
        if let idx = pageLabels.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            goToPageError = nil
            jumpToPage(idx, offsetInPage: 0, recordHistory: true)
            return true
        }

        // 2. Fallback to 1-based numeric page index
        if let num = Int(trimmed), num >= 1, num <= pageCount {
            goToPageError = nil
            jumpToPage(num - 1, offsetInPage: 0, recordHistory: true)
            return true
        }

        goToPageError = "Page \"\(trimmed)\" is out of range (1–\(pageCount))."
        return false
    }

    public func nextPageOrScreen() {
        pdfView?.performNextPageOrScreen()
    }

    public func previousPageOrScreen() {
        pdfView?.performPreviousPageOrScreen()
    }

    // MARK: - Position Reporting & Debounced Persistence (Section 2.5)

    public func reportViewportPosition(pageIndex: Int, offsetInPage: Double) {
        guard isLoaded, pageCount > 0 else { return }
        let clampedPage = min(max(pageIndex, 0), pageCount - 1)
        let clampedOffset = (viewState?.layoutMode == .continuous) ? ReadingProgress.clampOffset(offsetInPage) : 0.0
        if clampedPage != currentPageIndex || abs(clampedOffset - currentOffsetInPage) > 0.002 {
            self.currentPageIndex = clampedPage
            self.currentOffsetInPage = clampedOffset
            scheduleProgressSave()
        }
    }

    private func scheduleProgressSave() {
        progressDebounceTask?.cancel()
        progressDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.flushProgressImmediately()
        }
    }

    public func flushProgressImmediately() {
        progressDebounceTask?.cancel()
        progressDebounceTask = nil
        guard let book = currentBook, pageCount > 0 else { return }
        let fraction = ReadingProgress.computeFraction(
            pageIndex: currentPageIndex,
            offsetInPage: currentOffsetInPage,
            pageCount: pageCount
        )
        let progress = ReadingProgress(
            bookId: book.id,
            pageIndex: currentPageIndex,
            offsetInPage: currentOffsetInPage,
            fraction: fraction,
            deviceId: appSettings.deviceId,
            updatedAt: FolioTime.nowMillis()
        )
        try? database.saveProgress(progress)
        onProgressSaved?()
    }

    // MARK: - Bookmarks (Section 2.7 P0)

    private func bookmarkTargetPageIndex() -> Int {
        // Section 2.7: in spread mode, applies to left page (or right page if left is empty, i.e. cover page 0).
        guard let vs = viewState, vs.layoutMode == .spread else { return currentPageIndex }
        if vs.coverOffset {
            if currentPageIndex == 0 { return 0 }
            return (currentPageIndex % 2 == 1) ? currentPageIndex : max(0, currentPageIndex - 1)
        } else {
            return (currentPageIndex % 2 == 0) ? currentPageIndex : max(0, currentPageIndex - 1)
        }
    }

    public func toggleBookmarkOnCurrentPage() {
        guard let book = currentBook else { return }
        let targetPage = bookmarkTargetPageIndex()
        let defaultTitle = findCurrentChapter(in: outlineNodes, currentPage: targetPage) ?? "Page \(pageLabel(for: targetPage))"
        _ = try? database.toggleBookmark(bookId: book.id, pageIndex: targetPage, defaultTitle: defaultTitle)
        reloadAnnotationsFromDB(bookId: book.id)
        pdfView?.needsDisplay = true
        pdfView?.documentView?.needsDisplay = true
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func renameBookmark(id: String, title: String) {
        guard let book = currentBook else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? database.renameBookmark(id: id, title: trimmed)
        reloadAnnotationsFromDB(bookId: book.id)
    }

    public func deleteBookmark(id: String) {
        guard let book = currentBook else { return }
        try? database.softDeleteBookmark(id: id)
        reloadAnnotationsFromDB(bookId: book.id)
        pdfView?.documentView?.needsDisplay = true
    }

    public func reloadAnnotationsFromDB(bookId: String) {
        let bms = (try? database.fetchBookmarks(bookId: bookId)) ?? []
        let hls = (try? database.fetchHighlights(bookId: bookId)) ?? []
        let nts = (try? database.fetchNotes(bookId: bookId)) ?? []
        self.bookmarks = bms
        self.highlights = hls
        self.notesByHighlightId = Dictionary(uniqueKeysWithValues: nts.map { ($0.highlightId, $0) })
        self.bookmarkedPageSet = Set(bms.map(\.pageIndex))
        self.highlightsByPage = Dictionary(grouping: hls, by: \.pageIndex)
        syncRenderSnapshot()
    }

    /// Synchronizes view-only native `PDFAnnotation(.highlight)` instances onto `doc` idempotently
    /// and notifies `PDFView.annotationsChanged(on:)` + invalidates page rects for every mutated page (R3).
    /// When `pageIndex` is provided, only that single page is updated (O(1)).
    public func syncHighlightAnnotations(
        in doc: PDFDocument? = nil,
        forPageIndex pageIndex: Int? = nil,
        forceInvalidate: Bool = false
    ) {
        guard let targetDoc = doc ?? pdfDocument else { return }
        let pagesToUpdate: Set<Int>
        if let pageIndex {
            pagesToUpdate = [pageIndex]
        } else {
            pagesToUpdate = pagesWithOnScreenHighlights.union(highlightsByPage.keys)
        }
        for idx in pagesToUpdate {
            guard idx >= 0, idx < targetDoc.pageCount, let page = targetDoc.page(at: idx) else { continue }
            let pageHighlights = highlightsByPage[idx] ?? []
            let mutated = HighlightAnnotationFactory.syncPageHighlights(
                on: page,
                highlights: pageHighlights,
                notesByHighlightId: notesByHighlightId,
                theme: effectiveTheme,
                darkPageMode: darkPageMode
            )
            if pageHighlights.isEmpty {
                pagesWithOnScreenHighlights.remove(idx)
            } else {
                pagesWithOnScreenHighlights.insert(idx)
            }
            if mutated || forceInvalidate {
                pdfView?.invalidateAnnotations(on: page)
            }
        }
    }

    private func guardWritableDatabase(actionDescription: String) -> Bool {
        if database.isReadOnly {
            let msg = "Cannot \(actionDescription): library database is open in read-only recovery mode."
            NSLog("[Folio] %@", msg)
            onError?(msg)
            return false
        }
        return true
    }

    // MARK: - Highlights & Notes (Section 2.7 P1)

    @discardableResult
    public func createHighlightFromCurrentSelection(
        color: HighlightColor? = nil,
        openNoteEditor: Bool = false
    ) -> Highlight? {
        guard let selection = activeTextSelection else {
            if openNoteEditor, let existing = selectedHighlight {
                transientAddNoteHighlightId = nil
                editingNoteHighlight = existing
                return existing
            }
            return nil
        }
        let livePDFSelection = pdfView?.currentSelection?.copy() as? PDFSelection
        let chosenColor = color ?? appSettings.defaultHighlightColor
        let result = createOrMergeHighlight(
            pageIndex: selection.pageIndex,
            quads: selection.quads,
            selectedText: selection.selectedText,
            color: chosenColor,
            pdfSelection: livePDFSelection,
            preserveExistingColor: openNoteEditor && color == nil,
            suppressAlreadyHighlightedToast: openNoteEditor
        )
        pdfView?.clearSelection()
        activeTextSelection = nil
        if openNoteEditor, let target = result.highlight {
            transientAddNoteHighlightId = result.wasNewlyCreated ? target.id : nil
            editingNoteHighlight = target
        }
        return result.highlight
    }

    @discardableResult
    public func createHighlight(
        pageIndex: Int,
        quads: [Quad],
        selectedText: String,
        color: HighlightColor
    ) -> Highlight? {
        createOrMergeHighlight(
            pageIndex: pageIndex,
            quads: quads,
            selectedText: selectedText,
            color: color,
            pdfSelection: nil,
            preserveExistingColor: false,
            suppressAlreadyHighlightedToast: false
        ).highlight
    }

    /// Section 4.2 merge-never-stack rule:
    /// - No overlap -> insert new highlight.
    /// - Contained in union of overlapping highlights E -> never insert; recolour differing members (or toast "Already highlighted").
    /// - Extends beyond / bridges E -> atomically merge into oldest survivor (union geometry, combined notes, soft-delete others).
    private func createOrMergeHighlight(
        pageIndex: Int,
        quads: [Quad],
        selectedText: String,
        color: HighlightColor,
        pdfSelection: PDFSelection?,
        preserveExistingColor: Bool,
        suppressAlreadyHighlightedToast: Bool
    ) -> (highlight: Highlight?, wasNewlyCreated: Bool) {
        guard let book = currentBook, !quads.isEmpty else { return (nil, false) }
        guard guardWritableDatabase(actionDescription: "save highlight") else { return (nil, false) }

        let existingOnPage = (highlightsByPage[pageIndex] ?? [])
            .filter { $0.deletedAt == nil }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        let overlapping = existingOnPage.filter { HighlightOverlap.overlaps($0.quads, quads) }

        // Case 1: No overlapping active highlights -> insert new row
        if overlapping.isEmpty {
            let now = FolioTime.nowMillis()
            let hl = Highlight(
                bookId: book.id,
                pageIndex: pageIndex,
                quads: quads,
                selectedText: selectedText,
                color: color,
                createdAt: now,
                updatedAt: now
            )
            do {
                try database.saveHighlight(hl)
            } catch {
                NSLog("[Folio] Failed to save highlight: %@", error.localizedDescription)
                onError?("Failed to save highlight: \(error.localizedDescription)")
                return (nil, false)
            }
            reloadAnnotationsFromDB(bookId: book.id)
            syncHighlightAnnotations(forPageIndex: pageIndex)
            redrawPDFPages()
            return (hl, true)
        }

        // Case 2: Selection is fully contained within the union of E -> never insert; recolour or no-op
        if HighlightOverlap.isContained(quads, in: overlapping.map(\.quads)) {
            var didRecolor = false
            if !preserveExistingColor {
                for existing in overlapping where existing.color != color {
                    changeHighlightColor(id: existing.id, color: color)
                    didRecolor = true
                }
            }
            if !didRecolor && !suppressAlreadyHighlightedToast {
                onToast?("Already highlighted")
            }
            let survivorId = overlapping[0].id
            let refreshed = highlights.first { $0.id == survivorId } ?? overlapping[0]
            return (refreshed, false)
        }

        // Case 3: Selection extends beyond E (partial overlap or bridges multiple highlights) -> merge into oldest survivor
        let survivor = overlapping[0]
        let absorbIds = overlapping.dropFirst().map(\.id)
        let page = pdfDocument?.page(at: pageIndex)
        let merged = HighlightAnnotationFactory.buildMergedGeometry(
            page: page,
            in: pdfDocument,
            existingHighlights: overlapping,
            newSelection: pdfSelection,
            newQuads: quads,
            newSelectedText: selectedText
        )
        let finalColor = preserveExistingColor ? survivor.color : color

        do {
            try database.mergeHighlights(
                survivorId: survivor.id,
                mergedQuads: merged.quads,
                mergedSelectedText: merged.selectedText,
                color: finalColor,
                absorbIds: absorbIds
            )
        } catch {
            NSLog("[Folio] Failed to merge highlights: %@", error.localizedDescription)
            onError?("Failed to merge highlights: \(error.localizedDescription)")
            return (nil, false)
        }

        if let selId = selectedHighlight?.id, absorbIds.contains(selId) {
            selectedHighlight = nil
        }
        reloadAnnotationsFromDB(bookId: book.id)
        syncHighlightAnnotations(forPageIndex: pageIndex, forceInvalidate: true)
        redrawPDFPages()
        let refreshed = highlights.first { $0.id == survivor.id }
        return (refreshed, false)
    }

    public func changeHighlightColor(id: String, color: HighlightColor) {
        guard let book = currentBook else { return }
        guard guardWritableDatabase(actionDescription: "change highlight color") else { return }
        let affectedPage = highlights.first(where: { $0.id == id })?.pageIndex
        do {
            try database.updateHighlightColor(id: id, color: color)
        } catch {
            NSLog("[Folio] Failed to update highlight color: %@", error.localizedDescription)
            onError?("Failed to update highlight color: \(error.localizedDescription)")
            return
        }
        reloadAnnotationsFromDB(bookId: book.id)
        if selectedHighlight?.id == id {
            selectedHighlight = highlights.first { $0.id == id }
        }
        syncHighlightAnnotations(forPageIndex: affectedPage)
        redrawPDFPages()
    }

    public func deleteHighlight(id: String) {
        guard let book = currentBook else { return }
        guard guardWritableDatabase(actionDescription: "delete highlight") else { return }
        let affectedPage = highlights.first(where: { $0.id == id })?.pageIndex
        do {
            try database.softDeleteHighlight(id: id)
        } catch {
            NSLog("[Folio] Failed to delete highlight: %@", error.localizedDescription)
            onError?("Failed to delete highlight: \(error.localizedDescription)")
            return
        }
        if selectedHighlight?.id == id { selectedHighlight = nil }
        if editingNoteHighlight?.id == id { editingNoteHighlight = nil }
        if hoveredNotePreview?.note.highlightId == id { hoveredNotePreview = nil }
        reloadAnnotationsFromDB(bookId: book.id)
        syncHighlightAnnotations(forPageIndex: affectedPage)
        redrawPDFPages()
    }

    public func deleteSelectedHighlight() {
        guard let hl = selectedHighlight else { return }
        deleteHighlight(id: hl.id)
    }

    public func saveNote(for highlightId: String, body: String) {
        guard let book = currentBook else { return }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if transientAddNoteHighlightId == highlightId && notesByHighlightId[highlightId] == nil {
                transientAddNoteHighlightId = nil
                deleteHighlight(id: highlightId)
            } else {
                transientAddNoteHighlightId = nil
                deleteNote(for: highlightId)
            }
            return
        }
        guard guardWritableDatabase(actionDescription: "save note") else { return }
        let affectedPage = highlights.first(where: { $0.id == highlightId })?.pageIndex
        let now = FolioTime.nowMillis()
        do {
            if var existing = notesByHighlightId[highlightId] {
                existing.body = String(body.folioNFC.prefix(Note.maxLength))
                existing.updatedAt = now
                existing.deletedAt = nil
                try database.saveNote(existing)
            } else {
                let note = Note(highlightId: highlightId, bookId: book.id, body: body, createdAt: now, updatedAt: now)
                try database.saveNote(note)
            }
        } catch {
            NSLog("[Folio] Failed to save note: %@", error.localizedDescription)
            onError?("Failed to save note: \(error.localizedDescription)")
            return
        }
        if transientAddNoteHighlightId == highlightId {
            transientAddNoteHighlightId = nil
        }
        reloadAnnotationsFromDB(bookId: book.id)
        syncHighlightAnnotations(forPageIndex: affectedPage, forceInvalidate: true)
        redrawPDFPages()
    }

    /// Cancels the note editor. Per N2, if the highlight was newly created by this Add Note action
    /// and still has no note, soft-delete it so Cancel does not leave behind a stray highlight.
    public func cancelNoteEditor(for highlightId: String) {
        editingNoteHighlight = nil
        if transientAddNoteHighlightId == highlightId {
            transientAddNoteHighlightId = nil
            if notesByHighlightId[highlightId] == nil {
                deleteHighlight(id: highlightId)
            }
        }
    }

    public func deleteNote(for highlightId: String) {
        guard let book = currentBook, let existing = notesByHighlightId[highlightId] else { return }
        guard guardWritableDatabase(actionDescription: "delete note") else { return }
        let affectedPage = highlights.first(where: { $0.id == highlightId })?.pageIndex
        do {
            try database.softDeleteNote(id: existing.id)
        } catch {
            NSLog("[Folio] Failed to delete note: %@", error.localizedDescription)
            onError?("Failed to delete note: \(error.localizedDescription)")
            return
        }
        if hoveredNotePreview?.note.id == existing.id { hoveredNotePreview = nil }
        reloadAnnotationsFromDB(bookId: book.id)
        syncHighlightAnnotations(forPageIndex: affectedPage, forceInvalidate: true)
        redrawPDFPages()
    }

    public func jumpToHighlight(_ highlight: Highlight) {
        let offset: Double
        if let doc = pdfDocument,
           let page = doc.page(at: highlight.pageIndex),
           let firstQuad = highlight.quads.first {
            let bounds = page.bounds(for: .cropBox)
            if bounds.height > 0 {
                let raw = Double((bounds.maxY - CGFloat(firstQuad.topEdgeY)) / bounds.height) - 0.15
                offset = ReadingProgress.clampOffset(raw)
            } else {
                offset = 0
            }
        } else {
            offset = 0
        }
        jumpToPage(highlight.pageIndex, offsetInPage: offset, recordHistory: true)
    }

    public func hitTestHighlight(pageIndex: Int, pdfPoint: CGPoint) -> Highlight? {
        guard let list = highlightsByPage[pageIndex], !list.isEmpty else { return nil }
        for hl in list.reversed() {
            for quad in hl.quads {
                if quad.boundingRect.insetBy(dx: -2, dy: -2).contains(pdfPoint) {
                    return hl
                }
            }
        }
        return nil
    }

    public func hitTestNotedHighlight(pageIndex: Int, pdfPoint: CGPoint, page: FolioPDFPage?) -> (Highlight, Note)? {
        guard let list = highlightsByPage[pageIndex], !list.isEmpty else { return nil }
        for hl in list.reversed() {
            guard let note = notesByHighlightId[hl.id], !note.body.isEmpty else { continue }
            if let page, let iconRect = page.noteIconRect(for: hl), iconRect.insetBy(dx: -4, dy: -4).contains(pdfPoint) {
                return (hl, note)
            }
            for quad in hl.quads where quad.boundingRect.insetBy(dx: -2, dy: -2).contains(pdfPoint) {
                return (hl, note)
            }
        }
        return nil
    }

    public func copyActiveSelectionText() {
        if let sel = activeTextSelection {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(sel.selectedText, forType: .string)
        } else if let hl = selectedHighlight {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hl.selectedText, forType: .string)
        }
    }

    // MARK: - Manual Crop (Section 2.3.3 P1)

    public func applyManualCrop(rect: CropRect, target: ManualCropTarget) {
        guard var vs = viewState else { return }
        let rounded = rect.roundedTo3Decimals()
        switch target {
        case .oddPages:
            vs.cropOdd = rounded
        case .evenPages:
            vs.cropEven = rounded
        case .allPages:
            vs.cropOdd = rounded
            vs.cropEven = rounded
        }
        vs.cropMode = .manual
        vs.updatedAt = FolioTime.nowMillis()
        self.viewState = vs
        try? database.saveViewState(vs)
        applyCurrentCropToPages(preservingPosition: true)
    }

    public func clearCrop() {
        guard var vs = viewState else { return }
        vs.cropMode = .none
        vs.updatedAt = FolioTime.nowMillis()
        self.viewState = vs
        try? database.saveViewState(vs)
        applyCurrentCropToPages(preservingPosition: true)
    }

    public func pageLabelsDictionary() -> [Int: String] {
        var map: [Int: String] = [:]
        for (i, label) in pageLabels.enumerated() {
            map[i] = label
        }
        return map
    }

    public func currentUnlockedPassword() -> String? {
        unlockedPassword
    }

    private func redrawPDFPages() {
        pdfView?.needsDisplay = true
        pdfView?.documentView?.needsDisplay = true
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func pageLabel(for index: Int) -> String {
        guard index >= 0, index < pageLabels.count else { return "\(index + 1)" }
        return pageLabels[index]
    }

    // MARK: - Search Integration

    private func scheduleRefitAfterLayoutChange() {
        DispatchQueue.main.async { [weak self] in
            self?.pdfView?.recomputeScaleForCurrentMode()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.pdfView?.recomputeScaleForCurrentMode()
        }
    }

    public func openSearchBar() {
        isSearchVisible = true
        scheduleRefitAfterLayoutChange()
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func closeSearchBar() {
        isSearchVisible = false
        searchController.clearResults()
        pdfView?.clearSearchHighlights()
        scheduleRefitAfterLayoutChange()
        if isImmersiveReading { scheduleOverlayAutoHide() }
    }

    public func presentGoToPage() {
        goToPageError = nil
        if isImmersiveReading {
            let wasVisible = isOverlayToolbarVisible
            revealOverlayToolbar()
            if !wasVisible {
                DispatchQueue.main.async { [weak self] in
                    self?.isGoToPagePresented = true
                }
                return
            }
        }
        isGoToPagePresented = true
    }

    public func jumpToSearchResult(at index: Int) {
        guard let match = searchController.selectResult(at: index),
              let doc = pdfDocument else { return }
        recordExternalJumpOrigin()
        pdfView?.showSearchMatches(
            allMatches: searchController.matches,
            currentMatch: match,
            in: doc
        )
    }

    public func nextSearchResult() {
        guard let idx = searchController.nextResultIndex() else { return }
        jumpToSearchResult(at: idx)
    }

    public func previousSearchResult() {
        guard let idx = searchController.previousResultIndex() else { return }
        jumpToSearchResult(at: idx)
    }

    // MARK: - Sidebar, Full-Screen & Overlay Auto-Hide Controls

    public func toggleSidebar() {
        isSidebarVisible.toggle()
        scheduleRefitAfterLayoutChange()
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func showSidebar(tab: SidebarTab) {
        selectedSidebarTab = tab
        isSidebarVisible = true
        scheduleRefitAfterLayoutChange()
        if isImmersiveReading { revealOverlayToolbar() }
    }

    public func toggleFocusMode() {
        isFocusMode.toggle()
        if isFocusMode {
            isSidebarVisible = false
            isOverlayToolbarVisible = false
            scheduleOverlayAutoHide()
        } else {
            autoHideOverlayTask?.cancel()
            isOverlayToolbarVisible = false
            NSCursor.unhide()
        }
    }

    public func toggleFullScreen(in window: NSWindow? = nil) {
        let target = window ?? pdfView?.window ?? NSApp.keyWindow
        target?.toggleFullScreen(nil)
    }

    /// Returns whether this window should enter native full screen automatically when opening a book.
    public func shouldRestoreFullScreen(for window: NSWindow) -> Bool {
        if ProcessInfo.processInfo.environment["FOLIO_START_FULLSCREEN"] == "0"
            || ProcessInfo.processInfo.arguments.contains("-FolioWindowedMode") {
            return false
        }
        if ProcessInfo.processInfo.environment["FOLIO_START_FULLSCREEN"] == "1" {
            return true
        }
        if let perWindow = rememberedFullScreenByWindow[window.windowNumber] {
            return perWindow
        }
        if UserDefaults.standard.object(forKey: Self.preferFullScreenDefaultsKey) != nil {
            return UserDefaults.standard.bool(forKey: Self.preferFullScreenDefaultsKey)
        }
        // Default: opening a book enters true full screen
        return true
    }

    public func recordWindowFullScreenPreference(_ enabled: Bool, windowNumber: Int) {
        rememberedFullScreenByWindow[windowNumber] = enabled
        UserDefaults.standard.set(enabled, forKey: Self.preferFullScreenDefaultsKey)
    }

    public func handleFullScreenChanged(
        isFullScreen: Bool,
        window: NSWindow,
        isTransitionFinished: Bool = true
    ) {
        self.isFullScreen = isFullScreen
        if !isClosingBookForLibrary {
            recordWindowFullScreenPreference(isFullScreen, windowNumber: window.windowNumber)
        } else if !isFullScreen && isTransitionFinished {
            isClosingBookForLibrary = false
        }

        if isFullScreen {
            // Hide chrome so only pages show edge to edge on dark background
            isSidebarVisible = false
            isOverlayToolbarVisible = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.backgroundColor = ThemeRenderer.shared.nsBackgroundColor(for: .dark)
            pdfView?.applyTheme(effectiveTheme, darkPageMode: darkPageMode)
            if isTransitionFinished {
                scheduleOverlayAutoHide()
            }
        } else {
            autoHideOverlayTask?.cancel()
            isOverlayToolbarVisible = false
            isHoveringOverlayToolbar = false
            NSCursor.unhide()
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.backgroundColor = .windowBackgroundColor
            pdfView?.applyTheme(effectiveTheme, darkPageMode: darkPageMode)
        }

        // Recompute fit-width / fit-page cleanly after full-screen transition (re-entrancy guarded)
        if isTransitionFinished {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pdfView?.recomputeScaleForCurrentMode()
                if let pdfView = self.pdfView,
                   !(window.firstResponder is NSTextView),
                   !(window.firstResponder is NSTextField) {
                    window.makeFirstResponder(pdfView)
                }
            }
        }
    }

    public func revealOverlayToolbar() {
        guard isImmersiveReading else { return }
        NSCursor.unhide()
        if !isOverlayToolbarVisible {
            isOverlayToolbarVisible = true
        }
        scheduleOverlayAutoHide()
    }

    public func notePointerActivity() {
        guard isImmersiveReading else { return }
        NSCursor.unhide()
        scheduleOverlayAutoHide()
    }

    public func setHoveringOverlayToolbar(_ hovering: Bool) {
        isHoveringOverlayToolbar = hovering
        if hovering {
            autoHideOverlayTask?.cancel()
            NSCursor.unhide()
        } else if isImmersiveReading {
            scheduleOverlayAutoHide()
        }
    }

    public func scheduleOverlayAutoHide() {
        autoHideOverlayTask?.cancel()
        guard isImmersiveReading else { return }
        autoHideOverlayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.0))
            guard let self, !Task.isCancelled, self.isImmersiveReading else { return }
            let keepToolbar = self.isHoveringOverlayToolbar
                || self.isGoToPagePresented
                || self.isManualCropPresented
                || self.editingNoteHighlight != nil
            if !keepToolbar {
                self.isOverlayToolbarVisible = false
                if !self.isSearchVisible && !self.isSidebarVisible {
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
            }
        }
    }

    public func prepareForReturnToLibrary() {
        autoHideOverlayTask?.cancel()
        NSCursor.unhide()
        isOverlayToolbarVisible = false
        isHoveringOverlayToolbar = false
        isFocusMode = false

        let targetWindow = pdfView?.window ?? NSApp.keyWindow
        if let window = targetWindow {
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.backgroundColor = .windowBackgroundColor
            if window.styleMask.contains(.fullScreen) {
                isClosingBookForLibrary = true
                isFullScreen = false
                window.toggleFullScreen(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    self?.isClosingBookForLibrary = false
                }
                return
            }
        }
        isFullScreen = false
    }

    public func handleEscape() {
        if let editing = editingNoteHighlight {
            cancelNoteEditor(for: editing.id)
            return
        }
        if isManualCropPresented {
            isManualCropPresented = false
            return
        }
        if selectedHighlight != nil {
            selectedHighlight = nil
            return
        }
        if activeTextSelection != nil {
            activeTextSelection = nil
            pdfView?.clearSelection()
            return
        }
        if isGoToPagePresented {
            isGoToPagePresented = false
            return
        }
        if isSearchVisible {
            closeSearchBar()
            return
        }
        if isFocusMode {
            toggleFocusMode()
            return
        }
        if let window = pdfView?.window ?? NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        pdfView?.clearSelection()
    }

    // MARK: - FolioPageAnnotationProvider (Thread-safe for PDFKit background tile rendering)

    public nonisolated func highlights(forPageIndex pageIndex: Int) -> [Highlight] {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.highlightsByPage[pageIndex] ?? []
    }

    public nonisolated func noteForHighlight(id: String) -> Note? {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.notesByHighlightId[id]
    }

    public nonisolated func isBookmarked(pageIndex: Int) -> Bool {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.bookmarkedPageSet.contains(pageIndex)
    }

    public nonisolated func currentEffectiveTheme() -> EffectiveTheme {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.effectiveTheme
    }

    public nonisolated func currentDarkPageMode() -> DarkPageMode {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.darkPageMode
    }

    public nonisolated func shouldPreserveDarkModeImages() -> Bool {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.preserveDarkModeImages
    }

    public nonisolated func shouldUseHighContrastOutlines() -> Bool {
        renderSnapshotLock.lock()
        defer { renderSnapshotLock.unlock() }
        return renderSnapshot.useHighContrastOutlines
    }

    // MARK: - Outline Helpers

    private static func buildOutlineTree(from root: PDFOutline?, in doc: PDFDocument, prefix: String = "o") -> [OutlineNode] {
        guard let root else { return [] }
        var nodes: [OutlineNode] = []
        for i in 0..<root.numberOfChildren {
            guard let child = root.child(at: i) else { continue }
            let id = "\(prefix)-\(i)"
            let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var pageIdx: Int?
            var destPt: CGPoint?
            if let dest = child.destination, let page = dest.page {
                pageIdx = doc.index(for: page)
                destPt = dest.point
            } else if let action = child.action as? PDFActionGoTo, let page = action.destination.page {
                pageIdx = doc.index(for: page)
                destPt = action.destination.point
            }
            let sub = buildOutlineTree(from: child, in: doc, prefix: id)
            nodes.append(OutlineNode(
                id: id,
                title: title.isEmpty ? "Untitled" : title,
                pageIndex: pageIdx,
                destinationPoint: destPt,
                children: sub
            ))
        }
        return nodes
    }

    private func findCurrentChapter(in nodes: [OutlineNode], currentPage: Int) -> String? {
        var bestTitle: String?
        func walk(_ list: [OutlineNode]) {
            for node in list {
                if let p = node.pageIndex, p <= currentPage {
                    bestTitle = node.title
                }
                if !node.children.isEmpty {
                    walk(node.children)
                }
            }
        }
        walk(nodes)
        return bestTitle
    }
}
