# Architectural and Specification Decisions

This document records deviations from `SHOULD` items, conservative interpretations of specification ambiguities, and platform implementation choices.

## DEC-001: SQLite schema version management with `PRAGMA user_version` (no `grdb_migrations` table)
- **Context**: Section 3.3 mandates verbatim DDL (`shared/schema_v1.sql`) and `PRAGMA user_version = 1`. GRDB's built-in `DatabaseMigrator` creates an additional `grdb_migrations` table.
- **Decision**: Execute `schema_v1.sql` verbatim inside a GRDB write transaction when `PRAGMA user_version == 0`, managing migrations directly via `PRAGMA user_version`.
- **Rationale**: Keeps the SQLite database file 100% table-for-table identical to the Linux `rusqlite` database with zero extraneous metadata tables.

## DEC-002: Dark mode lightness inversion filter implementation (`CIColorCubeWithColorSpace` + optional Metal kernel)
- **Context**: Section 4.6 recommends a Metal `CIColorKernel` (`.ci.metal` compiled with `-fcikernel`) or a CIKL string. The development environment has Command Line Tools without `xcrun metal`, and macOS 27's legacy CIKL string API is deprecated.
- **Decision**: Implement dark `invert` using a 64×64×64 `CIColorCubeWithColorSpace` 3D LUT populated from the exact Section 2.4 lightness inversion formula (`FolioCore.ThemeMath.invertLightness`), while also keeping the `.ci.metal` kernel source (`Folio/Reader/FolioInvert.ci.metal`) for Xcode builds that compile Metal Core Image kernels. If a compiled `FolioInvert.ci.metallib` is present in the app bundle, it is preferred; otherwise the 64³ GPU `CIColorCubeWithColorSpace` LUT is used automatically.
- **Rationale**: Runs fully on the GPU via Core Image's native Metal backend on macOS 14+ with zero deprecated APIs and sub-LSB accuracy (< 0.5/255 across the RGB cube).

## DEC-003: Dual XcodeGen (`project.yml`) + SwiftPM app build support
- **Context**: Section 4.1/4.9 specifies XcodeGen (`project.yml`) + `xcodebuild`. The current development machine has Apple Command Line Tools (Swift 6.4, MacOSX SDK, Swift Testing) without full `Xcode.app` (`xcodebuild` / `XCTest`).
- **Decision**: Maintain `project.yml` as the XcodeGen source of truth per 4.2/4.9, use Swift Testing (`import Testing`) in `Packages/FolioCore/Tests/FolioCoreTests` so `swift test` runs natively everywhere, and provide a root `Package.swift` + `scripts/build-app.sh` that builds and ad-hoc signs the sandboxed `Folio.app` bundle directly from the exact same `Folio/` sources, `Info.plist`, and `Folio.entitlements`.
- **Rationale**: Enables real compilation, App Sandbox code signing, app execution, and real hardware performance benchmarking in a CLT-only environment while staying 100% compatible with `xcodegen generate && xcodebuild`.

## DEC-004: Auto-crop sampling for very short documents (`page_count <= 4`)
- **Context**: Section 2.3.3 step 8 says "skipping the first 2 and last 2 pages, which are usually covers". For books with ≤ 4 pages, skipping first 2 and last 2 leaves 0 pages.
- **Decision**: When `page_count > 4`, sample up to 40 pages evenly from `[2, page_count - 3]`. When `page_count <= 4`, conservatively fall back to sampling all pages `[0, page_count - 1]` so short scanned documents can still be auto-cropped.

## DEC-005: Auto-crop percentile edge calculation
- **Context**: Section 2.3.3 step 8 specifies "take the 10th percentile toward the outside (the wider direction) of that edge's position across all samples".
- **Decision**: For `left` and `top`, compute the 10th percentile (`p = 0.10`, linear interpolation on sorted values); for `right` (`x + w`) and `bottom` (`y + h`), compute the 90th percentile (`p = 0.90`). This conservatively keeps margins wide enough to avoid clipping 90% of sampled pages.

## DEC-006: `book_locations` folder bookmark storage
- **Context**: Section 4.4 notes storing folder security-scoped bookmarks in an additional local table or as an `imported_folders` list in `settings`.
- **Decision**: Store folder security-scoped bookmarks as a JSON array under `imported_folders` in the existing `settings` table (base64-encoded bookmark data + path) rather than adding an extra SQLite table.
- **Rationale**: Keeps the SQLite schema strictly identical to `shared/schema_v1.sql`.

## DEC-007: `shared/export_example.md` fixed export timestamp
- **Context**: Section 3.7 specifies generating `shared/export_example.md` from `shared/example.folio.json` with a fixed export time injected by the test, and Section 2.7 formats timestamps as `{YYYY-MM-DD HH:mm}` in local time.
- **Decision**: Use `2026-12-12 00:00` (UTC injected into `MarkdownExporter` with UTC timezone in unit tests) in `shared/export_example.md`, and format `page_label` as `String(page_index + 1)` when no custom PDF PageLabels map is supplied (`page_index = 37` → `Page 38`, `page_index = 141` → `Page 142`).

## DEC-008: `FolioPDFPage` per-page state via Objective-C associated objects
- **Context**: Adding Swift stored properties to a `PDFPage` subclass causes Swift to stop inheriting PDFKit's private Objective-C page initializers, resulting in empty `bounds(for: .cropBox)` when instantiated via `PDFDocumentDelegate.classForPage()`.
- **Decision**: Keep zero Swift stored properties on `FolioPDFPage` and store per-page state (`originalCropBox`, `originalPDFRotation`, `annotationProvider`, `pageIndexHint`) in a private Objective-C associated object (`OBJC_ASSOCIATION_RETAIN_NONATOMIC`).
- **Rationale**: Preserves 100% of PDFKit's internal page initialization and rendering behavior while safely storing per-page crop/annotation metadata.

## DEC-009: Command Line Tools SDK selection for SwiftUI builds on macOS 27
- **Context**: On macOS 27 with Command Line Tools only (without `Xcode.app`), `MacOSX27.0.sdk` declares `@State` using `#externalMacro(module: "SwiftUIMacros", ...)` whose macro plugin is not shipped in CLT.
- **Decision**: `scripts/build-app.sh` automatically passes `--sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` when running without `/Applications/Xcode.app`, while `project.yml` targets macOS 14.0+ standard Xcode SDKs with no special overrides.

## DEC-010: Dark-mode original-color image preservation via involution pre-inversion (`FolioPDFPage`)
- **Context**: Section 4.6 offers two approaches for keeping raster images in dimmed original colors in dark `invert` mode (text PDFs only): (A) pre-inverting detected image regions in `FolioPDFPage.draw(with:to:)` using the involution property of lightness inversion so the GPU `contentFilters` restores dimmed original colors, or (B) replacing `PDFView` `contentFilters` with a custom `CATiledLayer` renderer.
- **Decision**: Implemented Approach A using `ScannedDetector.extractImageRects(from:)` (cached per `FolioPDFPage`) and exact mathematical pre-inversion (`ThemeMath.preInvertForDarkImagePreservation`: `u = clamp((dim(c) - lo)/(hi - lo), 0, 1)`, `p = invertLightnessRaw(u)`). Scanned books (`is_scanned = 1`) bypass this step and remain fully inverted.
- **Rationale**: Preserves native `PDFView` text selection, crisp vector rendering, and GPU filter performance while achieving mathematically exact dimmed original image colors after the dark filter (verified in `ThemeMathTests.testDarkImagePreservationRoundTrip` and `FolioIntegrationTests.testDarkModeImagePreservationAndThemedThumbnails`).

## DEC-011: Native `PDFAnnotation(.highlight)` rendering and `selectionsByLine()` quad creation (Part A highlight offset fix)
- **Context**: On *The Linux Command Line, 7th Internet Edition* (`TLCL-25.12A.pdf`, page 42, two-up spread, Fit Page, margin crop active), highlights were painted ~2 rows above, shifted left, and ~0.84× narrower than the selected text.
- **Step 0 Measured Root Cause** (live PDFKit diagnostic on `TLCL-25.12A.pdf` page 42 with `crop_odd = {x: 0.154, y: 0.074, w: 0.75, h: 0.853}` → `cropBox = (94.248, 57.816, 459.0, 675.576)`):
  ```text
  [DiagPage.draw] thread=bg box=1 (live PDFView, scale=1.35, 2x Retina tile)
    BEFORE super.draw: ctm=CGAffineTransform(a: 2.7, b: 0, c: 0, d: 2.7, tx: 1.0, ty: 1.0) clip=(-0.37, -0.37, 380.0, 380.0)
    AFTER  super.draw: ctm=CGAffineTransform(a: 2.7, b: 0, c: 0, d: 2.7, tx: 1.0, ty: 1.0) clip=(-0.37, -0.37, 380.0, 380.0)
    bounds(cropBox)=(94.248, 57.816, 459.0, 675.576) bounds(mediaBox)=(0.0, 0.0, 612.0, 792.0) rot=0

  Selection comparison for "Move to the end of the text file" on page 42:
    line.bounds(for: p42)          = (242.0, 551.958, 148.836, 13.776)   [identical with and without crop]
    charBounds range {211, 33}     = (117.467, 531.766, 272.963, 31.234) [corrupt: split into x=285.4..390.4 (105 pt) + x=117.5..242.3 (124.9 pt = 0.839x)]
  ```
  Two bugs interacted:
  1. **Drawing coordinate mismatch (Hypothesis #1 confirmed)**: Inside `PDFPage.draw(with: box, to: context)`, PDFKit sets the CGContext origin to display-box space `(0, 0) = (cropBox.minX, cropBox.minY)` (already rotated by `page.rotation`) and restores GState after `super.draw`. Drawing raw PDF user-space quads, note icons, dark-mode image overlays, and bookmark badges without `self.transform(for: box)` shifted them by `(+94.25 pt, +57.82 pt)` under margin crop and mispositioned them under rotation.
  2. **Creation bug (`characterBounds(at:)` index drift)**: `FolioPDFNSView.handleSelectionChanged` indexed `page.characterBounds(at:)` with `selection.range(at:on:)` UTF-16 offsets, which diverge from `characterBounds(at:)` indices on PDFs with ligatures/tables (`TLCL-25.12A.pdf`), storing shifted/split quads (`0.839×` width, matching the measured `0.84×` screenshot ratio).
- **Decision (Option 1)**:
  1. **Creation**: Build unrotated PDF user-space quads via `HighlightAnnotationFactory.quads(from:on:)` using `selection.selectionsByLine()` + `lineSel.bounds(for: page)` (verified delta `0.0 pt` across `/Rotate` 0/90/270, non-zero MediaBox/CropBox, and in-app rotations). Keep the exact Section 3.4 SQLite `Quad` storage format unchanged.
  2. **On-screen rendering**: Factor native `PDFAnnotation(.highlight)` construction into shared `HighlightAnnotationFactory` used by both on-screen display (`ReaderController.syncHighlightAnnotations`, view-only tagged with `userName = "Folio"` & `FolioHighlightId`, `shouldPrint = false`, never written to the source PDF) and `AnnotatedPDFExporter` (which continues to open a fresh `PDFDocument(url:)`). Add a `1.0 pt` vertical padding on-screen only (`isOnScreenOnly == true`) to compensate for PDFKit's ~1 pt internal `.highlight` pill inset while keeping stored and exported `quadrilateralPoints` exact.
  3. **Remaining `FolioPDFPage.draw` overlays**: Concatenate `self.transform(for: box)` before drawing `drawNoteMarginIcon`, optional high-contrast highlight outlines, and `drawPreInvertedImageRegions`; draw `drawBookmarkBadge` directly in display-box coordinates at visual top-right `(dispW - inset, dispH)`.
  4. **Existing highlight verification & safe re-anchoring (A.8)**: Added `--verify-highlights` / `--repair-highlights` CLI flags and automatic per-book check on open. Before repairing any unambiguous (`matchCount == 1`) highlight with `maxDeltaPt > 2.0`, Folio creates a self-contained SQLite backup via `VACUUM INTO` (`library.sqlite.pre-highlight-repair-*.bak`) and updates only the `quads` column without changing `id`, `selected_text`, `color`, `created_at`, `updated_at`, or `user_version` (preserving full `folio-linux` compatibility).
- **Rationale**: Delegating highlight geometry to PDFKit's native `PDFAnnotation(.highlight)` and `PDFPage.transform(for: box)` eliminates hand-rolled coordinate assumptions across non-zero crop boxes, all 4 rotations, two-up spreads, HiDPI tiling, and all themes (Light, Sepia, Dark Invert, Dark Dim), with >= 95% pixel overlap verified automatically across every combination.
