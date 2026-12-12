# Folio for Linux

A desktop reader for PDF books, both scanned and text. Rust + GTK 4 +
libadwaita, rendering with PDFium. This is the Linux implementation of
`docs/SPEC.md` (Folio development specification v1.0). The macOS version is
built separately against the same shared data model.

**Status: milestone M1 (core reader).** See `docs/PROGRESS.md` for what is
done, `docs/DECISIONS.md` for interpretations and deviations, and
`docs/PERF.md` for measured performance.

## Install (.deb)

```bash
sudo apt install ./folio_0.1.0-1_amd64.deb
```

Requires Ubuntu 24.04 or newer (GTK ≥ 4.14, libadwaita ≥ 1.5). PDFium is
bundled in `/usr/lib/folio/`. After installing, Folio appears in the app menu
and in "Open With" for PDFs. To make it the default PDF reader, use
Preferences → General → Set as default.

## Build from source

```bash
sudo apt install build-essential pkg-config libgtk-4-dev libadwaita-1-dev gettext \
                 desktop-file-utils appstream xvfb
curl https://sh.rustup.rs -sSf | sh -s -- -y
./scripts/fetch-pdfium.sh          # pinned PDFium build → vendor/pdfium/
cargo run -p folio-app             # debug builds find vendor/pdfium automatically
```

Release builds look for PDFium in `$FOLIO_PDFIUM_PATH`, then
`<exe>/../lib/folio/`, then `/usr/lib/folio/`:

```bash
cargo build --release
FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so ./target/release/folio book.pdf
```

Build the .deb (needs `cargo install cargo-deb`):

```bash
./scripts/build-deb.sh             # → target/debian/folio_<version>_amd64.deb
```

## Tests

```bash
python3 scripts/make-fixtures.py   # test PDFs → shared/fixtures/ (≈ 213 MB, not committed)
cargo test --workspace             # 54 tests; PDFium fixture tests skip if fixtures are missing
FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so \
  cargo test --release -p folio-render --test pdfium_fixtures
cargo clippy --workspace --all-targets && cargo fmt --all --check
```

- Rendering benchmark:
  `cargo run --release --bin bench_render -- shared/fixtures/fixture-scanned-500.pdf`
- UI smoke tests (Xvfb + xdotool): `scripts/ui-smoke/README.md`

## Using Folio

- **Open:** Ctrl+O, Ctrl+Shift+O (folder), drag files onto the window, or
  `folio file.pdf …`. If Folio is already running, the files open in that
  window.
- **Read:**
  - Ctrl+1 / Ctrl+2 / Ctrl+3: single page / two-page spread / continuous.
  - Ctrl+8 / Ctrl+9: fit width / fit page. Ctrl+± or Ctrl+wheel to zoom.
  - Ctrl+Alt+C: crop margins (on by default for scanned books).
  - Ctrl+Shift+T: cycle Light → Sepia → Dark.
  - F11 fullscreen, Shift+F11 focus mode.
- **Navigate:**
  - F9 sidebar (Contents / Pages / Bookmarks / Search).
  - Ctrl+L go to page; accepts page labels such as `iv` or `42`.
  - Alt+← / Alt+→ back and forward. Ctrl+Home / Ctrl+End first and last
    page.
- **Find and mark:**
  - Ctrl+F search; Enter / Shift+Enter or Ctrl+G / Ctrl+Shift+G for
    next/previous.
  - Ctrl+D bookmark. Drag to select text, Ctrl+C to copy.
- **All shortcuts:** Ctrl+?

Folio saves your position as you read and reopens each book where you left
off.

## Data folder

| What | Where |
|---|---|
| Library database (SQLite, schema v1) | `~/.local/share/folio/library.sqlite` |
| Cover thumbnails | `~/.cache/folio/covers/` |
| Window size | GSettings `dev.genesisyoung.Folio` |

Set `FOLIO_DATA_DIR=/some/dir` to use a separate library (useful for
testing). Set `FOLIO_LOG=info` to see performance logs (`perf.*_ms`).

## Known limitations (M1)

- Page rotation is not available yet (planned for M3).
- Highlights, notes, export and the full library features arrive in M2.
- English UI only; the Chinese translation is planned for M3.
- PDFs that use non-embedded CJK fonts need a CJK system font
  (e.g. `fonts-noto-cjk`).

## Layout

```
crates/folio-core     data model, SQLite, book_id, crop, quads, export (no GTK)
crates/folio-render   PdfBackend trait, PDFium backend, render thread, cache, themes
crates/folio-app      GTK 4 / libadwaita application
bins/bench_render     rendering benchmark
shared/               cross-platform contract: schema, vectors, JSON schema, fixtures
data/ packaging/      .desktop, metainfo, gschema, icons, Debian scripts
```
