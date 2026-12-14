# Folio (macOS)

A native **macOS 14+ (Apple Silicon)** desktop PDF e-book reader built with SwiftUI, AppKit, PDFKit, Core Image, and GRDB.swift, with the **App Sandbox** enabled.

Folio is built against the shared Folio Specification (v1.0) so its SQLite schema (`shared/schema_v1.sql`), `book_id` content hashes, PDF user-space highlight quads, normalized display crop boxes, Markdown exports, and `.folio.json` exchange format match `folio-linux` exactly.

## Features

- **Library**: File/folder import (recursive, cancellable progress), drag-and-drop, Finder "Open With", 400 px cached cover thumbnails, Continue Reading row, progress bars, 5 sort orders, search, duplicate detection, missing-file "Locate…" with `book_id` check, grid/list views, metadata editing, and restore last session.
- **Reader View**: Single page, two-page spread (with cover offset), continuous vertical scroll; fit width, fit page, free zoom (`10%–800%`), pointer-anchored `⌘+scroll` / pinch, smart zoom (two-finger double tap), horizontal trackpad swipe, mouse back/forward side buttons, page rotation (`90°` steps), full-screen mode, and distraction-free Focus mode (auto-hides cursor after 2 s + top-edge hover toolbar).
- **Cropping**: Automatic scanned-book detection (`CGPDFScanner`) + background 40-page auto-crop with Otsu thresholding, scanner black-border removal, and shared odd/even page boxes; plus interactive 8-handle manual crop (odd / even / all pages).
- **Themes**: Light, Sepia (`#F4ECD8` multiply), Dark (`invert` hue-preserving lightness inversion / `dim` / `off`), follow system appearance, dark-mode original-color image preservation for text PDFs, and themed page thumbnails.
- **Navigation & Search**: Expandable PDF Outline (TOC) with current-chapter tracking, virtualized 120 pt thumbnails sidebar, Go to Page (supporting PDF PageLabels such as `iv`, `xii`), 100-entry jump history stack, and non-blocking streaming full-text search with scanned-book notice.
- **Annotations & Export**: Page bookmarks (ribbon badge, renameable), 5-color text highlights (`yellow`/`green`/`blue`/`pink`/`purple`) with floating selection menu & shortcuts (`1`–`5`, `⇧⌘H`, `⇧⌘N`, `⌫`), highlight notes (up to 10,000 chars, margin icon + hover preview), annotations sidebar with color filter, Markdown export (`⇧⌘E`), annotated PDF copy export (original PDF untouched), and cross-platform `.folio.json` export/import.
- **Accessibility & Localization**: Simplified Chinese and English UI (`ui_language` switchable live), keyboard library navigation, VoiceOver labels & tooltips, Reduce Motion support, and High Contrast highlight outlines.

## Installation (Unsigned Release `.zip`)

Without an Apple Developer ID certificate, Folio is distributed as an ad-hoc signed, sandboxed `.app` bundle inside `build/Release/Folio-1.0.0-macos-arm64.zip`:

1. Unzip `Folio-1.0.0-macos-arm64.zip` and drag `Folio.app` into `/Applications`.
2. On first launch, macOS Gatekeeper may block unsigned apps if double-clicked: **right-click (or Control-click) `Folio.app` → choose "Open" → click "Open"** in the confirmation dialog (or allow it in *System Settings → Privacy & Security*).

*(If an Apple Developer ID Application certificate and notarytool keychain profile are provided, sign and notarize `Folio.app` per Section 4.9 of the specification and package into a `.dmg`.)*

## Building from Source

### Option A: Xcode 16+ with XcodeGen (`project.yml` is the source of truth)

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Debug \
  -destination 'platform=macOS,arch=arm64' build
xcodebuild test -project Folio.xcodeproj -scheme Folio -destination 'platform=macOS,arch=arm64'
```

### Option B: SwiftPM / Apple Command Line Tools

```bash
# Run FolioCore unit tests (32 tests)
swift test --package-path Packages/FolioCore

# Generate Section 6.4 PDF test fixtures
pip install pillow img2pdf reportlab pypdf
python3 scripts/make-fixtures.py --output shared/fixtures/generated

# Run app integration & PERF-1..9 benchmark tests (17 tests)
swift test

# Build and ad-hoc sign sandboxed Folio.app (debug or release)
./scripts/build-app.sh release
```

## Data Folder & Cache

Inside the macOS App Sandbox:
- **SQLite database**: `~/Library/Containers/dev.genesisyoung.Folio/Data/Library/Application Support/Folio/library.sqlite`
- **Cover thumbnail cache**: `~/Library/Containers/dev.genesisyoung.Folio/Data/Library/Caches/Folio/covers/<book_id>.png`

You can also open the data folder directly from **Settings → Data → Open Data Folder**.

## Cross-Platform Exchange (macOS ↔ Linux)

Export `.folio.json` via **File → Export All Annotations (JSON)…** (or **Settings → Data**) and import on Linux Folio (or vice versa). See [docs/INTEROP.md](docs/INTEROP.md) for step-by-step verification instructions.

## Known Limitations (v1)

- Single-page text selection only in v1 (cross-page drags truncate at the end of the starting page).
- Scanned PDFs do not include OCR in v1 (`page_text` schema table is provisioned for P2 Vision OCR).
- Right-to-left spreads and area rectangle highlights on scanned books are deferred to P2.
- Builds produced without an Apple Developer ID certificate are ad-hoc signed rather than notarized.
- `xcodebuild`, `Instruments.app`, and `XCUITest` require full `Xcode.app` (not available in Command Line Tools-only environments).
