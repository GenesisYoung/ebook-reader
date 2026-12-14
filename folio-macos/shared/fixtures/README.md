# Folio Test Fixtures

Large test PDFs are generated locally rather than committed to git.

## Generating PDF Fixtures

Install dependencies:

```bash
pip install pillow img2pdf reportlab pypdf
```

Run the generator script (outputs into `shared/fixtures/generated/`):

```bash
python3 scripts/make-fixtures.py --output shared/fixtures/generated
```

Pass `--quick` to generate a smaller 30-page scanned fixture for fast smoke tests, or run without flags to generate the full ~200 MB 500-page `fixture-scanned-500.pdf` for PERF benchmarks.

### Generated files

| File | Description |
|---|---|
| `fixture-scanned-500.pdf` | 500 A4 @300 dpi (2480×3508 px) grayscale JPEG pages with synthetic text-line blocks, asymmetric 8–12% margins, and occasional 2% black scanner borders (~200 MB). |
| `fixture-text-300.pdf` | 300 pages of mixed Chinese/English text, multi-level outline, Roman numeral page labels for pages 1–10, internal links, and embedded color charts/images. |
| `fixture-rotated-offset.pdf` | 3 pages with non-zero MediaBox origin `[100 200 712 992]`, `/Rotate 0`, `/Rotate 90`, and `/Rotate 270` + inset CropBox; draws `ANCHOR` at known PDF coordinates. |
| `fixture-rotated-offset.expected.json` | Expected PDF user-space quads for `ANCHOR` on each page of `fixture-rotated-offset.pdf`. |
| `fixture-encrypted.pdf` | Password-protected PDF with user password `folio`. |
| `fixture-corrupt.pdf` | Truncated invalid PDF for error handling tests. |

## Synthetic Grayscale AutoCrop Test Rules

Unit tests for `AutoCrop` construct deterministic 512×384 (or 384×512) 8-bit grayscale buffers:
1. Known white margin (`255`) around dark text bars (`40`) occupying `[left, right] × [top, bottom]` -> recovered box matches expected coordinates plus 2% expansion.
2. Black scanner borders (`10`, 2%–5% wide on one or more edges, ink ratio >= 60%) -> stripped before finding content bounds.
3. Single-pixel or 1–2-row stray noise (< 0.2% ink or < 3 consecutive non-blank rows) -> ignored by denoise step.
4. Nearly blank page (content area < 20%) -> returns `nil` (no crop).
5. Book-wide odd/even aggregation -> 10th percentile toward outside edge separately for even/odd `page_index`.
