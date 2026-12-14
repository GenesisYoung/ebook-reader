# Cross-Platform Interoperability Verification (macOS ↔ Linux)

This guide covers the Section 6.2 M2 manual interoperability check between `folio-macos` and `folio-linux`.

## Prerequisites

1. Generate the shared fixtures on either machine (identical PDF bytes produce identical `book_id` hashes):
   ```bash
   python3 scripts/make-fixtures.py --output shared/fixtures/generated
   ```
   Copy `fixture-rotated-offset.pdf` and `fixture-text-300.pdf` to both the macOS and Linux machines so both have byte-identical PDFs.

## Test A: macOS → Linux

1. Launch **Folio (macOS)** (`open build/Debug/Folio.app`).
2. Import `fixture-rotated-offset.pdf` and `fixture-text-300.pdf` (`⌘O`).
3. Open `fixture-rotated-offset.pdf`:
   - On **Page 1** (`/Rotate 0`), select `ANCHOR` and highlight it in **Yellow** (`1`).
   - On **Page 2** (`/Rotate 90`), select `ANCHOR`, highlight in **Green** (`2`), and add a note (`⇧⌘N`): `"Rotated 90 note"`.
   - On **Page 3** (`/Rotate 270`, inset CropBox), select `ANCHOR`, highlight in **Blue** (`3`), and toggle a bookmark (`⌘D`).
4. Choose **File → Export All Annotations (JSON)…** and save as `macos-export.folio.json`.
5. Transfer `macos-export.folio.json` to the Linux machine.
6. In **Folio (Linux)**, import `macos-export.folio.json`:
   - If the PDFs are not yet in the Linux library, verify both books appear with a **"File missing"** badge; then import the same PDF files and verify they auto-link without creating duplicates.
   - Open `fixture-rotated-offset.pdf` and verify all 3 highlights align precisely over `ANCHOR` on pages 1, 2, and 3 (within 1 pt), the Green highlight shows `"Rotated 90 note"`, and page 3 shows the bookmark.

## Test B: Linux → macOS

1. In **Folio (Linux)**, add a **Pink** highlight + note on `fixture-text-300.pdf` (e.g., on Roman page `iv` and decimal page `15`), set manual crop or reading progress, and export `linux-export.folio.json`.
2. In **Folio (macOS)**, choose **File → Import Annotations (JSON)…** (or **Settings → Data → Import Annotations (JSON)…**) and select `linux-export.folio.json`.
3. Open `fixture-text-300.pdf` in **Folio (macOS)**:
   - Verify the Pink highlight renders in the exact same text position.
   - Hover the highlight / margin note icon to confirm the note preview appears.
   - Open the **Annotations Sidebar** (`⌥⌘4`) and test filtering by **Pink**.
4. Choose **File → Export Annotated PDF Copy…** and open the saved `<name> (annotated).pdf` in macOS **Preview** and Linux **Evince/Papers** to verify all `/Highlight` and `/Text` annotations render natively while the original PDF's SHA-256 remains unchanged.
