import AppKit
import CoreImage
import FolioCore
import SwiftUI

final class FolioAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    var pendingOpenURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        if rawArgs.contains("--verify-highlights") || rawArgs.contains("--repair-highlights") {
            let shouldRepair = rawArgs.contains("--repair-highlights")
            Task { @MainActor [weak self] in
                // Give AppState a tick to initialize if needed
                try? await Task.sleep(for: .milliseconds(150))
                if let db = self?.appState?.database {
                    let (_, report) = HighlightAnnotationFactory.verifyAllDatabaseHighlights(database: db, repair: shouldRepair)
                    print(report)
                    let reportURL = FileManager.default.temporaryDirectory.appendingPathComponent("folio-verify-highlights.txt")
                    try? report.write(to: reportURL, atomically: true, encoding: .utf8)
                }
                NSApp.terminate(nil)
            }
            return
        }

        // Handle CLI file path arguments (excluding flags like -FolioUITestMode YES)
        let args = CommandLine.arguments.dropFirst()
        var cliURLs: [URL] = []
        var skipNext = false
        for arg in args {
            if skipNext { skipNext = false; continue }
            if arg == "-FolioUITestMode" || arg == "-NSDocumentRevisionsDebugMode" || arg == "-FolioDumpWindowSnapshot" || arg == "-FolioJumpPage" || arg == "-FolioWindowSize" {
                skipNext = true
                continue
            }
            if arg.hasPrefix("-") { continue }
            let url = URL(fileURLWithPath: arg)
            if FileManager.default.fileExists(atPath: url.path) {
                cliURLs.append(url)
            }
        }
        if !cliURLs.isEmpty {
            deliverOpenURLs(cliURLs)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        deliverOpenURLs(urls)
    }

    func applicationWillResignActive(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.appState?.flushOnQuitOrDeactivate()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            appState?.flushOnQuitOrDeactivate()
        }
    }

    private func deliverOpenURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let state = self.appState {
                state.importURLs(urls, openFirst: true)
            } else {
                self.pendingOpenURLs.append(contentsOf: urls)
            }
        }
    }
}

@main
struct FolioApp: App {
    @NSApplicationDelegateAdaptor(FolioAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()
    @State private var showShortcutsHelp = false

    var body: some Scene {
        WindowGroup {
            RootContentView(appState: appState, showShortcutsHelp: $showShortcutsHelp)
                .frame(minWidth: 900, minHeight: 620)
                .handlesExternalEvents(preferring: Set(["*"]), allowing: Set(["*"]))
                .onAppear {
                    appDelegate.appState = appState
                    if !appDelegate.pendingOpenURLs.isEmpty {
                        let urls = appDelegate.pendingOpenURLs
                        appDelegate.pendingOpenURLs.removeAll()
                        appState.importURLs(urls, openFirst: true)
                    }
                    scheduleUITestSnapshotIfRequested()
                }
        }
        .handlesExternalEvents(matching: Set(["*"]))
        .defaultSize(width: 1180, height: 760)
        .commands {
            FolioCommands(appState: appState, showShortcutsHelp: $showShortcutsHelp)
        }

        Settings {
            SettingsView(appState: appState)
        }
    }

    /// UI-test helper: when launched with `-FolioUITestMode YES -FolioDumpWindowSnapshot <name.png>`,
    /// waits for the active book (and full-screen auto-hide if full screen) to settle, then renders
    /// the live window hierarchy into `<container tmp>/<name.png>` for automated visual verification.
    private func scheduleUITestSnapshotIfRequested() {
        let args = CommandLine.arguments
        guard args.contains("-FolioUITestMode"),
              let idx = args.firstIndex(of: "-FolioDumpWindowSnapshot"),
              idx + 1 < args.count else { return }
        let fileName = args[idx + 1]
        let expectFullScreen = !args.contains("-FolioWindowedMode")
        let useSpread = args.contains("-FolioSpreadMode")
        let useFitPage = args.contains("-FolioFitPage")
        let hideSidebar = args.contains("-FolioHideSidebar")
        let forceLight = args.contains("-FolioLightTheme")
        let forceSepia = args.contains("-FolioSepiaTheme")
        let forceDark = args.contains("-FolioDarkTheme")
        let createTLCLHighlights = args.contains("-FolioDemoTLCLHighlights")
        let jumpPage: Int? = {
            if let jIdx = args.firstIndex(of: "-FolioJumpPage"), jIdx + 1 < args.count {
                return Int(args[jIdx + 1])
            }
            return nil
        }()
        let requestedSize: NSSize? = {
            if let sIdx = args.firstIndex(of: "-FolioWindowSize"), sIdx + 1 < args.count {
                let parts = args[sIdx + 1].split(separator: "x")
                if parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]) {
                    return NSSize(width: w, height: h)
                }
            }
            return nil
        }()

        Task { @MainActor in
            if forceLight || forceSepia || forceDark {
                var s = appState.settings
                if forceLight { s.theme = .light }
                else if forceSepia { s.theme = .sepia }
                else if forceDark { s.theme = .dark; s.darkPageMode = .invert }
                appState.updateSettings(s)
            }
            // Wait up to 12s for book to finish loading
            for _ in 0..<120 {
                if appState.readerController.isLoaded { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            // Wait up to 15s for background auto-crop analysis to finish
            for _ in 0..<150 {
                if !appState.readerController.isAutoCropping { break }
                try? await Task.sleep(for: .milliseconds(100))
            }

            if let size = requestedSize,
               let window = appState.readerController.pdfView?.window ?? NSApp.mainWindow ?? NSApp.windows.first {
                window.setContentSize(size)
            }
            if hideSidebar {
                appState.readerController.isSidebarVisible = false
            }
            if useSpread {
                appState.readerController.setLayoutMode(.spread)
                appState.readerController.setZoomMode(useFitPage ? .fitPage : .fitWidth)
            } else if useFitPage {
                appState.readerController.setZoomMode(.fitPage)
            }
            if let jumpPage {
                appState.readerController.jumpToPage(jumpPage, recordHistory: false)
            }
            if createTLCLHighlights, let doc = appState.readerController.pdfDocument,
               let p42 = doc.page(at: 42) {
                let specs: [(String, HighlightColor, String?)] = [
                    ("Move to the end of the text file", .purple, "Jump straight to EOF with G"),
                    ("Page Down or space", .pink, nil),
                    ("Scroll back one page", .green, nil),
                    ("Search forward to the next occurrence of characters", .blue, nil),
                ]
                for (phrase, color, noteBody) in specs {
                    if let match = doc.findString(phrase, withOptions: []).first(where: { $0.pages.contains(p42) }) {
                        let qs = HighlightAnnotationFactory.quads(from: match, on: p42)
                        let txt = HighlightAnnotationFactory.normalizedSelectionText(from: match, on: p42)
                        if let hl = appState.readerController.createHighlight(pageIndex: 42, quads: qs, selectedText: txt, color: color),
                           let noteBody {
                            appState.readerController.saveNote(for: hl.id, body: noteBody)
                        }
                    }
                }
                // Also add a highlight on the left page (page 41) + bookmark on page 42
                if let p41 = doc.page(at: 41),
                   let leftMatch = doc.findString("less", withOptions: []).first(where: { $0.pages.contains(p41) }) {
                    let qs = HighlightAnnotationFactory.quads(from: leftMatch, on: p41)
                    let txt = HighlightAnnotationFactory.normalizedSelectionText(from: leftMatch, on: p41)
                    _ = appState.readerController.createHighlight(pageIndex: 41, quads: qs, selectedText: txt, color: .yellow)
                }
                appState.readerController.toggleBookmarkOnCurrentPage()
            }

            // If full screen expected, wait for full-screen entry + 2s auto-hide
            if expectFullScreen {
                for _ in 0..<60 {
                    if appState.readerController.isFullScreen { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .seconds(2.8))
            } else {
                try? await Task.sleep(for: .seconds(0.8))
                appState.readerController.pdfView?.recomputeScaleForCurrentMode()
                try? await Task.sleep(for: .seconds(0.5))
            }
            guard let window = appState.readerController.pdfView?.window ?? NSApp.mainWindow ?? NSApp.windows.first,
                  let rootView = window.contentView?.superview ?? window.contentView else { return }
            rootView.layoutSubtreeIfNeeded()
            let bounds = rootView.bounds
            guard bounds.width > 10, bounds.height > 10,
                  let rep = rootView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
            rootView.cacheDisplay(in: bounds, to: rep)

            // PDFView renders tiles asynchronously into Metal/CA PDFTileLayers that NSView.cacheDisplay
            // leaves blank; composite the live visible PDFPages at their exact current screen rects.
            if let pdfView = appState.readerController.pdfView, !pdfView.visiblePages.isEmpty {
                let scale = max(window.backingScaleFactor, 2.0)
                let theme = appState.effectiveTheme
                let darkMode = appState.settings.darkPageMode
                let pdfRectInRoot = pdfView.convert(pdfView.bounds, to: rootView)
                let bg = appState.readerController.isFullScreen
                    ? ThemeRenderer.shared.nsBackgroundColor(for: .dark)
                    : ThemeRenderer.shared.nsBackgroundColor(for: theme)

                NSGraphicsContext.saveGraphicsState()
                if let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.current = nsCtx
                    let cgCtx = nsCtx.cgContext
                    cgCtx.saveGState()
                    cgCtx.clip(to: pdfRectInRoot)
                    cgCtx.setFillColor(bg.cgColor)
                    cgCtx.fill(pdfRectInRoot)

                    let ciContext = CIContext(options: nil)
                    let filters = ThemeRenderer.shared.contentFilters(for: theme, darkPageMode: darkMode)

                    for page in pdfView.visiblePages {
                        let pageBox = page.bounds(for: .cropBox)
                        let pageRectInPDF = pdfView.convert(pageBox, from: page)
                        let pageRectInRoot = pdfView.convert(pageRectInPDF, to: rootView)
                        guard !pageRectInRoot.isEmpty else { continue }

                        let pxW = max(1, Int((pageRectInRoot.width * scale).rounded()))
                        let pxH = max(1, Int((pageRectInRoot.height * scale).rounded()))
                        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                        if let pageCtx = CGContext(
                            data: nil,
                            width: pxW,
                            height: pxH,
                            bitsPerComponent: 8,
                            bytesPerRow: 0,
                            space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        ) {
                            pageCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                            pageCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                            pageCtx.scaleBy(x: CGFloat(pxW) / pageBox.width, y: CGFloat(pxH) / pageBox.height)
                            // Note: PDFPage.draw(with: .cropBox, to:) already translates cropBox.origin to (0, 0).
                            page.draw(with: .cropBox, to: pageCtx)

                            if var cgImg = pageCtx.makeImage() {
                                if !filters.isEmpty {
                                    var ciImg = CIImage(cgImage: cgImg)
                                    for filter in filters {
                                        filter.setValue(ciImg, forKey: kCIInputImageKey)
                                        if let out = filter.outputImage {
                                            ciImg = out
                                        }
                                    }
                                    if let filtered = ciContext.createCGImage(ciImg, from: ciImg.extent) {
                                        cgImg = filtered
                                    }
                                }
                                cgCtx.draw(cgImg, in: pageRectInRoot)
                            }
                        }
                    }
                    cgCtx.restoreGState()
                }
                NSGraphicsContext.restoreGraphicsState()

                // Write measurement sidecar JSON for automated acceptance checks
                let pageRects = pdfView.visiblePages.map { page -> [String: Double] in
                    let r = pdfView.convert(page.bounds(for: .cropBox), from: page)
                    return ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height]
                }
                let metrics: [String: Any] = [
                    "scaleFactor": Double(pdfView.scaleFactor),
                    "zoomIndicator": appState.readerController.zoomIndicatorLabel,
                    "currentPageIndex": appState.readerController.currentPageIndex,
                    "currentPageLabel": appState.readerController.currentPageLabel,
                    "backingScaleFactor": Double(window.backingScaleFactor),
                    "bitmapWidthPx": rep.pixelsWide,
                    "bitmapHeightPx": rep.pixelsHigh,
                    "windowWidth": Double(window.frame.width),
                    "windowHeight": Double(window.frame.height),
                    "pdfViewWidth": Double(pdfView.bounds.width),
                    "pdfViewHeight": Double(pdfView.bounds.height),
                    "cropMode": appState.readerController.viewState?.cropMode.rawValue ?? "none",
                    "pageRects": pageRects,
                ]
                if let jsonData = try? JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys]) {
                    let metaURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName + ".json")
                    try? jsonData.write(to: metaURL)
                }
            }

            if let png = rep.representation(using: .png, properties: [:]) {
                let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
                try? png.write(to: outURL)
            }
        }
    }
}

private struct RootContentView: View {
    @ObservedObject var appState: AppState
    @Binding var showShortcutsHelp: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            if appState.activeBook != nil {
                ReaderView(appState: appState)
            } else {
                LibraryView(appState: appState)
            }

            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial)
                    .clipShape(Capsule())
                    .shadow(radius: 4)
                    .padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(preferredColorScheme)
        .alert("Folio", isPresented: Binding(
            get: { appState.errorAlertMessage != nil },
            set: { if !$0 { appState.errorAlertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { appState.errorAlertMessage = nil }
        } message: {
            Text(appState.errorAlertMessage ?? "")
        }
        .sheet(isPresented: $showShortcutsHelp) {
            ShortcutsHelpView(isPresented: $showShortcutsHelp)
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appState.settings.theme {
        case .system: return nil
        case .light, .sepia: return .light
        case .dark: return .dark
        }
    }
}

/// Section 2.8 & 4.8: Complete macOS menu bar commands and keyboard shortcuts.
private struct FolioCommands: Commands {
    @ObservedObject var appState: AppState
    @Binding var showShortcutsHelp: Bool

    private var isReading: Bool { appState.activeBook != nil }
    private var reader: ReaderController { appState.readerController }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open PDF…") { appState.openFilePanel() }
                .keyboardShortcut("o", modifiers: .command)

            Button("Import Folder…") { appState.importFolderPanel() }
                .keyboardShortcut("o", modifiers: [.shift, .command])

            Divider()

            Button("Back to Library") { appState.returnToLibrary() }
                .keyboardShortcut("l", modifiers: [.shift, .command])
                .disabled(!isReading)

            Divider()

            Button("Export Annotations (Markdown)…") { appState.exportCurrentBookMarkdown() }
                .keyboardShortcut("e", modifiers: [.shift, .command])
                .disabled(!isReading)

            Button("Export Annotated PDF Copy…") { appState.exportCurrentBookAnnotatedPDF() }
                .disabled(!isReading)

            Button("Export Book Annotations (JSON)…") { appState.exportJSON(singleBook: true) }
                .disabled(!isReading)

            Divider()

            Button("Export All Annotations (JSON)…") { appState.exportJSON(singleBook: false) }
            Button("Import Annotations (JSON)…") { appState.importJSON() }
        }

        // Complete Edit menu additions (Find, Copy selection, Annotations shortcuts per Section 2.8)
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find in Book…") { reader.openSearchBar() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!isReading)
            Button("Find Next") { reader.nextSearchResult() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!isReading)
            Button("Find Previous") { reader.previousSearchResult() }
                .keyboardShortcut("g", modifiers: [.shift, .command])
                .disabled(!isReading)
            Divider()
            Button("Toggle Bookmark") { reader.toggleBookmarkOnCurrentPage() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!isReading)
            Button("Highlight Selection") {
                _ = reader.createHighlightFromCurrentSelection()
            }
            .keyboardShortcut("h", modifiers: [.shift, .command])
            .disabled(!isReading || reader.activeTextSelection == nil)
            Button("Add Note to Selection") {
                _ = reader.createHighlightFromCurrentSelection(openNoteEditor: true)
            }
            .keyboardShortcut("n", modifiers: [.shift, .command])
            .disabled(!isReading || (reader.activeTextSelection == nil && reader.selectedHighlight == nil))
        }

        CommandMenu("View") {
            Button("Single Page") { reader.setLayoutMode(.single) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!isReading)

            Button("Two-Page Spread") { reader.setLayoutMode(.spread) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(!isReading)

            Button("Continuous Scroll") { reader.setLayoutMode(.continuous) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(!isReading)

            Button("Show Cover Separately") { reader.toggleCoverOffset() }
                .keyboardShortcut("2", modifiers: [.option, .command])
                .disabled(!isReading)

            Divider()

            Button("Zoom In") { reader.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(!isReading)

            Button("Zoom Out") { reader.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!isReading)

            Button("Actual Size (100%)") { reader.zoomActualSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!isReading)

            Button("Fit Width") { reader.setZoomMode(.fitWidth) }
                .keyboardShortcut("8", modifiers: .command)
                .disabled(!isReading)

            Button("Fit Page") { reader.setZoomMode(.fitPage) }
                .keyboardShortcut("9", modifiers: .command)
                .disabled(!isReading)

            Divider()

            Button("Crop Margins") { reader.toggleAutoCrop() }
                .keyboardShortcut("c", modifiers: [.option, .command])
                .disabled(!isReading)

            Button("Manual Crop…") { reader.isManualCropPresented = true }
                .disabled(!isReading)

            Button("Rotate Left") { reader.rotateLeft() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!isReading)

            Button("Rotate Right") { reader.rotateRight() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!isReading)

            Divider()

            Button("Cycle Theme") { appState.cycleTheme() }
                .keyboardShortcut("t", modifiers: [.shift, .command])

            Button("Toggle Focus Mode") { reader.toggleFocusMode() }
                .keyboardShortcut("f", modifiers: [.shift, .command])
                .disabled(!isReading)

            Button("Toggle Full Screen") {
                reader.toggleFullScreen()
            }
            .keyboardShortcut("f", modifiers: [.control, .command])

            Divider()

            Button("Show/Hide Sidebar") { reader.toggleSidebar() }
                .keyboardShortcut("0", modifiers: [.option, .command])
                .disabled(!isReading)

            Button("Table of Contents") { reader.showSidebar(tab: .outline) }
                .keyboardShortcut("1", modifiers: [.option, .command])
                .disabled(!isReading)

            Button("Thumbnails") { reader.showSidebar(tab: .thumbnails) }
                .keyboardShortcut("3", modifiers: [.option, .command])
                .disabled(!isReading)

            Button("Bookmarks & Annotations") { reader.showSidebar(tab: .annotations) }
                .keyboardShortcut("4", modifiers: [.option, .command])
                .disabled(!isReading)
        }

        CommandMenu("Go") {
            Button("Next Page / Screen") { reader.nextPageOrScreen() }
                .disabled(!isReading)
            Button("Previous Page / Screen") { reader.previousPageOrScreen() }
                .disabled(!isReading)

            Divider()

            Button("Go to Page…") { reader.presentGoToPage() }
                .keyboardShortcut("g", modifiers: [.option, .command])
                .disabled(!isReading)

            Button("First Page") { reader.jumpToFirstPage() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!isReading)

            Button("Last Page") { reader.jumpToLastPage() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(!isReading)

            Divider()

            Button("Back") { reader.goBackInHistory() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!isReading || !reader.history.canGoBack)

            Button("Forward") { reader.goForwardInHistory() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!isReading || !reader.history.canGoForward)
        }

        CommandGroup(after: .windowList) {
            Divider()
            Button("Library Window") { appState.returnToLibrary() }
                .disabled(!isReading)
        }

        CommandGroup(after: .help) {
            Button("Keyboard Shortcuts") { showShortcutsHelp = true }
                .keyboardShortcut("/", modifiers: .command)
        }
    }
}

private struct ShortcutsHelpView: View {
    @Binding var isPresented: Bool

    private let rows: [(String, String)] = [
        ("Open PDF / Import Folder", "⌘O / ⇧⌘O"),
        ("Back to Library", "⇧⌘L"),
        ("Single / Spread / Continuous", "⌘1 / ⌘2 / ⌘3"),
        ("Show Cover Separately", "⌥⌘2"),
        ("Zoom In / Out / 100%", "⌘= / ⌘- / ⌘0"),
        ("Fit Width / Fit Page", "⌘8 / ⌘9"),
        ("Toggle Auto Crop", "⌥⌘C"),
        ("Cycle Theme (Light/Sepia/Dark)", "⇧⌘T"),
        ("Full Screen / Focus Mode", "⌃⌘F / ⇧⌘F"),
        ("Toggle Sidebar / TOC / Thumbnails / Bookmarks", "⌥⌘0 / ⌥⌘1 / ⌥⌘3 / ⌥⌘4"),
        ("Go to Page", "⌥⌘G"),
        ("First / Last Page", "Home, ⌘↑ / End, ⌘↓"),
        ("History Back / Forward", "⌘[ / ⌘]"),
        ("Search / Next / Previous", "⌘F / ⌘G / ⇧⌘G"),
        ("Toggle Bookmark", "⌘D"),
        ("Highlight Selection / With Note", "⇧⌘H / ⇧⌘N"),
        ("Highlight with Color 1–5 (with selection)", "1 – 5"),
        ("Delete Selected Highlight", "⌫"),
        ("Export Annotations (Markdown)", "⇧⌘E"),
        ("Exit Full Screen / Search / Focus", "Esc"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Keyboard Shortcuts")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            Divider()
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(rows, id: \.0) { row in
                        HStack {
                            Text(row.0)
                                .font(.callout)
                            Spacer()
                            Text(row.1)
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 460, height: 420)
    }
}
