import AppKit
import CoreGraphics
import FolioCore
import SwiftUI

/// Section 2.5 & 4.3: Virtualized 120pt-wide page thumbnails sidebar rendered off the main thread
/// using a dedicated CGPDFDocument + ThumbnailCache (applies active cropping).
struct ThumbnailGridView: View {
    @ObservedObject var controller: ReaderController
    @StateObject private var loader = ThumbnailDocumentLoader()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(0..<controller.pageCount, id: \.self) { pageIdx in
                        ThumbnailCellView(
                            pageIndex: pageIdx,
                            pageLabel: controller.pageLabel(for: pageIdx),
                            isCurrent: pageIdx == controller.currentPageIndex,
                            bookId: controller.currentBook?.id ?? "",
                            cropRect: controller.viewState?.activeCropRect(forPageIndex: pageIdx),
                            theme: controller.effectiveTheme,
                            darkPageMode: controller.darkPageMode,
                            loader: loader,
                            onSelect: {
                                controller.jumpToPage(pageIdx, offsetInPage: 0, recordHistory: true)
                            }
                        )
                        .id(pageIdx)
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 12)
            }
            .onChange(of: controller.currentPageIndex) { _, newPage in
                if reduceMotion || !controller.appSettings.pageTurnAnimation {
                    proxy.scrollTo(newPage, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(newPage, anchor: .center)
                    }
                }
            }
        }
        .onAppear {
            if let url = controller.resolvedFileURL {
                loader.open(url: url)
            }
        }
        .onChange(of: controller.resolvedFileURL) { _, newURL in
            if let newURL {
                loader.open(url: newURL)
            } else {
                loader.close()
            }
        }
    }
}

/// Holds a dedicated background CGPDFDocument on a serial utility queue for thread-safe thumbnail rendering.
private final class ThumbnailDocumentLoader: ObservableObject {
    private let queue = DispatchQueue(label: "dev.genesisyoung.Folio.thumbnails", qos: .utility)
    private var cgDoc: CGPDFDocument?
    private var currentURL: URL?

    func open(url: URL) {
        queue.async { [weak self] in
            guard let self, self.currentURL != url else { return }
            self.currentURL = url
            self.cgDoc = CGPDFDocument(url as CFURL)
        }
    }

    func close() {
        queue.async { [weak self] in
            self?.cgDoc = nil
            self?.currentURL = nil
        }
    }

    func loadThumbnail(
        bookId: String,
        pageIndex: Int,
        cropRect: CropRect?,
        theme: EffectiveTheme,
        darkPageMode: DarkPageMode,
        completion: @escaping @Sendable (NSImage?) -> Void
    ) {
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let widthPt: CGFloat = 120.0
        let cropHash = cropRect?.hashValue ?? 0
        let themeKey = "\(theme.rawValue)-\(darkPageMode.rawValue)"
        let key = ThumbnailCache.shared.cacheKey(
            bookId: bookId,
            pageIndex: pageIndex,
            widthPxBucket: Int(widthPt * scale),
            cropHash: cropHash,
            themeKey: themeKey
        )

        if let cached = ThumbnailCache.shared.image(forKey: key) {
            completion(cached)
            return
        }

        queue.async { [weak self] in
            guard let cgDoc = self?.cgDoc else {
                completion(nil)
                return
            }
            if let rendered = ThumbnailCache.renderThumbnail(
                cgDoc: cgDoc,
                pageIndex: pageIndex,
                widthPt: widthPt,
                scaleFactor: scale,
                cropRect: cropRect,
                theme: theme,
                darkPageMode: darkPageMode
            ) {
                ThumbnailCache.shared.store(rendered.image, forKey: key, byteCost: rendered.byteCost)
                completion(rendered.image)
            } else {
                completion(nil)
            }
        }
    }
}

private struct ThumbnailCellView: View {
    let pageIndex: Int
    let pageLabel: String
    let isCurrent: Bool
    let bookId: String
    let cropRect: CropRect?
    let theme: EffectiveTheme
    let darkPageMode: DarkPageMode
    let loader: ThumbnailDocumentLoader
    let onSelect: () -> Void

    @State private var image: NSImage?

    var body: some View {
        let placeholderColor = Color(nsColor: ThemeRenderer.shared.nsPlaceholderPageColor(for: theme, darkPageMode: darkPageMode))
        Button(action: onSelect) {
            VStack(spacing: 4) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle()
                            .fill(placeholderColor)
                            .frame(width: 120, height: 165)
                            .overlay(ProgressView().scaleEffect(0.6))
                    }
                }
                .frame(width: 120)
                .background(placeholderColor)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(isCurrent ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: isCurrent ? 3 : 1)
                )
                .shadow(color: .black.opacity(0.10), radius: 2, y: 1)

                Text(pageLabel)
                    .font(.caption.monospacedDigit())
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(pageLabel)")
        .task(id: "\(bookId)-\(pageIndex)-\(cropRect?.hashValue ?? 0)-\(theme.rawValue)-\(darkPageMode.rawValue)") {
            loader.loadThumbnail(
                bookId: bookId,
                pageIndex: pageIndex,
                cropRect: cropRect,
                theme: theme,
                darkPageMode: darkPageMode
            ) { img in
                Task { @MainActor in
                    self.image = img
                }
            }
        }
    }
}
