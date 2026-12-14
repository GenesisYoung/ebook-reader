# Folio Linux — Decisions and deviations

Where the spec (`docs/SPEC.md`, v1.0) is ambiguous, the handoff prompt says to
pick the most conservative interpretation and record it here. Deviations from
the spec are listed here too, and in the PROGRESS report for that milestone.
Each entry says what was decided, why, and whether the macOS version needs to
match it (**shared**) or not (**Linux only**).

## Repository and process

### D1. Linux code lives in `folio-linux/`, a nested git repo (Linux only)
The user said both agents work in the same folder,
`/root/dev/e-book-reader`. The spec calls for a separate repo named
`folio-linux` (5.3). To avoid touching files the macOS agent may create, all
Linux work is in the subfolder `folio-linux/`. It has its own git history and
tags (`m1`, …). Nothing outside this folder was modified.

Note: the parent folder is itself a git repo
(`origin = github.com/GenesisYoung/ebook-reader`). If the parent repo ever
runs `git add .`, it will see `folio-linux/` as an embedded repository. The
owner should choose between a submodule, merging the histories, or a separate
remote.

### D2. Files under `shared/` are the cross-platform contract (shared)
These files under `folio-linux/shared/` are the Linux copies of the shared
artifacts from spec 5.1:
- `schema_v1.sql`
- `example.folio.json`
- `folio-annotations.v1.schema.json`
- `book_id_vectors.json`
- `export_example.md`
- `fixtures/README.md`

The Rust code `include_str!`s `schema_v1.sql` directly, so the DDL cannot
drift from the shared file. The macOS version should use byte-identical
copies. If the two agents' copies are later merged into a single top-level
`shared/`, nothing else needs to change.

### D3. Folio's own license is not chosen (Linux only, owner decision)
The spec gives the licenses of the dependencies but not Folio's own. Picking
an open-source license is the owner's call, so the packages say
`LicenseRef-proprietary` ("all rights reserved, license to be decided"). This
appears in Cargo, the AppStream metainfo, and the Debian copyright file. The
PDFium license texts and all 18 third-party license files from the
pdfium-binaries archive are included verbatim in
`/usr/share/doc/folio/copyright`.

## Data model and algorithms (spec 2.3, 3.x)

### D4. Reading position (shared, spec 3.3 `reading_progress`)
`page_index` is the page that contains the **top edge of the viewport**.
`offset_in_page` is how far down that page the top edge is, as a fraction of
the page height in [0, 1). In single/spread modes the offset is 0. The
"current page" shown in the UI and used for history is the page under the
**vertical midline** of the viewport. Restoring sets the scroll position to
`page.y + offset · page.h`. Measured restore error after a restart: 0 px (see
MANUAL_TESTS T7).

### D5. `progress` fraction
`progress = (page_index + offset_in_page) / page_count`. It is set to 1.0 when
the last page is fully visible. A book counts as Finished at ≥ 0.995 (spec
2.2).

### D6. Auto-crop details (shared, spec 2.3.3)
- **Percentile:** "10th percentile toward the outside" uses **nearest rank**:
  rank = ⌈0.1·n⌉ (1-based), counted from the low end for left/top and from
  the high end for right/bottom. It never interpolates, so the result is
  always a real page's edge.
- **Sampling:** skip the first 2 and last 2 pages, then take up to 40 pages
  spaced evenly, index = `lo + floor((i+0.5)·n/40)`. With ≤ 4 pages there is
  nothing left after skipping, so every page is sampled.
- **Edges:**
  - "Content edge" = the first run of 3 consecutive non-blank lines.
  - The box ends at the last ink line of the last such run.
  - Then 2 % padding is added per edge, clamped to [0, 1].
  - Scanner border strip: rows/columns with ≥ 60 % ink, scanned inward from
    each edge, at most 8 % of the dimension.
- **Parity:** `crop_odd` applies to even `page_index` (human pages 1, 3, 5).
  If one parity has no usable samples, it borrows the other parity's box.
- **Defaults:** auto-crop is on by default only for books detected as scanned
  (`is_scanned`). Text PDFs start with crop off.

### D7. Quad vertical tolerance (shared, `fixture-rotated-offset`)
PDFium's loose char box and the AFM font box differ by up to ~2.7 pt
vertically, while x matches exactly. The expected-quad file therefore has
`x_tolerance: 1.0` and `y_tolerance: 3.0`. See `shared/fixtures/README.md`.

### D8. Rounding in JSON export (shared)
The "3 decimal places" rule is applied to **coordinates only**: quad points
and crop boxes. Other fractions (`progress`, `offset_in_page`, `zoom_scale`)
are written as full-precision doubles, so a round trip does not move the
reader. The spec text is ambiguous here; this is the reading that loses no
data.

### D9. Markdown export: one heading per highlight (shared)
`export_example.md` is reproduced word for word. When several highlights fall
on the same page, each gets its own `### Page N` heading rather than being
grouped under one. Order: page_index, then the top of the first quad
descending (top of page first). This matches the example's structure exactly
and keeps every highlight block self-contained for re-import.

### D10. Extra settings key `last_session_book` (Linux only)
"Restore last session" (spec 2.11) needs to remember which book was open. It
is stored as a settings row `last_session_book = <book_id>`. The schema
allows arbitrary keys and spec 3.3 does not forbid extra keys. macOS may
ignore it; the JSON export does not include settings.

## UI (spec 2.4–2.9)

### D11. `PageCanvas` is placed in a `GtkViewport`, not a `GtkScrollable` (Linux only)
The spec suggests a custom widget in a `ScrolledWindow`. The canvas reports
the whole document size through `measure()` and draws only the visible
region, which `snapshot()` clips. Implementing `GtkScrollable` by hand would
duplicate what `GtkViewport` already does. Consequence: the Viewport's
`scroll-to-focus` must be **disabled**. Otherwise, every time the canvas
regains focus (for example after closing search), the view jumps to an
arbitrary offset. This bug was found during M1 testing and fixed.

### D12. Spread layout: no spine gap, cover alone on the right (shared, spec 2.4)
In two-page spreads, the two pages touch (gap 0 at the spine), like an open
book. The normal page gap separates spreads. With "cover offset" on, page 1
is shown alone in the **right** half.

### D13. Fit modes in continuous scroll use the widest page (Linux only)
Fit width / fit page compute **one** scale for the whole document from the
widest (cropped) page, so pages of different sizes keep their relative size,
as in print. Per-page fit would make mixed-size documents jump in size.

### D14. Outline sidebar is a flat, indented list (deviation, Linux only) — resolved in M2, see D42
The TOC is a `GtkListBox` with each level indented. It cannot be expanded or
collapsed yet; that is planned for M2 with `GtkTreeListModel`. All entries
are visible and jumpable, the current chapter is highlighted, and depth is
shown by indentation.

### D15. Escape and Copy routing (Linux only)
- **Escape** is a *local* `GtkShortcutController` on the reader, not a
  window accelerator. That way, entries, popovers and dialogs handle Escape
  first. On the reader it clears, in order: the selection, then the search
  bar, then focus mode, then fullscreen.
- **Ctrl+C** (`win.copy`) copies the reader selection. If an editable text
  widget (search entry, page entry) has focus, the action passes the copy to
  that widget instead, so normal text copying still works.

### D16. Rotate is not implemented in M1 (deviation)
The Rotate shortcuts exist and show a toast saying "not available yet". The
spec lists rotation under M3 (view state `rotation`). The layout code already
handles page /Rotate.

### D17. Toasts replace each other (Linux only)
A new toast dismisses the previous one instead of queueing behind it.
Pressing "cycle theme" twice otherwise showed "Theme: Sepia" while the screen
was already dark.

### D18. Password hand-off after import (shared intent)
"The password is not saved" (2.12) is read as "never written to disk". A
password typed during import is held in memory and passed once to the open
that immediately follows, so the user is not asked twice. It is then dropped.
Re-opening the book later asks again.

### D19. Window geometry in GSettings (Linux only)
Window width, height and maximized state are stored in GSettings
(`dev.genesisyoung.Folio` schema, shipped in the .deb). Reading preferences
stay in the SQLite `settings` table so they follow the library. When the
schema is not installed (`cargo run`), geometry is simply not persisted.

## Rendering (spec 5.4–5.6)

### D20. pdfium-render with `thread_safe`, one global `Pdfium` (Linux only)
PDFium is bound once per process (`OnceLock<Pdfium>`). The crate's
`thread_safe` feature is required to keep the `Pdfium` binding in a static.
All PDFium **calls** still happen only on the render thread (spec 5.4): the
backend object is created inside the render thread's factory closure and
never leaves it. Import metadata, covers, thumbnails, search and auto-crop
are all jobs on that same thread, at lower priorities.

### D21. Where `libpdfium.so` is loaded from (Linux only)
Search order:
1. `$FOLIO_PDFIUM_PATH`
2. `<exe>/../lib/folio/`
3. `/usr/lib/folio/`
4. `/app/lib/` (Flatpak)
5. Debug builds only: the workspace `vendor/pdfium/lib/`
6. The system library path

Release builds never look in the source tree; tests of release builds set
`FOLIO_PDFIUM_PATH`.

### D22. "Keep images in color" uses PDFium color-scheme rendering
`FPDF_RenderPageBitmapWithColorScheme_Start` needs a pause callback and a
`FPDF_RenderPage_Continue` loop; without them it renders nothing. Image
rectangles are then dimmed. If more than 40 % of the page is bright after
rendering (for example a full-page photo of a light page), it falls back to
full inversion.

### D23. Page-turn timing when the page is already rendered (Linux only)
PERF-4 measures until the page is **on screen**. When the next page is
already in the cache, no render result arrives. The turn therefore attaches a
one-shot `after-paint` handler to the frame clock and logs
`perf.page_turn_ms` when the frame is painted. A cache miss logs
`perf.page_turn_preview_ms` when the ¼-resolution preview arrives (PERF-5
low-res), and `perf.page_turn_ms` when full resolution arrives.

### D24. `perf.import_ms` excludes time spent in the password dialog
Otherwise PERF-2 would measure how fast the user types.

## Packaging (spec 5.10)

### D25. The .deb is built by `scripts/build-deb.sh`
cargo-deb cannot generate files, so the script first writes
`target/deb-assets/copyright`: the header from
`packaging/debian/copyright.in` plus every PDFium license text. It then runs
`cargo deb --strip`. The binary is built with `debug = 1` for useful
backtraces; stripping takes it from 73 MB to 7.6 MB.

### D26. Localization (`folio.mo`, `Name[zh_CN]`) is deferred to M3
Spec 5.10 lists `/usr/share/locale/zh_CN/LC_MESSAGES/folio.mo`, but i18n is
an M3 item in the checklist. The M1 .deb ships English only.

## Highlights and notes (spec 2.7, M2)

### D27. Light-theme Multiply is drawn as an opaque, pre-mixed fill
With a translucent top layer, GSK's GL renderer (GTK 4.14) applies the alpha
twice in `BlendMode::Multiply`. Measured on white: yellow came out as
(194, 187, 155) instead of (255, 239, 157). Folio therefore pre-mixes the
color with white, `c' = 1 − 0.40 + 0.40·c`, and multiplies it at alpha 1.
Since `dst · c'` equals `mix(dst, dst·c, 0.40)`, this is exactly Multiply at
alpha 0.40 on any backdrop: paper, sepia or image. Measured after the change:
green (172, 237, 188) and yellow (255, 239, 157), matching the spec values.
Dark themes use a Normal blend at alpha 0.35, as specified.

### D28. The selection menu waits for page text
A drag that starts before the page's text layer has loaded has no character
range yet. The menu is shown when the text arrives (`sel_menu_pending`), not
silently dropped.

### D29. Keyboard handling while the annotation popover is open
The autohide popover takes keyboard focus, so neither the canvas key
controller nor the application accelerators see key presses. The popover has
its own capture-phase controller that handles 1–5, Delete, Ctrl+Shift+H and
Ctrl+Shift+N. With a highlight active and no selection, 1–5 **recolors** that
highlight. Spec 2.8.4 only covers "with a selection"; recoloring an active
highlight is an extension that does not conflict with it.

### D30. Note marker hit area
The 14×12 px margin marker accepts clicks and hover within 4 px of its edges.
Hovering it shows the first 400 characters of the note as a tooltip; the full
note opens in the editor.

### D31. The sidebar tab is named "Notes"
It contains two inner tabs, "Bookmarks" and "Highlights", as spec 2.7
describes. The Highlights tab has an All / five-color filter (radio toggles).
Each row shows the color bar, page label, quoted text (3 lines) and a note
excerpt; activating a row jumps to the highlight and selects it.

## Library (spec 2.2, M2)

### D32. "All Books" is a virtualized GridView / ListView
A `FlowBox` creates every card and decodes every cover: 1000 covers at
400×566 RGBA come to about 900 MB of textures. Folio now uses one
`gio::ListStore` behind a `gtk::GridView` (grid) or `gtk::ListView` (list),
and only the visible view is attached to the model. Covers are decoded at
card size (150 px wide; 40 px in the list; times the scale factor) by one
background thread, in request order, into a FIFO cache of 400 textures. The
on-disk cover stays at the spec's 400 px.

### D33. Cover decoding starts after the library's first frame
Before its first allocation, GridView binds about 200 items. Decoding their
covers right away kept the main thread busy and pushed the first frame back.
Requests are now held until the first painted frame and then released in
display order. Measured with 1000 books, release build, cold page cache:
`perf.library_ready_ms` 931–974 ms (it was 1511–1703 ms with immediate
decoding).

### D34. `perf.library_ready_ms` runs from process start to the first painted frame
PERF-8 says "launch to interactive library". `perf::mark_start()` is the
first statement in `main`; the metric is logged in the frame clock's
`after-paint` handler for the first frame after the library is populated.
Nothing is logged when restore-session goes straight into a book.

### D35. Library view and sort order are device-local GSettings
The `library-view` and `library-sort` keys are UI state, like window
geometry, and are not in the shared settings table (spec 3.3 has no key for
them).

### D36. Card context menu
Right-click or long-press on a card: Open, Edit Info…, Show in Files,
Remove from Library…. Remove is a soft delete (`books.deleted_at`, spec 3.3)
after a confirmation that says the file is not deleted and that annotations
are kept. A toast offers Undo, which clears `deleted_at`. Edit Info changes
title/author (NFC-normalized, empty author → NULL); Save is disabled while
the title is empty.

### D37. The annotated PDF carries no appearance streams
Highlights are written with /QuadPoints, /C, /Contents, /T, /NM and the
Print flag. Poppler (Evince/Papers) generates the appearance; the
`export_annotated_copy_round_trip` test renders the page with `pdftoppm`
before and after export and checks that the changed pixels are yellow.

## Manual crop (spec 2.3.3, M2)

### D38. Manual crop editor
"Crop Margins Manually…" in the reader menu opens a dialog showing the
current page, uncropped and unthemed (longest side 560 px), with a crop box.
The box starts at the page's current crop, or a 5 % inset if there is none.
It has eight handles plus the interior for moving. Grab distance is 10 px,
minimum size is 10 % of the page per axis, and the box is clamped to the
page (`folio_core::crop::{hit_handle, drag}`, unit-tested). "Apply to Odd
Pages / Even Pages / All Pages" writes `crop_odd` / `crop_even` (spec 3.5
parity: odd means human page numbers 1, 3, 5…) rounded to 3 decimals, and
sets `crop_mode = manual`. "Reset" makes the box the full page; applying a
full-page box clears that parity, and if both parities are cleared the mode
returns to `none`. There is no shortcut for the editor (the spec lists none);
Ctrl+Alt+C still toggles auto crop.

## Preferences and session (spec 2.11, M2)

### D39. Page-turn animation is a 120 ms fade-in
Spec 2.3.1 allows "no animation, or a fade-in ≤ 150 ms that can be disabled
in settings". In single-page and spread modes, a page change fades the pages
from 35 % to 100 % opacity over 120 ms (ease-out). It is off when
`page_turn_animation` is false or when GTK animations are disabled (the
system "Reduce motion", spec 2.12). Continuous scrolling is not animated.
PERF-4 still measures the first frame after the turn, which already shows
the new page.

### D40. Missing covers are regenerated on demand
Covers used to be generated only at import, so "Clear thumbnail cache" or a
deleted cache file left cards blank permanently. When the library cannot
decode a cover, it renders one in the background at Analysis priority (spec
2.2 step 7 rules), once per book per session, then retries every waiting
card size. The import's own cover job still runs; the regeneration job skips
rendering if the file appeared in the meantime. This also replaced a racy
1.5 s refresh timer after import.

### D41. `ui_language` is stored but has no effect until i18n (M3)
The preference row exists and saves the value. The zh-Hans UI is an M3
checklist item (D26).

### D42. Collapsible outline (resolves D14)
The outline stays a `GtkListBox`; outlines are small, and the current-chapter
tracking already uses its rows. `GtkTreeListModel` was not needed. Entries
with children get a disclosure button (▾/▸, with the accessible "expanded"
state). Collapsing hides all descendant rows; Left collapses the focused
entry or moves focus to its parent, and Right expands. Everything starts
expanded, as in M1. When the current chapter is inside a collapsed entry,
the nearest visible ancestor is highlighted instead; the tree is not
expanded automatically, so it doesn't fight the user's choice. The collapsed
state is not persisted.
