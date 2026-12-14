# Folio Linux — Performance measurements

Every number here was measured; nothing is estimated (handoff rule 5). Raw
benchmark output is in `docs/perf/*.json`.

## Test machine (M1)

| | |
|---|---|
| CPU | AMD EPYC 7713, **2 vCPUs** (KVM guest, 2.0 GHz) |
| RAM | 3.9 GB |
| GPU | **none**: headless VM. GTK runs on Xvfb with Mesa llvmpipe (software GL) |
| OS | Ubuntu 24.04, kernel 6.8, GTK 4.14.5, libadwaita 1.5.0 |
| Build | `cargo build --release` (rustc 1.100.1, opt-level 3, debug = 1) |
| PDFium | bblanchon/pdfium-binaries chromium/8206 |
| Fixture | `fixture-scanned-500.pdf`, 211.7 MB, 500 pages of 2480×3508 JPEG |

Because there is no GPU, numbers that depend on GTK drawing (PERF-3, PERF-4,
PERF-7) are **pessimistic**: llvmpipe uploads every texture on the CPU and
keeps a second copy of it in system RAM. PDFium numbers (bench_render) do not
depend on this. All targets must be re-measured on real desktop hardware in
M3.

## 1. bench_render (spec 5.6 risk control)

```bash
FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so \
  cargo run --release --bin bench_render -- shared/fixtures/fixture-scanned-500.pdf --drop-caches
```

Output width is 1200 px: a fit-width page on a 1280-px window at scale 1.
Rendering uses PDFium on one thread, exactly as the app's render thread does,
with no theme. `--drop-caches` empties the Linux page cache before each open,
so file I/O is included (cold).

### Scanned book, cold page cache (`m1-bench-scanned-cold.json`)

| Measurement | n | mean | p50 | p95 | max |
|---|---|---|---|---|---|
| Open document (`FPDF_LoadDocument`) | 5 | 3.2 ms | 2.6 | 5.9 | 5.9 |
| First page preview (300 px) | 5 | 27.8 ms | 26.3 | 33.9 | 33.9 |
| First page full res (1200×1697) | 5 | 36.0 ms | 35.8 | 37.0 | 37.0 |
| **Open + preview + first page** | 5 | **67.2 ms** | 64.8 | 77.4 | 77.4 |
| Pages 1–50 preview (¼ res) | 50 | 20.3 ms | 19.7 | 25.1 | 26.6 |
| **Pages 1–50 full res, 50 in a row** | 50 | **32.4 ms** | 30.9 | 37.4 | 42.3 |
| 2× HiDPI full res (2400 px), pages 1–10 | 10 | 38.5 ms | 34.5 | 56.5 | 56.5 |
| Full res + dark invert, pages 1–10 | 10 | 52.7 ms | 50.9 | 60.0 | 60.0 |

### Scanned book, warm, pages 201–250 (`m1-bench-scanned-warm-p200.json`)

| Measurement | n | mean | p50 | p95 | max |
|---|---|---|---|---|---|
| Open + preview + first page | 5 | 61.7 ms | 61.3 | 65.5 | 65.5 |
| 50 pages in a row, full res | 50 | 31.4 ms | 30.1 | 36.4 | 39.4 |
| 50 pages in a row, preview | 50 | 20.0 ms | 19.3 | 25.9 | 28.2 |

### Text book (`fixture-text-300.pdf`, pages 11–60, `m1-bench-text.json`)

| Measurement | n | mean | p50 | p95 | max |
|---|---|---|---|---|---|
| Open + preview + first page | 5 | 31.6 ms | 17.9 | 67.6 | 67.6 |
| 50 pages in a row, full res | 50 | 4.8 ms | 4.7 | 6.0 | 6.2 |
| 50 pages in a row, preview | 50 | 9.6 ms | 9.4 | 12.1 | 15.2 |
| Full res + dark invert | 10 | 21.2 ms | 21.1 | 22.9 | 22.9 |

Observations:
- On scanned pages, the ¼-resolution preview costs about 60 % of a full
  render, because JPEG decoding dominates. The preview therefore helps
  little on scanned books. The full-resolution render alone is already well
  under the 300 ms PERF-5 budget.
- On text pages the "preview" is slower than the full render. The preview is
  rendered first and pays for loading and parsing the page; the full render
  reuses the cached `FPDF_PAGE`.
- Dark invert adds ~20 ms per 1200-px page (8 MB pixel pass on 2 cores).
- **Conclusion: PDFium meets PERF-1 and PERF-5 with a wide margin on this
  machine. There is no reason to consider Poppler.**

## 2. In-app instrumentation (release build, Xvfb 1280×800)

The app logs `perf.<metric>_ms` with tracing target `perf` (`FOLIO_LOG=info`).
For PERF-1, the page cache was dropped (`echo 3 > /proc/sys/vm/drop_caches`)
after importing and before launching. The book was already in the library.

| ID | Target | Measured (M1) | Status |
|---|---|---|---|
| PERF-1 open → sharp first page (scanned 500 p) | < 1 s | **191–240 ms** (3 cold runs with the default `gl` renderer: 191, 222, 240) | ✅ |
| PERF-2 first import incl. book_id + metadata | < 1.5 s, UI not blocked | **101–110 ms** (scanned), 52–297 ms (text) | ✅ |
| PERF-3 continuous scroll 60 fps | 60 fps | not measured in M1. Xvfb + llvmpipe cannot give meaningful frame timings. Planned for M3 on real hardware | ⏳ M3 |
| PERF-4 page turn, page pre-rendered | next frame (< 16 ms) | **13–26 ms** with `GSK_RENDERER=cairo`; **51–59 ms** with the default `gl` renderer (42–46 ms with `ngl`) on llvmpipe. The app's own work is 0.3 ms; the rest is the software paint/texture upload | ⚠️ environment-limited, see below |
| PERF-5 page turn, cache miss | preview < 100 ms, full < 300 ms | preview **29–44 ms**, full **69–71 ms** (in-app, end to end) | ✅ |
| PERF-6 cache cap | 512 MB default, enforced | enforced by `LruCache` (byte-accounted, unit tested); visible pages are protected | ✅ |
| PERF-7 RSS after opening the test book | < 1 GB | after reading 12 single pages + 6 end/home jumps + 60 page-downs: **880 MB / 1043 MB / 1054 MB** peak (3 runs, default `gl` renderer); **649 MB** with the Cairo renderer | ⚠️ see below |
| PERF-8 library ready with 1000 books | < 1.5 s | not measured (M2 library work). Empty/1-book library: 1–240 ms | ⏳ M2 |
| PERF-9 search 500-page text PDF, first result | < 500 ms | 300-page fixture: **346 ms** for a phrase 42 pages from the start; **7–10 ms** for words on every page | ✅ (300 p) |

### PERF-4 and PERF-7 on this machine

Turning to a page that is already rendered involves only a re-layout
(measured: 0.26–0.40 ms of app code). The rest is GTK drawing a new 8 MB
texture for the first time. On llvmpipe that upload is a CPU copy (~40–55 ms
with the GL renderers, 13–26 ms with Cairo). Every uploaded texture also
lives twice in system RAM: our `GdkMemoryTexture` plus llvmpipe's copy. The
cache budget is 512 MB of *our* textures, so RSS can exceed 1 GB under
software GL, while Cairo stays at 649 MB.

On a machine with a GPU, the upload goes to VRAM over DMA. This must be
confirmed by measurement in M3, not assumed. If it still misses the target,
these options are planned:
1. Pre-upload prefetched textures. Drawing them once off-screen during idle
   frames moves the upload out of the turn.
2. Lower the default cache budget, or count GL copies against it.
3. Keep scanned pages as 8-bit gray textures (`G8`), which is 4× less memory.

### Renderer comparison (same scenario, cold cache)

| `GSK_RENDERER` | open_first_page | cached page turn | peak RSS |
|---|---|---|---|
| gl (GTK 4.14 default here: `GskGLRenderer`) | 161–240 ms | 51–59 ms | 880–1054 MB |
| ngl | 1155–1430 ms\* | 42–46 ms | 967 MB |
| cairo | 91–155 ms | 13–26 ms | 649 MB |

\* With `ngl`, the first frame compiles shaders on llvmpipe, which takes over
1 s each launch on this machine.

The renderer GTK picked by default was checked with `GSK_DEBUG=renderer`.

## How to reproduce

```bash
./scripts/fetch-pdfium.sh && python3 scripts/make-fixtures.py
cargo build --release
export FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so
./target/release/bench_render shared/fixtures/fixture-scanned-500.pdf --drop-caches   # needs root for cold numbers
FOLIO_LOG=info ./target/release/folio shared/fixtures/fixture-scanned-500.pdf 2>&1 | grep perf
```
