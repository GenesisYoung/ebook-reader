# Folio (macOS) Milestone Progress

## M1 Completion Report (2026-12-11)

### Shared Acceptance Checklist (Section 6.2)
- [x] PDFs can be opened via the open dialog (`⌘O` / `⇧⌘O`), drag and drop, and command line / Finder "Open With" (`Info.plist` `com.adobe.pdf`, `FolioAppDelegate.application(_:open:)`, `CommandLine.arguments`)
- [x] `book_id` computation passes all 3 test vectors in Section 3.2 (streaming `FileHandle` seek path + `Data` + `shared/book_id_vectors.json`)
- [x] Database is created with verbatim DDL from Section 3.3, `PRAGMA user_version = 1`, `PRAGMA journal_mode = WAL`, `PRAGMA foreign_keys = ON`, `PRAGMA busy_timeout = 5000`, and matches `shared/schema_v1.sql` verbatim (verified byte-for-byte in `DatabaseTests`)
- [x] Single page (`⌘1`), two-page spread (`⌘2`, with cover offset toggle `⌥⌘2`) and continuous scroll (`⌘3`) modes can be switched
- [x] Fit width (`⌘8`), fit page (`⌘9`), free zoom (`⌘=`/`⌘-`/`⌘0`, `⌘+scroll wheel` anchored at pointer, pinch `magnify(with:)`, manual `scaleFactor` recomputed on resize)
- [x] TOC sidebar (`OutlineView`), thumbnails sidebar (`ThumbnailGridView`, 120 pt virtualized off-main-thread with crop applied), go to page (`⌥⌘G`, supports PDF PageLabels such as `iv`, `x`, with out-of-range validation)
- [x] Back/forward history (`⌘[` / `⌘]`) follows rules in Section 2.5 (max depth 100, pushes on jumps only, clears forward stack)
- [x] Closing and reopening restores the same page and in-page position (verified in `testReaderControllerFlowAndRestore`, error < 1% of page height; debounced 1 s write + immediate flush on close, app deactivate, and quit)
- [x] Light/sepia/dark themes (`⇧⌘T` + follow system appearance); dark `invert` formula verified by unit tests (`ThemeMathTests`) for white→`0x1E`, black→`0xD8`, hue preservation, involution, sepia `#F4ECD8`, dark `dim`, and 64³ LUT accuracy
- [x] Auto crop (on by default for scanned books) with shared odd/even page boxes (`ScannedDetector` + `AutoCrop` + `AutoCropService`, verified on synthetic grayscale buffers and `fixture-scanned-500.pdf`)
- [x] Full-screen mode (`⌃⌘F`, `Esc` exits)
- [x] Full-text search (`⌘F`, 300 ms debounce, streaming background results, `⌘G`/`⇧⌘G` wrap-around, `#FFD60A`/`#FF9F0A` on-page highlighting); scanned books show `"This is a scanned book with no searchable text"`
- [x] Bookmarks (`⌘D` toggle, rename, delete, list/jump in sidebar, top-right ribbon badge drawn in `FolioPDFPage`)
- [x] Text selection and copy (built-in `PDFView` character selection and `⌘C`)
- [x] All shortcuts from Section 2.8 in M1 scope implemented (`FolioCommands` + `FolioPDFNSView.keyDown` with input focus conflict rule)
- [x] Password-protected PDFs can be opened (`passwordPromptSheet`, unlimited retries, password never saved; verified on `fixture-encrypted.pdf`)
- [x] Performance instrumentation logs PERF-1/2/4/5/9 via `PerfLogger`; `docs/PERF.md` records actual Apple Silicon measurements on `fixture-scanned-500.pdf`
- [x] Rendering is off the main thread (`PDFDocument` init detached, `PDFView` background tiles, dedicated background queues for thumbnails, covers, auto-crop, and search; verified programmatically — see note below on Instruments GUI)

### macOS-Specific M1 Checklist
- [x] Sandbox enabled (`Folio/Folio.entitlements`: `app-sandbox`, `files.user-selected.read-write`, `files.bookmarks.app-scope`, verified on ad-hoc signed `build/Debug/Folio.app`); security-scoped bookmarks saved/restored in `book_locations.bookmark_data` and folder bookmarks in `settings`
- [ ] `xcodegen generate && xcodebuild build` succeeds in a clean environment; `swift test` passes — **Partially complete**:
  - `swift test --package-path Packages/FolioCore` passes (**28/28 tests in 7 suites**).
  - Root `swift test` (`FolioTests`) passes (**12/12 integration & benchmark tests**).
  - `./scripts/build-app.sh debug` compiles, bundles, and ad-hoc signs sandboxed `build/Debug/Folio.app`.
  - **Incomplete in this environment**: `xcodegen` and `Xcode.app` (`xcodebuild` / `Instruments.app`) are not installed on this machine (Apple Command Line Tools only). `project.yml` is authored and maintained per Sections 4.2/4.9, ready to run `xcodegen generate && xcodebuild build` on any machine with Xcode 16+ installed.

### Deviations Recorded in `docs/DECISIONS.md`
- **DEC-001**: Direct `PRAGMA user_version` migration instead of GRDB `DatabaseMigrator` (avoids creating extra `grdb_migrations` table).
- **DEC-002**: 64³ GPU `CIColorCubeWithColorSpace` LUT fallback for dark `invert` when `FolioInvert.ci.metallib` is not compiled (CLT lacks `xcrun metal`, and CIKL strings are deprecated).
- **DEC-003**: Dual XcodeGen (`project.yml`) + SwiftPM (`Package.swift` + `scripts/build-app.sh`) build setup for CLT-only environments.
- **DEC-004 / DEC-005**: Auto-crop fallback for ≤ 4 page documents and linear-interpolated 10th/90th percentile outward edge aggregation.
- **DEC-006**: Folder security-scoped bookmarks stored in `settings` (`imported_folders`).
- **DEC-007**: Fixed UTC timestamp `2026-12-12 00:00` in `shared/export_example.md`.
- **DEC-008**: `FolioPDFPage` uses Objective-C associated objects (zero Swift stored properties) to preserve PDFKit's private `PDFPage` initializers.
- **DEC-009**: `scripts/build-app.sh` selects `MacOSX26.5.sdk` on CLT-only macOS 27 setups where `MacOSX27.0.sdk` requires Xcode's `SwiftUIMacros` plugin.

### Measured Performance Summary (Apple Silicon, Debug Build)
- **PERF-1** (`open_first_page_ms`, 500p / 216.6 MiB scanned PDF): **48.19 ms** (target < 1,000 ms)
- **PERF-2** (`import_ms`, 500p / 216.6 MiB): **56.60 ms** (target < 1,500 ms)
- **PERF-4** (`page_turn_ms`, cached): **0.005 ms** (target < 16 ms)
- **PERF-5** (cache miss low-res / high-res): **13.92 ms** / **46.18 ms** (targets < 100 ms / < 300 ms)
- **PERF-7** (RSS): **132.1 MB** (target < 1,024 MB)
- **PERF-9** (`search_first_result_ms`, 300p text PDF): **24.01 ms** (target < 500 ms)

### Known Issues / Follow-ups for M2
- Manual interactive verification of `Folio.app` relaunch with security-scoped bookmarks, GUI dark-mode visual contrast, and `xcodegen generate && xcodebuild build` on a machine with Xcode 16+ installed.
- Highlights creation UI (`SelectionMenu`), notes editor, manual crop overlay, Markdown/PDF/JSON export UI menus, and metadata editing are scheduled for **M2**.

---

## M2 Completion Report (2026-12-12)

### Shared Acceptance Checklist (Section 6.2)
- [x] Library: import files/folders (with progress & cancel), 400 px cover thumbnails, "Continue reading" top 6 row, progress percentage (`Unread` / `N%` / `Finished`), search (title/author/file name), 5 sort orders, duplicate detection, grid & list views, edit book metadata (`EditBookMetadataSheet`), remove from library (without deleting file)
- [x] Missing file detection (`File missing` badge) and "Locate…" with `book_id` verification (mismatched book prompts whether to import as a new book)
- [x] Highlights (exact 5 colors `#FFD60A`, `#30D158`, `#64D2FF`, `#FF6482`, `#BF5AF2`, floating `SelectionFloatingMenu` & `ExistingHighlightMenu`, change color, delete with soft-delete cascade to notes, `1`–`5` / `⇧⌘H` / `⇧⌘N` / `⌫` shortcuts, single-page selection truncation), notes on highlights (`NoteEditorSheet`, max 10,000 chars, margin note indicator icon & hover preview), annotations sidebar (`AnnotationListView` with Bookmarks/Highlights tabs and color filter)
- [x] Highlight quads match Section 3.4: verified on `fixture-rotated-offset.pdf` across `/Rotate 0`, `/Rotate 90`, `/Rotate 270` and non-zero MediaBox `[100 200 712 992]`, all 8 quad coordinates strictly within **< 1.0 pt** of `fixture-rotated-offset.expected.json`
- [x] Markdown export (`⇧⌘E`, `ExportController.exportMarkdown`) matches `shared/export_example.md` word for word (`ExportTests.testMarkdownExportMatchesSharedExample`)
- [x] Annotated PDF copy export (`AnnotatedPDFExporter`, File → Export Annotated PDF Copy…) writes standard `/Highlight` (with relative `quadrilateralPoints`, `/CA 0.4`, `/Contents`, `/T "Folio"`, `/NM` UUID) and `/Text` bookmark annotations to `<name> (annotated).pdf`, reopens and verifies annotation count, and leaves original PDF hash unchanged (`testAnnotatedPDFCopyExport`)
- [x] JSON export/import (`.folio.json`, all books or single book, File menu & Settings → Data): round-trip test passes, importing `shared/example.folio.json` succeeds, unknown fields ignored, `version: 2` rejected with `"Please update the app"`, orphan imported books show as missing and auto-link on later PDF import, and output satisfies `shared/folio-annotations.v1.schema.json`
- [x] Manual crop (`ManualCropSheet` draggable 8-handle overlay with Odd Pages / Even Pages / All Pages targets, persisting `crop_mode = 'manual'` and `crop_odd`/`crop_even` in SQLite)
- [x] Preferences (`SettingsView`) covers all P0/P1 groups and keys in Section 2.11 (General, Appearance, Reading, Annotations, Performance, Data)
- [x] Restore last session on launch (`restore_session` + `last_open_book_id` in `AppState.init()`)
- [ ] **Cross-platform interoperability check**: Step-by-step manual verification guide written in `docs/INTEROP.md` (requires running both `folio-macos` and `folio-linux` manually by the user)

### Test Results (M2)
- `FolioCoreTests`: **30/30 tests in 7 suites passed** (+2 new tests: JSON Schema contract validation, orphan JSON import auto-linking).
- `FolioTests`: **14/14 integration & benchmark tests passed** (+2 new tests: Annotated PDF copy export with original hash invariance, Highlights/Notes/ManualCrop/Metadata full controller flow; plus tightened `< 1.0 pt` quad assertions).
- Sandboxed `build/Debug/Folio.app`: Built and ad-hoc signed with `app-sandbox`, `files.user-selected.read-write`, and `files.bookmarks.app-scope`.

### Deviations / Notes (M2)
- Updated `scripts/make-fixtures.py` `fixture-rotated-offset.expected.json` bottom Y bound for all-uppercase `"ANCHOR"` from `baseline - descender` to `baseline` (`900.0`) because uppercase glyphs have no descenders, aligning expected tight bounds to `< 0.5 pt` against PDFKit's `characterBounds(at:)`.
- `xcodegen` and `Xcode.app` remain unavailable in this CLT-only environment; `project.yml` stays synced with all new M2 files (auto-included via `sources: path: Folio`).

---

## M3 Completion Report (2026-12-12)

### Shared Acceptance Checklist (Section 6.2)
- [x] Focus mode (`⇧⌘F`, hides toolbar/sidebar/overlays, auto-hides cursor after 2 s of stillness, top-edge hover reveals toolbar, `Esc` exits), page rotation (`⌘L`/`⌘R`, 90° steps persisted per book), trackpad horizontal swipe page turns in paginated modes, two-finger double-tap smart zoom (`fit_page` ↔ `fit_width`), and mouse back/forward side buttons
- [x] Dark mode keeps images in original colors (dimmed) for text PDFs via exact involution pre-inversion in `ThemeMath` + `FolioPDFPage` (`DEC-010`); scanned books (`is_scanned = 1`) remain fully inverted (verified in `ThemeMathTests` & `testDarkModeImagePreservationAndThemedThumbnails`)
- [x] Thumbnails apply the active theme (`Light` / `Sepia` / `Dark invert` / `Dark dim`) and include theme key in `ThumbnailCache`
- [x] Accessibility: accessible labels & shortcut tooltips across controls, full keyboard navigation in library (`←`/`→`/`↑`/`↓` + `Return` + visible focus ring), Reduce Motion respected (`accessibilityReduceMotion`), High Contrast 1 px highlight outlines (`accessibilityDisplayShouldIncreaseContrast`), system font styles
- [x] Chinese and English UI (`L10n.swift` + `Localizable.xcstrings`, live switching via `ui_language`: `system` / `zh-Hans` / `en`)
- [x] Performance: PERF-1 through PERF-9 all measured on Apple Silicon and recorded in `docs/PERF.md` — every target passed
- [x] Memory: Full 500-page sequential scroll through 216.6 MiB `fixture-scanned-500.pdf` kept cache peak at `155.2 MB / 256 MB cap` and final process RSS at `383.8 MB` (< 1,024 MB PERF-7 target)
- [x] Error handling (all 5 cases in Section 2.13) verified by automated tests: corrupt PDF rejection, encrypted PDF password retries, missing file + `book_id` mismatch handling, failed single-page gray placeholder, and DB migration failure backup + read-only recovery
- [x] `README.md`: installation (including right-click → Open for unsigned `.zip`), building (XcodeGen + SwiftPM), features, data folder, cross-platform exchange, and known limitations

### macOS-Specific M3 Checklist
- [x] Complete menu bar (`File` / `Edit` / `View` / `Go` / `Window` / `Help`) with all Section 2.8 shortcuts
- [x] Unsigned release `.zip` (`build/Release/Folio-1.0.0-macos-arm64.zip`, ad-hoc signed with App Sandbox entitlements) with right-click → Open instructions in `README.md` (no Apple Developer account provided)
- [ ] `XCUITest` execution: Full `FolioUITests/FolioUITests.swift` authored covering every Section 4.9 flow (`-FolioUITestMode YES`, `FOLIO_TEST_IMPORT`, page turns, 3 layout switches, bookmark, dark theme, relaunch restore), ready to run under Xcode 16+ (`xcodebuild test`); could not be executed directly in this CLT-only environment without `Xcode.app` / `XCTest.framework`.

### Test Summary (M3 Final)
- `FolioCoreTests`: **32/32 tests in 7 suites passed**
- `FolioTests`: **17/17 integration & benchmark tests passed**
- Total automated tests: **49/49 passing (100%)**

---

## Post-M3 Fixes & UI Verification (2026-12-12)

### Launch Crash Fix (`613e568`)
- [x] Removed `PDFView` self-delegation (`self.delegate = self`) in `FolioPDFNSView` and moved `PDFViewDelegate` to a dedicated `FolioPDFViewDelegateProxy` object, eliminating the infinite recursion in `-[PDFView PDFViewWillChangeScaleFactor:toScale:]`.
- [x] Added an `isRecomputingScale` re-entrancy guard in `FolioPDFNSView.recomputeScaleForCurrentMode()` / `setScaleFactor(_:anchoredAt:)`.
- [x] Made `ReaderController`'s `FolioPageAnnotationProvider` methods thread-safe via an `NSLock`-synchronized `RenderSnapshot` (PDFKit calls `FolioPDFPage.draw(with:to:)` on `PDFKit.PDFTilePool.workQueue`).
- [x] Added `testPDFViewInNSWindowResizeAndZoomSmoke` to `FolioTests/FolioIntegrationTests.swift`.

### Toolbar Label Audit & Native Full-Screen Reading Mode
- [x] **Toolbar label fix & audit**: Added `.labelsHidden()`, `.accessibilityLabel(...)`, and `.fixedSize()` to `Picker("Layout", ...)` and `Picker("Sidebar", ...)` in `Folio/Reader/ReaderView.swift`, Cover Offset `Toggle`, Zoom/Crop `Menu`s, `Picker("Sort", ...)` and `Picker("View", ...)` in `Folio/Library/LibraryView.swift`, `Picker("Annotation Section", ...)` in `Folio/Reader/Sidebar/AnnotationListView.swift`, and `Picker("Apply to", ...)` in `Folio/Reader/ManualCropSheet.swift`.
- [x] **True native macOS full-screen reading**:
  - Opening a book restores per-window full-screen state (defaulting to native macOS full screen via `WindowFullScreenBridge`, supporting both green title-bar button and `⌃⌘F`, and preventing duplicate windows on file open via `.handlesExternalEvents`).
  - Hides window title bar, reader toolbar, and sidebar so only pages show edge to edge on a dark `#1C1C1E` background.
  - Overlaid floating toolbar appears on top-edge pointer hover or toolbar-dependent shortcuts (`⌥⌘G`, `⌘F`, `⌘1`–`⌘3`, `⌘+`/`⌘-`/`⌘0`/`⌘8`/`⌘9`, `⌥⌘0`–`4`, `⇧⌘T`, `⌘D`, `⌥⌘C`, `⌘L`/`⌘R`) without pushing pages down, and auto-hides along with the cursor after 2 seconds of pointer stillness.
  - `Esc` reliably leaves full screen (via `WindowFullScreenBridge` window-scoped key monitor + `FolioPDFNSView.keyDown`).
  - Per-window full-screen preference is remembered across close/reopen and preserved when returning to the library (`prepareForReturnToLibrary()`).
- [x] **Fit-Width / Fit-Page scale recomputation fix**: Fixed `FolioPDFNSView.computeTargetScale` to use unscaled viewport points (`scrollView.contentSize` / `bounds.size`) instead of `contentView.bounds.size` (which scales with `PDFView.scaleFactor`), so entering and leaving full screen recomputes scale accurately with zero `setFrameSize` recursion.
- [x] Added `testFullScreenReadingModeStateAndScaleRecompute` in `FolioTests/FolioIntegrationTests.swift`.
- [x] Built and launched sandboxed Release `build/Release/Folio.app` in both windowed and full-screen modes (`0` crash reports in `~/Library/Logs/DiagnosticReports/Folio-*.ips`).

### Verification Screenshots (Live `build/Release/Folio.app`)

#### Reader Toolbar (Windowed Mode — `1180×760`, no vertical squeezed `"Layout"` label)
![Reader Toolbar](screenshots/reader-toolbar.png)

#### True Native Full-Screen Reading Mode (`1470×923`, edge-to-edge on dark background, title bar & toolbar auto-hidden)
![Full-Screen Reading](screenshots/reader-fullscreen.png)

### Updated Test Summary
- `FolioCoreTests`: **32/32 tests in 7 suites passed**
- `FolioTests`: **19/19 integration, smoke & full-screen tests passed**
- Total automated tests: **51/51 passing (100%)**

---

## Zoom / Fit & Auto-Crop Margins Fix (2026-12-14)

### What Changed
- [x] **Exact Fit Width & Fit Page math (`FitScaleCalculator` in `FolioCore`)**:
  - Fit Width: `scale = (viewWidth - 2*outerMargin - interPageGap*(columns-1)) / sum(pageWidths)` with `outerMargin <= 8 pt` and `interPageGap <= 8 pt` (sums actual left + right display page widths in two-page spread mode).
  - Fit Page: `min(scaleW, (viewHeight - 2*outerMargin) / max(pageHeights))`.
  - Removed extra scroll-view insets (`automaticallyAdjustsContentInsets = false`, `contentInsets = .zero`, `scrollerStyle = .overlay`), aligned paginated jumps to top of page when Fit Width exceeds viewport height, and triggered refit cleanly on window resize, full-screen enter/exit, layout change, sidebar/search toggle, crop updates, and spread page-size changes (all re-entrancy guarded with zero delegate recursion).
  - Updated toolbar zoom menu indicator to show active mode and real effective scale (`"Fit Width · 150%"`, `"Fit Page · 112%"`, `"150%"`).
- [x] **Auto-crop margins ("Crop Margins", default ON for fit modes, per-book remembered)**:
  - Default `cropMode` is now `.auto` for all books (text and scanned PDFs) whenever `defaultZoom` is a fit mode, cached per book in SQLite `book_view_state` (`crop_mode`, `crop_odd`, `crop_even`).
  - For text PDFs (`isScanned == false`), `AutoCropService` renders low-res grayscale pages off the main thread, detects tight non-white content bounds (`AutoCrop.textContentBox`, preserving thin rules/page numbers + 2% padding), and takes the **union** separately across odd pages and across even pages (`AutoCrop.bookBoxes(..., strategy: .union)`) so nothing clips and pages don't jump.
  - Applied in-memory via `FolioPDFPage` `cropBox` override (source PDF file is never modified); manual override and full-page reset remain in the toolbar Crop menu (`⌥⌘C`).
- [x] **Native Retina vector sharpness**:
  - `FolioPDFNSView` uses native PDFKit vector rendering (`interpolationQuality = .high`), syncs `layer?.contentsScale` and `documentView?.layer?.contentsScale` to `window.backingScaleFactor` in `viewDidMoveToWindow()` / `viewDidChangeBackingProperties()`, disables `shouldRasterize`, and sets `layerUsesCoreImageFilters = !filters.isEmpty` (zero offscreen CI filter texture in Light mode).
- [x] **Removed duplicate `.onOpenURL` handler** in `FolioApp.swift` so LaunchServices file opens don't double-open the same book.

### CSAPP Acceptance Measurement (Two-Page Spread, Identical `1400×862` Window / `1400×797` Viewport)
Tested on `Computer Systems: A Programmer's Perspective (3rd)` (1,122 pages, pages 55–56 spread) at 2× Retina (`2800×1724` px):

| Metric | Folio (Live `Release/Folio.app`, Fit Width + Crop Margins ON) | macOS Preview Fit-to-Window Baseline (`PDFView autoScales=true`, uncropped `.twoUp`) | Ratio / Target |
| --- | --- | --- | --- |
| Effective scale factor | **`1.4957`** (`Fit Width · 150%`) | `0.9827` (`98%`) | **`1.522×`** (target `>= 1.15×`) |
| Measured Aside box width (2× PNG px) | **`1,288 px`** | `846 px` | **`1.522×`** (exact pixel match) |
| Horizontal window fill | **`1,394.5 / 1,400 pt` (`99.6%`)** (outer margin `2.5–3.1 pt`) | `1,209.7 / 1,400 pt` (`86.4%`, `95 pt` gray margin each side + wide white page margins) | Edge-to-edge |
| Auto-crop odd / even union boxes (CSAPP) | Odd `x=0.106, w=0.755`; Even `x=0.147, w=0.757` | Uncropped (`w=1.000`) | Zero clipped text |
| Backing scale & vector sharpness | `2.0×` Retina native vector (`0` crashes) | `2.0×` Retina native vector | Crisp edges at 2× |

> Note: Screen Recording TCC is not granted to the headless terminal session, so Folio's screenshots are captured directly from the live launched sandboxed `build/Release/Folio.app` at 2× Retina while the Preview Fit-to-Window baseline is rendered through Apple's native `PDFView` (`autoScales = true`, `.twoUp`, uncropped) at the exact same `1400×862` window / `1400×797` viewport size.

#### Folio — CSAPP Two-Page Spread (`1400×862`, `Fit Width · 150%`, Auto-Crop ON)
![Folio CSAPP Two-Page Spread](screenshots/csapp-folio-spread.png)

#### macOS Preview Fit-to-Window Baseline — Same CSAPP Spread (`1400×862`, `98%`, Uncropped)
![Preview CSAPP Two-Page Spread Baseline](screenshots/csapp-preview-baseline.png)

#### Native 2× Retina Sharpness & Text-Height Comparison (1:1 Pixels, `1.52×` Larger Text)
![2x Retina Sharpness Comparison](screenshots/csapp-sharpness-2x.png)

### Final Test Summary
- `FolioCoreTests`: **40/40 tests in 8 suites passed** (including 6 new `FitScaleCalculatorTests` and 2 new `AutoCropTests` for `textContentBox` + union odd/even aggregation)
- `FolioTests`: **20/20 integration, smoke, full-screen & spread fit/crop/sharpness tests passed** (including `testSpreadFitWidthAutoCropAndSharpness`)
- Total automated tests: **60/60 passing (100%)**

---

## Highlight Offset Fix (Part A — 2026-12-15)

### Root Cause & Chosen Fix (`DEC-011`)
- **Step 0 Diagnosis**: Confirmed two interacting bugs on `TLCL-25.12A.pdf` page 42 with margin crop active (`cropBox = (94.248, 57.816, 459.0, 675.576)`):
  1. `FolioPDFPage.draw(with:to:)` drew raw PDF user-space coordinates into PDFKit's display-box CGContext without `self.transform(for: box)`, shifting overlays by `(+94.25 pt, +57.82 pt)`.
  2. `FolioPDFNSView.handleSelectionChanged` indexed `page.characterBounds(at:)` with `selection.range(at:on:)`, which diverged on table text in `TLCL-25.12A.pdf` (`0.839×` width split across rows), whereas `selection.selectionsByLine()` + `lineSel.bounds(for: page)` returned the exact unrotated box `(242.0, 551.958, 148.836, 13.776)` across crop and all 4 rotations.
- **Fix (Option 1)**:
  - Shared `HighlightAnnotationFactory` creates view-only native `PDFAnnotation(.highlight)` instances for on-screen rendering (`ReaderController.syncHighlightAnnotations`, O(1) single-page updates, never written to source PDF) and shares the exact quad-point packing with `AnnotatedPDFExporter`.
  - `handleSelectionChanged` now builds quads exclusively via `selectionsByLine()` + `bounds(for:)`.
  - `FolioPDFPage.draw(with:to:)` wraps note margin icons, high-contrast outlines, and dark-mode image overlays in `context.concatenate(self.transform(for: box))` and renders bookmark ribbons at visual top-right in display-box coordinates.
  - Added `--verify-highlights` / `--repair-highlights` and safe on-open DB-backed re-anchoring (`VACUUM INTO` backup before updating only `quads`, preserving `id`, `selected_text`, `color`, `created_at`, `updated_at`).

### A.8 Verification Report (Live User DB)
Before repair, all 3 saved TLCL page 42 highlights had drifted `characterBounds(at:)` quads (up to `124.5 pt` mismatch). After automatic backup (`library.sqlite.pre-highlight-repair-20261215-003915.bak`) and re-anchoring, `--verify-highlights` reported:
```text
=== FOLIO HIGHLIGHT VERIFICATION REPORT (repair=false) ===
Total active highlights checked: 3
[ok] book="The Linux Command Line, 7th Internet Edition" page=42 id=bf8d28cd-75c7-43f8-a4d2-99b292ce503c matches=1 max_delta=0.00 pt text="Move to the end of the text file"
[ok] book="The Linux Command Line, 7th Internet Edition" page=42 id=69ac43ab-cfc5-42ad-a37c-c5a401e4a14a matches=1 max_delta=0.00 pt text="Move to the end of the text file"
[ok] book="The Linux Command Line, 7th Internet Edition" page=42 id=24f7af25-b119-47d3-8222-72cb00b38e10 matches=1 max_delta=0.00 pt text="Scroll up one line"
Summary: ok=3 repaired=0 mismatch=0 ambiguous_or_missing=0
============================================================
```

### A.9 Verification Screenshots (`TLCL-25.12A.pdf`, Page 42, Two-Up Spread, Fit Page, Margin Crop ON)

#### Light Theme (4 right-page colors + note margin icon + left-page yellow highlight)
![TLCL Highlights Light](screenshots/tlcl-highlights-light.png)

#### Dark Invert Theme (All 5 highlight colors + note icon aligned & readable)
![TLCL Highlights Dark](screenshots/tlcl-highlights-dark.png)

### Part A Test Summary
- `FolioCoreTests`: **40/40 tests in 8 suites passed**
- `FolioTests`: **23/23 tests passed** (added A.7.1/A.7.3 selection round trip & corner mapping, A.7.2 >=95% pixel overlap across crop/rotations/scales/spreads, and A.8 verification & safe re-anchoring)
- Total automated tests: **63/63 passing (100%)**

---

## App Icon Integration (Part B — 2026-12-15)

### Changes & Build Wiring
- Installed the delivered `Folio-AppIcon-simple.zip` icon set (matching Section B.2 design brief: Big Sur squircle, `#9B7CD8 → #7B5BB6 → #3A2670` gradient, white open book with 3 faint lines per page) into `Folio/Resources/Assets.xcassets/AppIcon.appiconset/` (10 PNGs + `Contents.json`).
- Generated `Folio/Resources/AppIcon.icns` (498 KB, all 10 sizes `16×16` through `1024×1024`) via `iconutil` and stored the 1024 px master PNG in `design/icon/AppIcon-1024.png`.
- Added `CFBundleIconFile = AppIcon` and `CFBundleIconName = AppIcon` to `Folio/Info.plist` and `project.yml`, plus `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon` in `project.yml` target settings.
- Updated `scripts/build-app.sh` to compile `Assets.xcassets` into `Assets.car` (415 KB, when `actool` is present) and copy the full `AppIcon.icns` into `Contents/Resources/` before ad-hoc code signing.

### B.6 Verification
- `./scripts/build-app.sh debug` and `./scripts/build-app.sh release` both succeed and ship `Contents/Resources/AppIcon.icns` (498 KB) + `Contents/Resources/Assets.car` (415 KB) with `CFBundleIconFile` and `CFBundleIconName` set to `AppIcon`.
- `codesign --verify --deep --strict` passed on both `build/Debug/Folio.app` and `build/Release/Folio.app` (`valid on disk`, `satisfies its Designated Requirement`).
- Registered both bundles with LaunchServices (`lsregister -f`) and confirmed `NSWorkspace.shared.icon(forFile:)` resolves the app icon across all 32 system sizes (`16×16` through `2048×2048`) with transparent outer margin (`alpha = 0.00`).
- Note: `xcodegen` is not installed in this environment and the Xcode EULA has not been accepted on this host, so `project.yml` is wired and ready for `xcodegen && xcodebuild -scheme Folio build` once installed/accepted.

#### Bundled App Icon Verification (16, 32, 64, 128, 512 px — Light & Dark Backgrounds)
![App Icon Preview](screenshots/app-icon-preview.png)

---

## Annotation Restore & Duplicate Fixes (2026-12-15)

### Confirmed Root Cause (`DEC-012`)
- **Primary root cause of Bug 1 ("removed highlights come back")**: `FolioPDFNSView` did not override `menu(for:)`. Right-clicking a native `PDFAnnotation(.highlight)` surfaced PDFKit's built-in `"Remove Highlight"` (`_removeMarkup:`) and `"Add Note"` (`_addNote:`) items, which mutated `page.annotations` in memory without touching SQLite (`deleted_at` remained `NULL`). Adding any subsequent highlight on the page triggered `syncHighlightAnnotations(forPageIndex:)` from SQLite and restored every still-active row.
- **Secondary contributors also resolved**:
  - `syncPageHighlights` did not call `PDFView.annotationsChanged(on: page)` after mutating `page.annotations` (leaving PDFKit's Metal/CA tile caches stale until scroll/zoom).
  - Re-highlighting identical or overlapping text inserted duplicate active rows in SQLite (confirmed on the live TLCL database: 24 active rows, 0 tombstones, including 12 stacked rows on page 46 around `/usr/local` and 3+2 stacked rows on page 42).
  - `saveNote` / `deleteNote` did not re-sync `PDFAnnotation.contents` on screen, and DB write errors were swallowed via `try?`.

### Changes Implemented
- **Idempotent Reconciler, Context Menu Interception, Tile Invalidation & Error Surfacing (`a6a256d`)**:
  - `HighlightAnnotationFactory.syncPageHighlights` reconciles Folio-owned `PDFAnnotation`s idempotently (updates color/contents in place, replaces on geometry change, removes stray/duplicate Folio IDs, leaves non-Folio annotations untouched, enforces the post-sync count invariant).
  - `FolioPDFNSView.invalidateAnnotations(on:)` calls `PDFView.annotationsChanged(on:)` and page-rect `setNeedsDisplay` on both `PDFView` and `documentView`.
  - Overrode `FolioPDFNSView.menu(for:)` to intercept PDFKit's built-in `_removeMarkup:` / `_addNote:` / `_addMarkup:` and route Remove Highlight, Change Color, Add/Edit/Delete Note, Copy, Highlight, and Zoom through `ReaderController` + SQLite.
  - `ReaderController.saveNote` and `deleteNote` re-sync `PDFAnnotation.contents` and invalidate tiles immediately; replaced swallowed `try?` DB writes with `do/catch` + `guardWritableDatabase` surfacing errors via toast/alert.
- **Overlap Geometry & Atomic Merge (`c4ce788`)**:
  - Added `HighlightOverlap` (`isSameLine`, `rectsOverlap`, `overlaps`, `isContained`, `geometricUnion`, `clusterOverlapping`) in `FolioCore`.
  - Added atomic `AppDatabase.mergeHighlights(survivorId:mergedQuads:mergedSelectedText:color:absorbIds:now:)` preserving and combining non-empty notes (`"\n\n"`, capped at `Note.maxLength`) before soft-deleting absorbed highlights and cascading to their notes.
- **Merge-Never-Stack & Add Note Lifecycle (`f5cf52f`)**:
  - `ReaderController.createOrMergeHighlight` enforces the Section 4.2 rule: disjoint → insert; contained → recolour differing members or toast `"Already highlighted"`; partial/spanning overlap → atomic merge into the oldest survivor via `PDFSelection.add(_:)` (with geometric quad-union fallback).
  - `createHighlightFromCurrentSelection(openNoteEditor: true)` routes through the same merge rule, pre-fills existing notes, and soft-deletes a freshly created transient highlight if the user cancels or saves an empty note (leaving pre-existing highlights untouched).
- **Idempotent Load-Time Deduplication (`5631b69`)**:
  - Added `HighlightAnnotationFactory.deduplicateBookHighlights` invoked on book open (right after `verifyHighlights(... repair: true)` and before `syncHighlightAnnotations`). Transitively clusters overlapping active highlights per page, creates a `pre-duplicate-cleanup` SQLite backup via `VACUUM INTO` only when multi-member clusters exist, merges each cluster keeping the oldest survivor ID and most recently updated member's colour, and logs a one-line summary.

### Live Verification (`TLCL-25.12A.pdf` + Copied Live User DB)
- **Before load-time deduplication**: 24 active highlights, 0 deleted (page 42: 6 active; page 46 `/usr/local`: 12 stacked active).
- **After Launch 1 (`build/Release/Folio.app`)**:
  - Backup created: `library.sqlite.pre-duplicate-cleanup-20261215-025241.bak` (126,976 bytes).
  - Logged: `Deduplicated 4 highlight cluster(s), tombstoned 11 overlapping row(s) for book "The Linux Command Line, 7th Internet Edition"`.
  - Page 42: `6 → 3` active (`3` tombstones); Page 46: `12 → 4` active (`8` tombstones); Pages 43, 44, 45, 47 untouched. Total: **13 active + 11 tombstones** (0 hard-deleted).
- **After Launch 2 (Idempotency)**: Zero clusters merged, zero extra backups created, zero rows modified, zero crash reports in `~/Library/Logs/DiagnosticReports/Folio*`.

#### Deduplicated TLCL Page 46 (`/usr/local` Paragraph — Single Translucent Layer per Highlight)
![TLCL Deduplicated Page 46](screenshots/tlcl-dedupe-page46.png)

### Test & Build Summary
- `FolioCoreTests`: **45/45 tests in 9 suites passed** (added 5 `HighlightOverlap` & atomic `mergeHighlights` unit tests).
- `FolioTests`: **27/27 tests passed** (added 4 Section 6.1 integration tests covering permanent removal + context menu interception, merge-never-stack/recolour, note reuse/cancel cleanup/annotation sync, load-time dedupe + backup + idempotency, and randomized invariant verification).
- Total automated tests: **72/72 passing (100%)**.
- Built & ad-hoc sandbox-signed `build/Debug/Folio.app`, `build/Release/Folio.app`, and `build/Release/Folio-1.0.0-macos-arm64.zip` (`codesign --verify --deep --strict` passed).
