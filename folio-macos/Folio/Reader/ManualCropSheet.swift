import AppKit
import CoreGraphics
import FolioCore
import SwiftUI

/// Section 2.3.3 P1: Interactive draggable manual crop box for odd, even, or all pages.
struct ManualCropSheet: View {
    @ObservedObject var controller: ReaderController

    @State private var pageImage: NSImage?
    @State private var leftFrac: CGFloat = 0.08
    @State private var topFrac: CGFloat = 0.06
    @State private var rightFrac: CGFloat = 0.92
    @State private var bottomFrac: CGFloat = 0.94
    @State private var target: ManualCropTarget = .allPages

    private let minSpan: CGFloat = 0.15

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Manual Crop — Page \(controller.currentPageLabel)")
                        .font(.headline)
                    Text("Drag the corners or edges to define the visible reading area.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "L %.0f%%  R %.0f%%  T %.0f%%  B %.0f%%",
                            leftFrac * 100, (1 - rightFrac) * 100, topFrac * 100, (1 - bottomFrac) * 100))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            cropCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                Text("Apply to:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("Apply to", selection: $target) {
                    Text("Odd Pages (1, 3, 5…)").tag(ManualCropTarget.oddPages)
                    Text("Even Pages (2, 4, 6…)").tag(ManualCropTarget.evenPages)
                    Text("All Pages").tag(ManualCropTarget.allPages)
                }
                .labelsHidden()
                .accessibilityLabel("Apply crop to pages")
                .pickerStyle(.segmented)
                .frame(maxWidth: 380)

                Spacer()

                Button("Reset") {
                    leftFrac = 0.0
                    topFrac = 0.0
                    rightFrac = 1.0
                    bottomFrac = 1.0
                }

                Button("Cancel") {
                    controller.isManualCropPresented = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Apply Crop") {
                    let rect = CropRect(
                        x: Double(leftFrac),
                        y: Double(topFrac),
                        w: Double(rightFrac - leftFrac),
                        h: Double(bottomFrac - topFrac)
                    )
                    controller.applyManualCrop(rect: rect, target: target)
                    controller.isManualCropPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 720, height: 640)
        .onAppear {
            initializeFromCurrentCrop()
            loadUncroppedPagePreview()
        }
    }

    @ViewBuilder
    private var cropCanvas: some View {
        GeometryReader { geo in
            if let img = pageImage, img.size.width > 0, img.size.height > 0 {
                let fitted = fittedSize(imageSize: img.size, in: geo.size)
                let originX = (geo.size.width - fitted.width) / 2.0
                let originY = (geo.size.height - fitted.height) / 2.0

                ZStack(alignment: .topLeading) {
                    Image(nsImage: img)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: geo.size.width / 2.0, y: geo.size.height / 2.0)

                    // Dimmed mask outside crop rect
                    cropDimOverlay(canvasOrigin: CGPoint(x: originX, y: originY), canvasSize: fitted)

                    // Active crop rectangle + draggable corner/edge handles
                    cropRectOverlay(canvasOrigin: CGPoint(x: originX, y: originY), canvasSize: fitted)
                }
            } else {
                ProgressView("Rendering page preview…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
    }

    private func cropDimOverlay(canvasOrigin: CGPoint, canvasSize: CGSize) -> some View {
        let rx = canvasOrigin.x + leftFrac * canvasSize.width
        let ry = canvasOrigin.y + topFrac * canvasSize.height
        let rw = (rightFrac - leftFrac) * canvasSize.width
        let rh = (bottomFrac - topFrac) * canvasSize.height

        return Path { path in
            path.addRect(CGRect(origin: canvasOrigin, size: canvasSize))
            path.addRect(CGRect(x: rx, y: ry, width: rw, height: rh))
        }
        .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private func cropRectOverlay(canvasOrigin: CGPoint, canvasSize: CGSize) -> some View {
        let rx = canvasOrigin.x + leftFrac * canvasSize.width
        let ry = canvasOrigin.y + topFrac * canvasSize.height
        let rw = (rightFrac - leftFrac) * canvasSize.width
        let rh = (bottomFrac - topFrac) * canvasSize.height

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(Color.accentColor, lineWidth: 2)
                .frame(width: rw, height: rh)
                .offset(x: rx, y: ry)
                .allowsHitTesting(false)

            // 4 corner handles
            handleDot(x: rx, y: ry) { dx, dy in
                leftFrac = min(max(leftFrac + dx / canvasSize.width, 0), rightFrac - minSpan)
                topFrac = min(max(topFrac + dy / canvasSize.height, 0), bottomFrac - minSpan)
            }
            handleDot(x: rx + rw, y: ry) { dx, dy in
                rightFrac = max(min(rightFrac + dx / canvasSize.width, 1), leftFrac + minSpan)
                topFrac = min(max(topFrac + dy / canvasSize.height, 0), bottomFrac - minSpan)
            }
            handleDot(x: rx, y: ry + rh) { dx, dy in
                leftFrac = min(max(leftFrac + dx / canvasSize.width, 0), rightFrac - minSpan)
                bottomFrac = max(min(bottomFrac + dy / canvasSize.height, 1), topFrac + minSpan)
            }
            handleDot(x: rx + rw, y: ry + rh) { dx, dy in
                rightFrac = max(min(rightFrac + dx / canvasSize.width, 1), leftFrac + minSpan)
                bottomFrac = max(min(bottomFrac + dy / canvasSize.height, 1), topFrac + minSpan)
            }

            // 4 edge midpoint handles
            handleDot(x: rx + rw / 2, y: ry) { _, dy in
                topFrac = min(max(topFrac + dy / canvasSize.height, 0), bottomFrac - minSpan)
            }
            handleDot(x: rx + rw / 2, y: ry + rh) { _, dy in
                bottomFrac = max(min(bottomFrac + dy / canvasSize.height, 1), topFrac + minSpan)
            }
            handleDot(x: rx, y: ry + rh / 2) { dx, _ in
                leftFrac = min(max(leftFrac + dx / canvasSize.width, 0), rightFrac - minSpan)
            }
            handleDot(x: rx + rw, y: ry + rh / 2) { dx, _ in
                rightFrac = max(min(rightFrac + dx / canvasSize.width, 1), leftFrac + minSpan)
            }
        }
    }

    private func handleDot(x: CGFloat, y: CGFloat, onDelta: @escaping (CGFloat, CGFloat) -> Void) -> some View {
        CropHandleView(onDelta: onDelta)
            .position(x: x, y: y)
    }

    private func fittedSize(imageSize: CGSize, in container: CGSize) -> CGSize {
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func initializeFromCurrentCrop() {
        let idx = controller.currentPageIndex
        target = (idx % 2 == 0) ? .oddPages : .evenPages
        if let existing = controller.viewState?.activeCropRect(forPageIndex: idx) {
            leftFrac = CGFloat(existing.x)
            topFrac = CGFloat(existing.y)
            rightFrac = CGFloat(existing.x + existing.w)
            bottomFrac = CGFloat(existing.y + existing.h)
        } else {
            leftFrac = 0.06
            topFrac = 0.06
            rightFrac = 0.94
            bottomFrac = 0.94
        }
    }

    private func loadUncroppedPagePreview() {
        guard let url = controller.resolvedFileURL else { return }
        let idx = controller.currentPageIndex
        let pwd = controller.currentUnlockedPassword()
        Task.detached(priority: .userInitiated) {
            guard let cgDoc = CGPDFDocument(url as CFURL) else { return }
            if cgDoc.isEncrypted, let pwd {
                _ = cgDoc.unlockWithPassword(pwd)
            }
            let rendered = ThumbnailCache.renderThumbnail(
                cgDoc: cgDoc,
                pageIndex: idx,
                widthPt: 600,
                scaleFactor: 2.0,
                cropRect: nil
            )
            await MainActor.run {
                self.pageImage = rendered?.image
            }
        }
    }
}

private struct CropHandleView: View {
    let onDelta: (CGFloat, CGFloat) -> Void
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 14, height: 14)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2.5))
            .shadow(radius: 2)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dx = value.translation.width - lastTranslation.width
                        let dy = value.translation.height - lastTranslation.height
                        lastTranslation = value.translation
                        onDelta(dx, dy)
                    }
                    .onEnded { _ in
                        lastTranslation = .zero
                    }
            )
    }
}
