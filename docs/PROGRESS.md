# Folio Linux — Progress

## M1 completion report (2026-12-12, tag `m1`)

### Summary
The core reader works end to end on Linux:
- import or open a PDF from the open dialog, the command line or a second
  instance;
- read it in three layouts with zoom, themes and auto-crop;
- navigate by outline, thumbnails, page label, history and search;
- bookmark, select and copy;
- quit and come back to the same spot.

Rendering uses PDFium on a dedicated thread. The .deb installs and runs on a
clean Ubuntu 24.04. Every M1 item is done, except two that this headless,
GPU-less environment cannot prove (150 % fractional scaling, and two GPU-bound
performance numbers). Rotation is deferred to M3, as the spec's own M3 list
implies.

### Automated tests: all pass

| Suite | Tests | Covers |
|---|---|---|
| `folio-core` unit | 32 | book_id vectors (3.2), schema verbatim + `user_version` + WAL + read-only fallback, settings defaults, bookmarks/highlights/notes CRUD + cascade, JSON export schema validation + round trip + merge rule, Markdown export word for word, crop algorithm (Otsu, borders, noise, blank, percentile, parity, sampling), geometry for rotation 0–3 |
| `folio-render` unit | 10 | invert/sepia/dim formulas on fixed pixel values, render-worker priority order, generation cancel, dedup, LRU byte budget + protected entries |
| `folio-render` PDFium fixtures | 7 | rotated/offset geometry + ANCHOR quads, outline/labels/links/search/CJK text, BGRA themes + crop equivalence + keep-images, password errors, corrupt file, annotated-PDF export round trip (original file unchanged), scanned detection + odd/even crop + cover |
| `folio-app` unit | 5 | layout engine: continuous/single/spread, cover offset, zoom steps |
| **Total** | **54** | `cargo test --workspace` (fixture tests also run in release with `FOLIO_PDFIUM_PATH`) |

`cargo fmt --check` and `cargo clippy --workspace --all-targets` are clean
(0 warnings). The UI tests T1–T20 are in `docs/MANUAL_TESTS.md`.

### Checklist (spec 6.3, M1)

Shared acceptance items:
- [x] PDFs can be opened via the open dialog, drag and drop, and the command
  line. Verified: command line and second-instance forwarding (T12), import
  (T2). Implemented but not automatable here: `GtkFileDialog`, and a
  `DropTarget` for `GdkFileList`.
- [x] `book_id` passes all 3.2 test vectors (unit test; the same vectors are
  in `shared/book_id_vectors.json`).
- [x] Database created from the 3.3 DDL, `PRAGMA user_version = 1`. The DDL
  is `include_str!` of `shared/schema_v1.sql` (byte-identical; tested).
- [x] Single page, spread (with cover-offset toggle Ctrl+Alt+2) and
  continuous modes (T4, T11, layout unit tests).
- [x] Fit width, fit page, free zoom. Shortcuts verified (T13). Ctrl+wheel
  and pinch are implemented (anchored at the pointer) but there is no input
  device here.
- [x] TOC sidebar, thumbnails sidebar, go to page incl. labels (T6, T9, T15).
- [x] Back/forward history per 2.5 (T14). Jumps (TOC, search, go-to, links,
  first/last) push entries; plain scrolling does not.
- [x] Close and reopen restores the same page and in-page position.
  Measured error 0 px (T7).
- [x] Light/sepia/dark themes; `invert` formula unit-tested on fixed pixel
  values (T4).
- [x] Auto crop, on by default for scanned books, with shared odd/even boxes
  (T3, fixture test).
- [x] Full-screen mode (T16), plus focus mode (Shift+F11).
- [x] Full-text search: results stream in page by page from the current page
  outward; previous/next; on-page highlight; result list with snippets (T8).
  Scanned books show the "no searchable text" notice in the search pane.
- [x] Bookmarks: add/remove (Ctrl+D or the header button), list, jump,
  delete (T5).
- [x] Text selection and copy (T10).
- [~] All 2.8 shortcuts in M1 scope work, **except rotate (Ctrl+←/→)**. It
  shows "not available yet" and is deferred to M3 (DECISIONS D16).
- [x] Password-protected PDFs can be opened (T17).
- [x] Performance instrumentation logs PERF-1/2/4/5/8/9. `docs/PERF.md`
  records the first measurement with `fixture-scanned-500.pdf`.
- [x] Rendering off the main thread. All PDFium calls go through one render
  thread (`folio-render::worker`) with a priority queue, generation-based
  cancellation and dedup; results come back over a channel. Worker tests
  cover ordering, cancellation and dedup with a mock backend.

Linux-specific:
- [x] PDFium rendering backend + `bench_render` results in `docs/PERF.md`.
- [~] Runs under X11 (all tests) and Wayland (headless weston, 2× scale,
  T18). **Not verified: text sharpness at 150 % fractional scaling.** Weston
  13 headless only supports integer scales. The code renders at the
  surface's fractional scale, rounded up to device pixels.
- [x] `scripts/build-deb.sh` → `cargo deb` produces an installable .deb with
  the .desktop file (`MimeType=application/pdf`), metainfo, icon, gschema
  and copyright. Install, run and remove verified in a clean
  `ubuntu:24.04` container (T19).

### Performance (measured; details in docs/PERF.md)

| | Target | Measured |
|---|---|---|
| bench_render: open + first page (scanned, cold cache) | — | 67 ms mean |
| bench_render: 50 pages in a row, 1200 px | — | 32 ms/page mean (p95 37 ms) |
| PERF-1 open → sharp first page, in app, cold | < 1 s | 191–240 ms ✅ |
| PERF-2 import | < 1.5 s | 101–110 ms ✅ |
| PERF-4 pre-rendered page turn | < 16 ms | 13–26 ms with the Cairo renderer, 51–59 ms with GL on llvmpipe ⚠️ (app work 0.3 ms; the rest is software texture upload) |
| PERF-5 cache-miss turn | preview < 100 ms / full < 300 ms | 29–44 ms / 69–71 ms ✅ |
| PERF-7 RSS | < 1 GB | 649 MB with Cairo; 880–1054 MB with GL on llvmpipe ⚠️ (llvmpipe keeps a second RAM copy of each texture) |
| PERF-9 first search result | < 500 ms | 346 ms worst case on the 300-page fixture ✅ |

PDFium clearly meets PERF-1 and PERF-5, so a Poppler backend is not needed.
The two ⚠️ items depend on the GPU and must be re-measured on real hardware
(planned for M3, as are PERF-3 and PERF-8). If they miss there, the fixes are
listed in PERF.md.

### Incomplete items and reasons
1. **Rotation** (view `rotation`, Ctrl+←/→): M3 per spec. The key shows a
   notice.
2. **150 % fractional-scaling sharpness**: no compositor with fractional
   scaling is available headless. Needs a GNOME Wayland session.
3. **PERF-3/4/7 on real hardware**: this VM has no GPU.
4. **Collapsible TOC tree**: the M1 outline is a flat, indented list (D14).
   A tree is planned with the M2 sidebar work.
5. **zh_CN translation (`folio.mo`, localized .desktop keys)**: i18n is M3
   (D26).

### Known issues
- `fixture-text-300.pdf` uses a non-embedded CJK font. Without a CJK system
  font (e.g. `fonts-noto-cjk`), Chinese text renders blank, as in any PDFium
  viewer; text extraction and search still work. Real books normally embed
  their fonts.
- With `GSK_RENDERER=ngl` on llvmpipe, the first frame takes > 1 s (shader
  compile). The default GTK 4.14 renderer here is `gl` and is not affected.
- The library window is functional (grid, search, sort, continue reading) but
  its M2 features are unfinished: cover-generation feedback, 1000-book
  performance, duplicate handling UI.

### Deviations from the spec
All are recorded in `docs/DECISIONS.md`:
- D1: Linux code lives in a nested `folio-linux/` repo inside the shared
  folder.
- D3: Folio's own license is left as "to be decided".
- D11: the canvas is placed in a Viewport instead of implementing
  Scrollable.
- D14: the outline is a flat list.
- D16: rotate is not in M1.
- D26: no zh_CN yet.

Interpretations of ambiguous text: D4–D10, D12, D13, D15, D18.

### Extra work already done (ahead of schedule)
These are in `folio-core` with tests, plus a first UI. They will be completed
and checked off in M2:
- JSON export/import with the merge rule;
- Markdown export (matches `shared/export_example.md` word for word);
- annotated-PDF export;
- highlights/notes storage;
- a preferences dialog covering every 2.11 setting.

### Notes for the macOS side (Gemini)
These files under `folio-linux/shared/` are the Linux copies of the shared
contract and should be compared with the macOS copies for parity:
- `schema_v1.sql`
- `book_id_vectors.json`
- `folio-annotations.v1.schema.json`
- `example.folio.json`
- `export_example.md`
- `fixtures/README.md`, including the synthetic crop test images and the
  ANCHOR tolerance.

`scripts/make-fixtures.py` is meant to be shared by both platforms.
