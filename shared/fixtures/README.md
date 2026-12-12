# Test fixtures (spec 6.4)

The PDFs are **not committed**. Generate them with the shared script, which is
deterministic (fixed seeds), so both platforms test against byte-identical files:

```bash
pip install pillow img2pdf reportlab numpy     # or: apt install python3-pil python3-img2pdf python3-reportlab python3-numpy
python3 scripts/make-fixtures.py               # all fixtures into shared/fixtures/
python3 scripts/make-fixtures.py --quick       # small 60-page scanned book (CI smoke tests)
python3 scripts/make-fixtures.py --only rotated encrypted
```

Pages of the scanned book are streamed through temporary JPEG files, so peak
memory stays low (an in-memory build was OOM-killed on a 4 GB machine).

| File | Contents | Used for |
|---|---|---|
| `fixture-scanned-500.pdf` (~212 MB) | 500 grayscale JPEG pages, 2480×3508 px (A4 @ 300 dpi), paper value 250, quality 85, Gaussian noise σ = 1.3. Random "text line" blocks, random margins of 8–12 % per edge (left/right swapped on odd `page_index`), and a 2 %-wide black scanner border on a random side when `page_index mod 7 = 3`. Combined with `img2pdf`. | PERF-1/3/5/6/7, auto crop, `is_scanned` |
| `fixture-scanned-500.expected.json` | For every page: the content rectangle that was drawn (normalized), and whether it has a border. | Auto-crop tests |
| `fixture-text-300.pdf` | 300 pages of mixed Chinese/English text (reportlab, `STSong-Light` CID font, **not embedded**, so a CJK system font such as Noto CJK is needed to *render* it; text extraction works without one). Two-level outline (10 chapters of 30 pages, each with sections; chapter *k* starts at page index 30·(k − 1), so chapter 3 → page index 60), page labels `i`–`x` then `1`…, internal links ("Back to start" footer → page index 0 on every page; "Go to Chapter 3" on page index 5), color images and bar charts on chapter openings. Title "Folio Text Fixture", author "Folio Test Suite". Page index 42 contains "The principle of locality states that programs tend to reuse data." | Search, TOC, page labels, links, dark mode with images kept in color |
| `fixture-rotated-offset.pdf` | 3 hand-written pages, MediaBox `[100 200 712 992]`. Page 1: /Rotate 0. Page 2: /Rotate 90. Page 3: /Rotate 270 with CropBox `[120 240 692 952]`. Each draws "ANCHOR" in Helvetica 12 pt at (172, 900). | Coordinate model (spec 3.4/3.5), crop conversion |
| `fixture-rotated-offset.expected.json` | Expected quad of "ANCHOR" in PDF user space, plus `x_tolerance` (1.0 pt) and `y_tolerance` (3.0 pt). | Quad tests on both platforms |
| `fixture-encrypted.pdf` | 3 pages, user password `folio` (RC4 128-bit via reportlab). | Password flow |
| `fixture-corrupt.pdf` | `fixture-text-300.pdf` truncated to one third of its size (no xref/trailer). | Error handling |

## Why the ANCHOR quad has a y tolerance

The expected quad uses Helvetica's AFM font box: ascent 718/1000 and descent
−207/1000 × 12 pt, which gives top 908.616 and bottom 897.516. Character box
APIs do not agree on a vertical extent. PDFium's `FPDFText_GetLooseCharBox`
returns 911.34 and 897.312 on Linux, and PDFKit will differ again.
Horizontal positions come from glyph advances and match exactly
(172.0 → 223.996). The tests therefore compare x within 1.0 pt and y within
3.0 pt. They also check that both platforms' quads are in unrotated user
space (MediaBox origin included) on all three pages.

## Synthetic auto-crop images (shared with macOS `AutoCrop`)

The crop unit tests (`crates/folio-core/src/crop.rs`) run on synthetic
grayscale buffers, not PDFs. The macOS implementation should generate the same
images and expect the same boxes:

- **Canvas:** 362 × 512 px (A4 at long side 512), 8-bit gray, white (255).
- **Text block** `(x0, y0, x1, y1)`: bars of value 20, 6 px tall, starting at
  `y0` and repeating every 12 px while `y + 6 ≤ y1`, each spanning `x0..x1`.
- **Cases:**
  1. *Simple margins:* text block `(36, 41, 308, 461)`. Expect
     x = 36/362 − 0.02, y = 41/512 − 0.02, x + w = 308/362 + 0.02, and
     y + h = (bottom of the last bar)/512 + 0.02. The last bar ends at
     y = 455. Tolerance is 0.01.
  2. *Black scanner border:* black (0) bands of 8 px on the left (full height)
     and 10 px on the top (full width), plus text block `(60, 80, 300, 440)`.
     Expect x = 60/362 − 0.02 and y = 80/512 − 0.02, because the borders are
     stripped as margin.
  3. *Speckle noise:* text block `(60, 80, 300, 440)` plus single black pixels
     at (5, 5) and (350, 500). Expect x = 60/362 − 0.02.
  4. *Blank page:* an all-white canvas. Expect no box (`None`).
  5. *Too small:* text block `(150, 200, 200, 240)`, less than 20 % of the
     page area. Expect no box (no crop).
- **Book-wide combination:** per-page boxes are combined per edge using the
  nearest-rank 10th percentile toward the outside (left/top: rank
  ⌈0.1·n⌉ from the low end; right/bottom: rank ⌈0.1·n⌉ from the high end).
  This is done separately for even `page_index` (`crop_odd`, human pages 1, 3,
  …) and odd `page_index` (`crop_even`).
- **Sampling:** skip the first 2 and last 2 pages, then take up to 40 pages
  spaced evenly, `lo + floor((i + 0.5) · n / 40)`. Books with ≤ 4 pages
  sample every page.
