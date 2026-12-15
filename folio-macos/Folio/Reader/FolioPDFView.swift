import AppKit
import CoreImage
import FolioCore
import PDFKit
import SwiftUI

/// SwiftUI wrapper around `FolioPDFNSView` (Section 4.2 & 4.3).
struct FolioPDFViewRepresentable: NSViewRepresentable {
    @ObservedObject var controller: ReaderController

    func makeNSView(context: Context) -> FolioPDFNSView {
        let view = FolioPDFNSView()
        view.controller = controller
        controller.pdfView = view
        view.applyTheme(controller.effectiveTheme, darkPageMode: controller.darkPageMode)
        if let doc = controller.pdfDocument {
            view.attachDocument(
                doc,
                controller: controller,
                restoreLocation: HistoryLocation(
                    pageIndex: controller.currentPageIndex,
                    offsetInPage: controller.currentOffsetInPage
                )
            )
        }
        return view
    }

    func updateNSView(_ nsView: FolioPDFNSView, context: Context) {
        nsView.controller = controller
        controller.pdfView = nsView
        nsView.applyTheme(controller.effectiveTheme, darkPageMode: controller.darkPageMode)
    }
}

/// Dedicated delegate object for `FolioPDFNSView`.
/// IMPORTANT: Never assign `pdfView.delegate = pdfView` — `PDFView` forwards delegate calls such as
/// `PDFViewWillChangeScaleFactor:toScale:` to `self.delegate`, causing infinite recursion if self-delegated.
private final class FolioPDFViewDelegateProxy: NSObject, PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        let alert = NSAlert()
        alert.messageText = "Open External Link?"
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Custom PDFView subclass implementing Sections 2.3, 2.5, 2.8, 4.3, 4.6, 4.8.
public final class FolioPDFNSView: PDFView {
    public weak var controller: ReaderController?

    private let delegateProxy = FolioPDFViewDelegateProxy()
    private var currentZoomMode: ZoomMode = .fitWidth
    private var currentCustomScale: Double = 1.0
    private var currentLayoutMode: LayoutMode = .continuous
    private var isProgrammaticScaleChange = false
    private var isRecomputingScale = false
    private var isProgrammaticScroll = false
    private var lastTheme: EffectiveTheme?
    private var lastDarkPageMode: DarkPageMode?
    private var lastWasFullScreen: Bool = false
    private var accumulatedPaginatedOverscroll: CGFloat = 0
    private var accumulatedHorizontalSwipe: CGFloat = 0
    private var lastOverscrollTurnTime: CFAbsoluteTime = 0
    private var scrollObserver: NSObjectProtocol?
    private var pageObserver: NSObjectProtocol?
    private var scaleObserver: NSObjectProtocol?
    private var selectionObserver: NSObjectProtocol?
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownLocation: NSPoint = .zero
    private var lastFittedViewportSize: CGSize = .zero
    private var lastFittedPageDimensionsKey: String = ""
    private var currentOuterMarginPt: Double = FitScaleCalculator.defaultOuterMarginPt
    private var currentInterPageGapPt: Double = FitScaleCalculator.defaultInterPageGapPt

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonSetup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonSetup()
    }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
        if let scaleObserver { NotificationCenter.default.removeObserver(scaleObserver) }
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
    }

    private func commonSetup() {
        self.delegate = delegateProxy
        self.autoScales = false
        self.minScaleFactor = CGFloat(ZoomSteps.minScale)
        self.maxScaleFactor = CGFloat(ZoomSteps.maxScale)
        self.displaysPageBreaks = true
        self.pageShadowsEnabled = true
        self.interpolationQuality = .high
        self.wantsLayer = true

        pageObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged,
            object: self,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleViewportChanged()
            }
        }

        scaleObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewScaleChanged,
            object: self,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let s = Double(self.scaleFactor)
                self.controller?.updateScaleReportedByView(s, isUserGesture: !self.isProgrammaticScaleChange)
            }
        }

        selectionObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewSelectionChanged,
            object: self,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSelectionChanged()
            }
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    private func attachScrollObserverIfNeeded() {
        guard let sv = enclosingScrollViewInsidePDFView() else { return }
        sv.automaticallyAdjustsContentInsets = false
        sv.contentInsets = NSEdgeInsetsZero
        sv.scrollerStyle = .overlay
        guard scrollObserver == nil else { return }
        let clipView = sv.contentView
        clipView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleViewportChanged()
            }
        }
    }

    /// Keeps native vector rendering razor-sharp on Retina displays (`contentsScale == backingScaleFactor`).
    private func syncRetinaBackingScale() {
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.contentsScale = backingScale
        layer?.shouldRasterize = false
        if let docLayer = documentView?.layer {
            docLayer.contentsScale = backingScale
            docLayer.shouldRasterize = false
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncRetinaBackingScale()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncRetinaBackingScale()
    }

    private func enclosingScrollViewInsidePDFView() -> NSScrollView? {
        for sub in subviews {
            if let sv = sub as? NSScrollView {
                return sv
            }
        }
        return documentView?.enclosingScrollView
    }

    public func attachDocument(
        _ doc: PDFDocument,
        controller: ReaderController,
        restoreLocation: HistoryLocation?
    ) {
        self.controller = controller
        self.document = doc
        attachScrollObserverIfNeeded()

        if let vs = controller.viewState {
            applyViewState(vs, pageGapPt: controller.appSettings.pageGapPt)
        }
        applyTheme(controller.effectiveTheme, darkPageMode: controller.darkPageMode)

        if let loc = restoreLocation {
            scrollTo(location: loc, animated: false)
        }

        // Record PERF-1 once the view has laid out and painted its first frame
        DispatchQueue.main.async { [weak self] in
            self?.recomputeScaleForCurrentMode()
            if let loc = restoreLocation {
                self?.scrollTo(location: loc, animated: false)
            }
            self?.controller?.recordFirstPageRenderedIfNeeded()
        }
    }

    public func applyViewState(_ state: BookViewState, pageGapPt: Double) {
        self.currentLayoutMode = state.layoutMode
        self.currentZoomMode = state.zoomMode
        self.currentCustomScale = state.zoomScale

        switch state.layoutMode {
        case .single:
            displayMode = .singlePage
            displaysAsBook = false
        case .spread:
            displayMode = .twoUp
            displaysAsBook = state.coverOffset
        case .continuous:
            displayMode = .singlePageContinuous
            displaysAsBook = false
        }

        let margins = FitScaleCalculator.fitMargins(forPageGapPt: pageGapPt)
        self.currentOuterMarginPt = margins.outerMargin
        self.currentInterPageGapPt = margins.interPageGap
        let halfGap = CGFloat(margins.interPageGap / 2.0)
        let outer = CGFloat(margins.outerMargin)
        pageBreakMargins = NSEdgeInsets(top: outer, left: halfGap, bottom: outer, right: halfGap)
        displaysPageBreaks = margins.interPageGap > 0 || margins.outerMargin > 0
        pageShadowsEnabled = margins.interPageGap > 0

        attachScrollObserverIfNeeded()
        syncRetinaBackingScale()
        layoutDocumentView()
        applyZoom(mode: state.zoomMode, customScale: state.zoomScale, anchorInView: nil)
    }

    // MARK: - Manual Scale Calculation (Section 2.3.2 & 4.3)

    public func applyZoom(mode: ZoomMode, customScale: Double, anchorInView: NSPoint?) {
        self.currentZoomMode = mode
        self.currentCustomScale = ZoomSteps.clamp(customScale)
        let targetScale = computeTargetScale(mode: mode, customScale: self.currentCustomScale)
        setScaleFactor(targetScale, anchoredAt: anchorInView)
    }

    public func recomputeScaleForCurrentMode() {
        guard !isRecomputingScale else { return }
        guard document != nil else { return }
        guard currentZoomMode != .custom else { return }
        isRecomputingScale = true
        defer { isRecomputingScale = false }
        let target = computeTargetScale(mode: currentZoomMode, customScale: currentCustomScale)
        setScaleFactor(target, anchoredAt: nil)
    }

    /// Resolves the pages that form the active spread/row so Fit Width and Fit Page sum actual page widths.
    private func activeLayoutPages() -> [PDFPage] {
        guard let doc = document, doc.pageCount > 0 else { return [] }
        let anchor = currentPage ?? doc.page(at: 0)
        guard let anchor else { return [] }
        let idx = max(0, min(doc.index(for: anchor), doc.pageCount - 1))

        guard currentLayoutMode == .spread else {
            return [anchor]
        }

        // Two-page spread pair matching PDFView's displaysAsBook pairing
        let leftIdx: Int
        let rightIdx: Int
        if displaysAsBook {
            if idx == 0 {
                // Cover page shown solo; keep consistent 2-column sizing using page 0 + page 1 (or 2× page 0)
                let second = doc.page(at: min(1, doc.pageCount - 1)) ?? anchor
                return [anchor, second]
            } else if idx % 2 == 1 {
                leftIdx = idx
                rightIdx = min(idx + 1, doc.pageCount - 1)
            } else {
                leftIdx = max(idx - 1, 0)
                rightIdx = idx
            }
        } else {
            if idx % 2 == 0 {
                leftIdx = idx
                rightIdx = min(idx + 1, doc.pageCount - 1)
            } else {
                leftIdx = max(idx - 1, 0)
                rightIdx = idx
            }
        }

        let leftPage = doc.page(at: leftIdx) ?? anchor
        let rightPage = doc.page(at: rightIdx) ?? leftPage
        return [leftPage, rightPage]
    }

    private func unscaledViewportSize() -> CGSize {
        // Use unscaled viewport points (scrollView.contentSize when synced with bounds, else bounds.size).
        // Never use contentView.bounds.size because PDFView scales clipView.bounds with scaleFactor.
        if let sv = enclosingScrollViewInsidePDFView(),
           abs(sv.frame.width - bounds.width) <= 2,
           abs(sv.frame.height - bounds.height) <= 2,
           sv.contentSize.width > 40, sv.contentSize.height > 40 {
            return sv.contentSize
        }
        return bounds.size
    }

    private func computeTargetScale(mode: ZoomMode, customScale: Double) -> CGFloat {
        if mode == .custom {
            return CGFloat(ZoomSteps.clamp(customScale))
        }
        let pages = activeLayoutPages()
        guard !pages.isEmpty else { return 1.0 }

        let viewport = unscaledViewportSize()
        guard viewport.width > 40, viewport.height > 40 else { return 1.0 }

        let pageSizes = pages.map { page in
            FitScaleCalculator.displayPageSize(cropBox: page.bounds(for: .cropBox), rotation: page.rotation)
        }
        lastFittedViewportSize = viewport
        lastFittedPageDimensionsKey = pageSizes.map { String(format: "%.1fx%.1f", $0.width, $0.height) }.joined(separator: "+")

        let computed = FitScaleCalculator.computeScale(
            mode: mode,
            customScale: customScale,
            viewWidth: Double(viewport.width),
            viewHeight: Double(viewport.height),
            pageSizes: pageSizes,
            outerMargin: currentOuterMarginPt,
            interPageGap: currentInterPageGapPt
        )
        return CGFloat(computed)
    }

    private func setScaleFactor(_ target: CGFloat, anchoredAt anchorInView: NSPoint?) {
        let clamped = CGFloat(ZoomSteps.clamp(Double(target)))
        guard abs(clamped - scaleFactor) > 0.001 else {
            controller?.updateScaleReportedByView(Double(clamped), isUserGesture: false)
            return
        }

        let wasRecomputing = isRecomputingScale
        isRecomputingScale = true
        defer { isRecomputingScale = wasRecomputing }

        // Preserve content point under anchor (pointer or viewport center) per Section 2.3.2
        let anchorPoint = anchorInView ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let anchorPage = page(for: anchorPoint, nearest: true)
        let pagePoint = anchorPage.map { convert(anchorPoint, to: $0) }

        isProgrammaticScaleChange = true
        self.scaleFactor = clamped
        isProgrammaticScaleChange = false

        if let anchorInView, let anchorPage, let pagePoint, let scrollView = enclosingScrollViewInsidePDFView() {
            let newViewPoint = convert(pagePoint, from: anchorPage)
            let dx = newViewPoint.x - anchorInView.x
            let dy = newViewPoint.y - anchorInView.y
            var clipOrigin = scrollView.contentView.bounds.origin
            clipOrigin.x += dx
            clipOrigin.y += dy
            scrollView.contentView.scroll(to: clipOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else if currentLayoutMode == .continuous, let anchorPage, let pagePoint, let scrollView = enclosingScrollViewInsidePDFView() {
            let newViewPoint = convert(pagePoint, from: anchorPage)
            let dx = newViewPoint.x - anchorPoint.x
            let dy = newViewPoint.y - anchorPoint.y
            var clipOrigin = scrollView.contentView.bounds.origin
            clipOrigin.x += dx
            clipOrigin.y += dy
            scrollView.contentView.scroll(to: clipOrigin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        controller?.updateScaleReportedByView(Double(self.scaleFactor), isUserGesture: false)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !inLiveResize {
            recomputeScaleForCurrentMode()
        }
    }

    public override func layout() {
        super.layout()
        if !inLiveResize && currentZoomMode != .custom {
            let viewport = unscaledViewportSize()
            if abs(viewport.width - lastFittedViewportSize.width) > 1.0
                || abs(viewport.height - lastFittedViewportSize.height) > 1.0 {
                recomputeScaleForCurrentMode()
            }
        }
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        recomputeScaleForCurrentMode()
    }

    // MARK: - Theme Core Image Filters (Section 2.4 & 4.6)

    public func applyTheme(_ theme: EffectiveTheme, darkPageMode: DarkPageMode) {
        let isFullScreen = (controller?.isFullScreen ?? false) || (window?.styleMask.contains(.fullScreen) ?? false)
        if lastTheme == theme && lastDarkPageMode == darkPageMode && lastWasFullScreen == isFullScreen && documentView?.contentFilters.isEmpty == (theme == .light) {
            return
        }
        lastTheme = theme
        lastDarkPageMode = darkPageMode
        lastWasFullScreen = isFullScreen

        // In native full-screen reading, surround pages with a clean dark edge-to-edge canvas (#1C1C1E)
        let bg = isFullScreen
            ? ThemeRenderer.shared.nsBackgroundColor(for: .dark)
            : ThemeRenderer.shared.nsBackgroundColor(for: theme)
        self.backgroundColor = bg
        if let scrollView = enclosingScrollViewInsidePDFView() {
            scrollView.drawsBackground = true
            scrollView.backgroundColor = bg
        }
        if isFullScreen {
            window?.backgroundColor = bg
        }

        let filters = ThemeRenderer.shared.contentFilters(for: theme, darkPageMode: darkPageMode)
        if let docView = self.documentView {
            docView.wantsLayer = true
            docView.layerUsesCoreImageFilters = !filters.isEmpty
            docView.contentFilters = filters
            docView.needsDisplay = true
        }
        syncRetinaBackingScale()
        self.needsDisplay = true
    }

    // MARK: - Scrolling & Position Restore

    public func scrollTo(location: HistoryLocation, animated: Bool) {
        guard let doc = document,
              location.pageIndex >= 0,
              location.pageIndex < doc.pageCount,
              let targetPage = doc.page(at: location.pageIndex) else { return }

        isProgrammaticScroll = true
        defer {
            DispatchQueue.main.async { [weak self] in
                self?.isProgrammaticScroll = false
            }
        }

        let box = targetPage.bounds(for: .cropBox)
        if currentLayoutMode == .continuous {
            let yInPage = box.maxY - CGFloat(ReadingProgress.clampOffset(location.offsetInPage)) * box.height
            let dest = PDFDestination(page: targetPage, at: NSPoint(x: box.minX, y: yInPage))
            go(to: dest)
        } else {
            go(to: targetPage)
            // When Fit Width makes a paginated page taller than the viewport, align to top of page
            if let sv = enclosingScrollViewInsidePDFView(), let docView = sv.documentView {
                let clip = sv.contentView
                let topY: CGFloat = docView.isFlipped ? 0 : max(0, docView.bounds.height - clip.bounds.height)
                var origin = clip.bounds.origin
                origin.y = topY
                clip.scroll(to: origin)
                sv.reflectScrolledClipView(clip)
            }
        }
    }

    private func handleViewportChanged() {
        guard !isProgrammaticScroll, let doc = document else { return }

        // Section 2.3.1: In continuous mode, current page is the page under the vertical midline of the viewport.
        let activePage: PDFPage?
        if currentLayoutMode == .continuous {
            let midPoint = NSPoint(x: bounds.midX, y: bounds.midY)
            activePage = page(for: midPoint, nearest: true) ?? currentPage
        } else {
            if let cur = currentPage, visiblePages.contains(cur) {
                activePage = cur
            } else {
                activePage = visiblePages.first ?? currentPage
            }
        }

        guard let activePage else { return }
        let idx = doc.index(for: activePage)
        guard idx >= 0 && idx < doc.pageCount else { return }

        var offsetInPage: Double = 0.0
        if currentLayoutMode == .continuous {
            // Top of viewport mapped into activePage PDF coordinates (origin bottom-left, y up)
            let topPointInView = NSPoint(x: bounds.midX, y: bounds.maxY)
            let topInPage = convert(topPointInView, to: activePage)
            let box = activePage.bounds(for: .cropBox)
            if box.height > 0 {
                let rawOffset = Double((box.maxY - topInPage.y) / box.height)
                offsetInPage = ReadingProgress.clampOffset(rawOffset)
            }
        }

        controller?.reportViewportPosition(pageIndex: idx, offsetInPage: offsetInPage)

        // If page dimensions changed (e.g. cover vs body spread or landscape page), refit cleanly
        if currentZoomMode != .custom {
            let dimsKey = activeLayoutPages().map { page in
                let sz = FitScaleCalculator.displayPageSize(cropBox: page.bounds(for: .cropBox), rotation: page.rotation)
                return String(format: "%.1fx%.1f", sz.width, sz.height)
            }.joined(separator: "+")
            if dimsKey != lastFittedPageDimensionsKey {
                recomputeScaleForCurrentMode()
            }
        }
    }

    // MARK: - Page Turning & Keyboard Shortcuts (Section 2.8)

    public func performNextPageOrScreen() {
        let t0 = CFAbsoluteTimeGetCurrent()
        if currentLayoutMode == .continuous {
            scrollContinuous(byViewportFraction: 0.90)
        } else {
            if canGoToNextPage {
                goToNextPage(nil)
            }
        }
        DispatchQueue.main.async {
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            PerfLogger.shared.record(metric: "perf.page_turn_ms", valueMs: ms, detail: "next")
        }
    }

    public func performPreviousPageOrScreen() {
        let t0 = CFAbsoluteTimeGetCurrent()
        if currentLayoutMode == .continuous {
            scrollContinuous(byViewportFraction: -0.90)
        } else {
            if canGoToPreviousPage {
                goToPreviousPage(nil)
            }
        }
        DispatchQueue.main.async {
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            PerfLogger.shared.record(metric: "perf.page_turn_ms", valueMs: ms, detail: "prev")
        }
    }

    private func scrollContinuous(byPoints deltaDown: CGFloat) {
        guard let sv = enclosingScrollViewInsidePDFView(), let docView = sv.documentView else { return }
        let clip = sv.contentView
        let isFlipped = docView.isFlipped
        var origin = clip.bounds.origin
        origin.y += isFlipped ? deltaDown : -deltaDown
        let maxY = max(0, docView.bounds.height - clip.bounds.height)
        origin.y = min(max(origin.y, 0), maxY)
        clip.scroll(to: origin)
        sv.reflectScrolledClipView(clip)
    }

    private func scrollContinuous(byViewportFraction fraction: CGFloat) {
        let h = enclosingScrollViewInsidePDFView()?.contentView.bounds.height ?? bounds.height
        scrollContinuous(byPoints: h * fraction)
    }

    private func isTextInputFocused() -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    public override func keyDown(with event: NSEvent) {
        // Section 2.8.4 conflict rule: never hijack reading keys when a text field has focus
        if isTextInputFocused() {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode

        // Escape
        if keyCode == 53 {
            controller?.handleEscape()
            return
        }

        // Delete / Backspace: delete selected highlight (Section 2.8.4)
        if (keyCode == 51 || keyCode == 117), flags.isDisjoint(with: [.command, .control, .option]),
           controller?.selectedHighlight != nil {
            controller?.deleteSelectedHighlight()
            return
        }

        // Digit 1–5 while text selection exists -> highlight in color 1..5 (Section 2.8.4)
        if flags.isDisjoint(with: [.command, .control, .option, .shift]),
           controller?.activeTextSelection != nil,
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let digit = Int(chars),
           let color = HighlightColor.fromShortcutDigit(digit) {
            _ = controller?.createHighlightFromCurrentSelection(color: color)
            return
        }

        // Home (115) / Cmd+Up (126) -> First page (pushes history)
        if keyCode == 115 || (keyCode == 126 && flags.contains(.command)) {
            controller?.jumpToFirstPage()
            return
        }

        // End (119) / Cmd+Down (125) -> Last page (pushes history)
        if keyCode == 119 || (keyCode == 125 && flags.contains(.command)) {
            controller?.jumpToLastPage()
            return
        }

        // Space (49) / Shift+Space
        if keyCode == 49 && !flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option) {
            if flags.contains(.shift) {
                performPreviousPageOrScreen()
            } else {
                performNextPageOrScreen()
            }
            return
        }

        // Page Down (121) / Page Up (116)
        if keyCode == 121 {
            performNextPageOrScreen()
            return
        }
        if keyCode == 116 {
            performPreviousPageOrScreen()
            return
        }

        // Arrow keys without Cmd/Ctrl/Option
        if flags.isDisjoint(with: [.command, .control, .option]) {
            switch keyCode {
            case 124: // Right arrow -> Next page / pair
                if canGoToNextPage {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    goToNextPage(nil)
                    DispatchQueue.main.async {
                        PerfLogger.shared.record(metric: "perf.page_turn_ms", valueMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0, detail: "right")
                    }
                }
                return
            case 123: // Left arrow -> Previous page / pair
                if canGoToPreviousPage {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    goToPreviousPage(nil)
                    DispatchQueue.main.async {
                        PerfLogger.shared.record(metric: "perf.page_turn_ms", valueMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0, detail: "left")
                    }
                }
                return
            case 125: // Down arrow: 40pt scroll in continuous, next page in paginated (Section 2.8.2)
                if currentLayoutMode == .continuous {
                    scrollContinuous(byPoints: 40)
                } else {
                    performNextPageOrScreen()
                }
                return
            case 126: // Up arrow: 40pt scroll in continuous, prev page in paginated (Section 2.8.2)
                if currentLayoutMode == .continuous {
                    scrollContinuous(byPoints: -40)
                } else {
                    performPreviousPageOrScreen()
                }
                return
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Trackpad & Mouse Gestures (Section 2.8.5)

    public override func scrollWheel(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Cmd + scroll wheel: zoom anchored at pointer (Section 2.8.5 P0)
        if flags.contains(.command) {
            let delta = event.scrollingDeltaY
            if abs(delta) > 0.01 {
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? (1.0 + delta * 0.008) : (delta > 0 ? 1.1 : 1.0 / 1.1)
                let newScale = ZoomSteps.clamp(Double(scaleFactor * factor))
                let anchor = convert(event.locationInWindow, from: nil)
                currentZoomMode = .custom
                currentCustomScale = newScale
                setScaleFactor(CGFloat(newScale), anchoredAt: anchor)
                controller?.updateScaleReportedByView(newScale, isUserGesture: true)
            }
            return
        }

        // Paginated modes: horizontal two-finger swipe to turn pages (Section 2.8.5 P1)
        if currentLayoutMode != .continuous,
           abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.3,
           abs(event.scrollingDeltaX) > 1.0 {
            let now = CFAbsoluteTimeGetCurrent()
            accumulatedHorizontalSwipe += event.scrollingDeltaX
            if abs(accumulatedHorizontalSwipe) >= 48.0 && (now - lastOverscrollTurnTime) > 0.35 {
                let forward = accumulatedHorizontalSwipe < 0
                accumulatedHorizontalSwipe = 0
                lastOverscrollTurnTime = now
                if forward {
                    performNextPageOrScreen()
                } else {
                    performPreviousPageOrScreen()
                }
                return
            }
            if event.phase == .ended || event.momentumPhase == .ended {
                accumulatedHorizontalSwipe = 0
            }
            return
        }

        // Paginated modes: scroll within page, turn page after overscrolling past edge >= 15% of page height (Section 2.8.5 P0)
        if currentLayoutMode != .continuous, let sv = enclosingScrollViewInsidePDFView(), let docView = sv.documentView {
            let clip = sv.contentView
            let maxY = max(0, docView.bounds.height - clip.bounds.height)
            let isFlipped = docView.isFlipped
            let atTop = isFlipped ? (clip.bounds.origin.y <= 1) : (clip.bounds.origin.y >= maxY - 1)
            let atBottom = isFlipped ? (clip.bounds.origin.y >= maxY - 1) : (clip.bounds.origin.y <= 1)

            let dy = event.scrollingDeltaY // positive when scrolling up/natural down
            let threshold = max(bounds.height * 0.15, 60)
            let now = CFAbsoluteTimeGetCurrent()

            if (atBottom && dy < 0) || (atTop && dy > 0) {
                accumulatedPaginatedOverscroll += dy
                if abs(accumulatedPaginatedOverscroll) >= threshold && (now - lastOverscrollTurnTime) > 0.35 {
                    let forward = accumulatedPaginatedOverscroll < 0
                    accumulatedPaginatedOverscroll = 0
                    lastOverscrollTurnTime = now
                    if forward {
                        performNextPageOrScreen()
                    } else {
                        performPreviousPageOrScreen()
                    }
                    return
                }
            } else {
                accumulatedPaginatedOverscroll = 0
            }
            if event.phase == .ended || event.momentumPhase == .ended {
                accumulatedPaginatedOverscroll = 0
            }
        }

        super.scrollWheel(with: event)
    }

    public override func magnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        let target = ZoomSteps.clamp(Double(scaleFactor * (1.0 + event.magnification)))
        currentZoomMode = .custom
        currentCustomScale = target
        setScaleFactor(CGFloat(target), anchoredAt: anchor)
        controller?.updateScaleReportedByView(target, isUserGesture: true)
    }

    /// Section 2.8.5 P1: Two-finger double tap (smart zoom) toggles between fit page and fit width.
    public override func smartMagnify(with event: NSEvent) {
        if currentZoomMode == .fitWidth {
            controller?.setZoomMode(.fitPage)
        } else {
            controller?.setZoomMode(.fitWidth)
        }
    }

    /// Section 2.8.5 P1: Mouse back/forward side buttons navigate history stack.
    public override func otherMouseDown(with event: NSEvent) {
        switch event.buttonNumber {
        case 3:
            controller?.goBackInHistory()
        case 4:
            controller?.goForwardInHistory()
        default:
            super.otherMouseDown(with: event)
        }
    }

    // MARK: - Text Selection, Highlight Hit-Testing, and Note Hover (Section 2.7 & 3.4)

    private func handleSelectionChanged() {
        guard let doc = document,
              let sel = currentSelection,
              let firstPage = sel.pages.first else {
            controller?.activeTextSelection = nil
            return
        }

        // Section 2.7: Cross-page selection truncates at the end of the starting page in v1
        let pageIndex = doc.index(for: firstPage)
        guard pageIndex >= 0 else {
            controller?.activeTextSelection = nil
            return
        }

        // Build unrotated PDF user-space quads via selectionsByLine() + bounds(for:)
        // (avoids PDFKit's characterBounds(at:) index divergence from page.string on tables/ligatures).
        let quads = HighlightAnnotationFactory.quads(from: sel, on: firstPage)
        let normalized = HighlightAnnotationFactory.normalizedSelectionText(from: sel, on: firstPage)

        guard !quads.isEmpty, !normalized.isEmpty else {
            controller?.activeTextSelection = nil
            return
        }

        // Compute top-center anchor in SwiftUI overlay coordinates (top-left origin)
        let selPDFRect = quads.map(\.boundingRect).reduce(CGRect.null) { $0.union($1) }
        let topMidPDF = NSPoint(x: selPDFRect.midX, y: selPDFRect.maxY)
        let ptInView = convert(topMidPDF, from: firstPage)
        let swiftUIAnchor = CGPoint(x: ptInView.x, y: bounds.height - ptInView.y)

        controller?.selectedHighlight = nil
        controller?.activeTextSelection = ActiveTextSelection(
            pageIndex: pageIndex,
            quads: quads,
            selectedText: normalized,
            anchorPointInView: swiftUIAnchor
        )
    }

    public override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let upPoint = convert(event.locationInWindow, from: nil)
        let dragDistance = hypot(upPoint.x - mouseDownLocation.x, upPoint.y - mouseDownLocation.y)

        // Single click (no drag) -> check if clicking an existing highlight
        if dragDistance < 4.0,
           currentSelection == nil || (currentSelection?.string ?? "").isEmpty,
           let doc = document,
           let targetPage = page(for: upPoint, nearest: false) {
            let pageIndex = doc.index(for: targetPage)
            let pdfPoint = convert(upPoint, to: targetPage)
            if let hit = controller?.hitTestHighlight(pageIndex: pageIndex, pdfPoint: pdfPoint) {
                let anchor = CGPoint(x: upPoint.x, y: bounds.height - upPoint.y)
                controller?.selectedHighlightAnchor = anchor
                controller?.selectedHighlight = hit
                return
            }
            controller?.selectedHighlight = nil
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        if controller?.isImmersiveReading == true {
            controller?.notePointerActivity()
            // Pointer moving to top edge reveals the overlaid toolbar without pushing pages down
            let distFromTop = bounds.height - pt.y
            if distFromTop <= 16.0 {
                controller?.revealOverlayToolbar()
            }
        }
        guard let doc = document,
              let targetPage = page(for: pt, nearest: false) else {
            controller?.hoveredNotePreview = nil
            return
        }
        let pageIndex = doc.index(for: targetPage)
        let pdfPoint = convert(pt, to: targetPage)
        if let (_, note) = controller?.hitTestNotedHighlight(
            pageIndex: pageIndex,
            pdfPoint: pdfPoint,
            page: targetPage as? FolioPDFPage
        ) {
            let swiftUIAnchor = CGPoint(x: pt.x, y: bounds.height - pt.y)
            controller?.hoveredNotePreview = (note: note, anchor: swiftUIAnchor)
        } else {
            controller?.hoveredNotePreview = nil
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.hoveredNotePreview = nil
    }

    /// Invalidates PDFKit's cached annotation tiles and display rect for `page` after annotation changes (R3).
    public func invalidateAnnotations(on page: PDFPage) {
        annotationsChanged(on: page)
        let pageRectInView = convert(page.bounds(for: .cropBox), from: page)
        if !pageRectInView.isNull && !pageRectInView.isEmpty {
            setNeedsDisplay(pageRectInView)
            if let docView = documentView {
                let rectInDoc = convert(pageRectInView, to: docView)
                docView.setNeedsDisplay(rectInDoc)
            }
        } else {
            needsDisplay = true
            documentView?.needsDisplay = true
        }
    }

    // MARK: - Context Menu Interception (Prevents PDFKit in-memory _removeMarkup:/_addNote: bypassing SQLite)

    private var contextMenuHighlight: Highlight?

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "Folio")
        let clickPt = convert(event.locationInWindow, from: nil)
        contextMenuHighlight = nil

        // 1. Active text selection menu
        if let sel = controller?.activeTextSelection, !sel.selectedText.isEmpty {
            let copyItem = NSMenuItem(title: "Copy", action: #selector(contextCopySelection), keyEquivalent: "")
            copyItem.target = self
            menu.addItem(copyItem)

            let hlMenu = NSMenu(title: "Highlight")
            for color in HighlightColor.allCases {
                let item = NSMenuItem(
                    title: color.rawValue.capitalized,
                    action: #selector(contextHighlightSelection(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = color.rawValue
                hlMenu.addItem(item)
            }
            let hlParent = NSMenuItem(title: "Highlight", action: nil, keyEquivalent: "")
            hlParent.submenu = hlMenu
            menu.addItem(hlParent)

            let addNoteItem = NSMenuItem(title: "Add Note…", action: #selector(contextAddNoteToSelection), keyEquivalent: "")
            addNoteItem.target = self
            menu.addItem(addNoteItem)
            menu.addItem(.separator())
        } else if let doc = document,
                  let targetPage = page(for: clickPt, nearest: false) {
            // 2. Existing Folio highlight hit-test menu (routes Remove/Recolor/Note through ReaderController + SQLite)
            let pageIndex = doc.index(for: targetPage)
            let pdfPoint = convert(clickPt, to: targetPage)
            if let hit = controller?.hitTestHighlight(pageIndex: pageIndex, pdfPoint: pdfPoint) {
                contextMenuHighlight = hit
                let hasNote = controller?.notesByHighlightId[hit.id] != nil

                let removeItem = NSMenuItem(title: "Remove Highlight", action: #selector(contextRemoveHighlight), keyEquivalent: "")
                removeItem.target = self
                menu.addItem(removeItem)

                let colorMenu = NSMenu(title: "Change Color")
                for color in HighlightColor.allCases {
                    let item = NSMenuItem(
                        title: color.rawValue.capitalized,
                        action: #selector(contextChangeHighlightColor(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.representedObject = color.rawValue
                    item.state = (color == hit.color) ? .on : .off
                    colorMenu.addItem(item)
                }
                let colorParent = NSMenuItem(title: "Change Color", action: nil, keyEquivalent: "")
                colorParent.submenu = colorMenu
                menu.addItem(colorParent)

                let noteItem = NSMenuItem(
                    title: hasNote ? "Edit Note…" : "Add Note…",
                    action: #selector(contextEditHighlightNote),
                    keyEquivalent: ""
                )
                noteItem.target = self
                menu.addItem(noteItem)

                if hasNote {
                    let delNoteItem = NSMenuItem(title: "Delete Note", action: #selector(contextDeleteHighlightNote), keyEquivalent: "")
                    delNoteItem.target = self
                    menu.addItem(delNoteItem)
                }

                let copyHLItem = NSMenuItem(title: "Copy Text", action: #selector(contextCopyHighlightText), keyEquivalent: "")
                copyHLItem.target = self
                menu.addItem(copyHLItem)
                menu.addItem(.separator())
            }
        }

        // 3. Safe Folio zoom & navigation items (routed through ReaderController so BookViewState stays in sync)
        let fitW = NSMenuItem(title: "Fit Width", action: #selector(contextFitWidth), keyEquivalent: "")
        fitW.target = self
        menu.addItem(fitW)

        let fitP = NSMenuItem(title: "Fit Page", action: #selector(contextFitPage), keyEquivalent: "")
        fitP.target = self
        menu.addItem(fitP)

        let zoomInItem = NSMenuItem(title: "Zoom In", action: #selector(contextZoomIn), keyEquivalent: "")
        zoomInItem.target = self
        menu.addItem(zoomInItem)

        let zoomOutItem = NSMenuItem(title: "Zoom Out", action: #selector(contextZoomOut), keyEquivalent: "")
        zoomOutItem.target = self
        menu.addItem(zoomOutItem)

        return menu
    }

    @objc private func contextCopySelection() {
        controller?.copyActiveSelectionText()
    }

    @objc private func contextHighlightSelection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let color = HighlightColor(rawValue: raw) else { return }
        _ = controller?.createHighlightFromCurrentSelection(color: color)
    }

    @objc private func contextAddNoteToSelection() {
        _ = controller?.createHighlightFromCurrentSelection(openNoteEditor: true)
    }

    @objc private func contextRemoveHighlight() {
        guard let hl = contextMenuHighlight else { return }
        contextMenuHighlight = nil
        controller?.deleteHighlight(id: hl.id)
    }

    @objc private func contextChangeHighlightColor(_ sender: NSMenuItem) {
        guard let hl = contextMenuHighlight,
              let raw = sender.representedObject as? String,
              let color = HighlightColor(rawValue: raw) else { return }
        controller?.changeHighlightColor(id: hl.id, color: color)
    }

    @objc private func contextEditHighlightNote() {
        guard let hl = contextMenuHighlight else { return }
        controller?.editingNoteHighlight = hl
        controller?.selectedHighlight = nil
    }

    @objc private func contextDeleteHighlightNote() {
        guard let hl = contextMenuHighlight else { return }
        controller?.deleteNote(for: hl.id)
    }

    @objc private func contextCopyHighlightText() {
        guard let hl = contextMenuHighlight else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hl.selectedText, forType: .string)
    }

    @objc private func contextFitWidth() {
        controller?.setZoomMode(.fitWidth)
    }

    @objc private func contextFitPage() {
        controller?.setZoomMode(.fitPage)
    }

    @objc private func contextZoomIn() {
        controller?.zoomIn()
    }

    @objc private func contextZoomOut() {
        controller?.zoomOut()
    }

    // MARK: - Search Highlighting (Section 2.6 & 4.3)

    public func showSearchMatches(allMatches: [SearchMatch], currentMatch: SearchMatch?, in doc: PDFDocument) {
        var selections: [PDFSelection] = []
        selections.reserveCapacity(allMatches.count)
        for m in allMatches {
            if let sel = m.buildSelection(in: doc) {
                sel.color = NSColor(srgbRed: 1.0, green: 0xD6 / 255.0, blue: 0x0A / 255.0, alpha: 0.40) // #FFD60A
                selections.append(sel)
            }
        }
        self.highlightedSelections = selections

        if let currentMatch, let sel = currentMatch.buildSelection(in: doc) {
            sel.color = NSColor(srgbRed: 1.0, green: 0x9F / 255.0, blue: 0x0A / 255.0, alpha: 0.55) // #FF9F0A
            self.setCurrentSelection(sel, animate: false)
            self.go(to: sel)
        }
    }

    public func clearSearchHighlights() {
        self.highlightedSelections = nil
        self.clearSelection()
    }

    // MARK: - Internal / External Links (Section 4.3)

    public override func perform(_ action: PDFAction) {
        if action is PDFActionGoTo {
            controller?.recordExternalJumpOrigin()
        }
        super.perform(action)
    }
}
