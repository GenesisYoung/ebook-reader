# Manual / UI test log

Automated unit and integration tests run with `cargo test` (see README).
This file records the tests run against the **real GTK app**. Unless noted,
they ran on 2026-12-12 under Xvfb 1280×800 with the debug build, driven by
`scripts/ui-smoke/*`. I checked each screenshot by eye.

| # | Test | How | Result |
|---|---|---|---|
| T1 | App starts, empty library | launch with an empty `FOLIO_DATA_DIR` | ✅ "Your library is empty" status page with Open PDF button |
| T2 | Open text book | `FOLIO_TEST_IMPORT=fixture-text-300.pdf` | ✅ import, then reader opens on page `i (1 / 300)`. Title and author come from the metadata. CJK renders (with Noto CJK installed) |
| T3 | Scanned book, auto crop | `scanned-reader.sh` | ✅ crop applied on open; margins removed at fit width |
| T4 | Page turns / spread / themes | `scanned-reader.sh` | ✅ Right ×5 goes from page 1 to 6. Ctrl+2 shows a spread. Ctrl+Shift+T cycles Light → Sepia → Dark; dark inverts the scanned page |
| T5 | Bookmarks | Ctrl+D, Ctrl+Alt+4 | ✅ red ribbon on the page; the list shows "Page 6"; delete button present |
| T6 | Go to page with labels | Ctrl+L, "42" | ✅ goes to label 42 = physical 52; indicator shows `42 (52 / 300)` |
| T7 | Position restore | `restore-position.sh`: go to label 33, scroll 280 px, quit, relaunch | ✅ restored screenshot is identical except the scrollbar overlay (206 px differ, 0 px offset). Spec allows < 5 % of viewport |
| T8 | Search | Ctrl+F "principle of locality", Return | ✅ result "1 of 1" on page 33 (index 42), highlighted in the page and listed with a snippet in the sidebar |
| T9 | Outline | Ctrl+Alt+1 | ✅ 10 chapters with indented sections and page labels; current chapter highlighted |
| T10 | Text selection + copy | drag across 3 lines, Ctrl+C, `xclip -o` | ✅ selection highlight follows lines; clipboard holds the mixed English/CJK text of exactly those lines |
| T11 | Single-page layout | Ctrl+1 | ✅ |
| T12 | Command line / second instance | `folio file.pdf` while running | ✅ second process exits 0; the primary instance imports and opens the file |
| T13 | Zoom | Ctrl++ ×2, Ctrl+9 | ✅ zoom in, then fit page shows the whole page |
| T14 | History | go to page 100, Alt+Left, Alt+Right | ✅ back to page 1, forward to 100 |
| T15 | Thumbnails | Ctrl+Alt+3 while on page 110 | ✅ after a fix (see bugs) the list scrolls to and selects page 100 (label) |
| T16 | Fullscreen | F11 | ✅ |
| T17 | Password | `password.sh`: "wrong", then "folio" | ✅ "Incorrect password … Try again", then the book opens. After a fix, it is not asked twice |
| T18 | Wayland | headless weston 13 at `--scale=2`, `GDK_BACKEND=wayland` | ✅ opens; page and UI rendered at 2× device pixels and sharp (screenshot checked) |
| T19 | .deb install | clean `ubuntu:24.04` container: `apt install ./folio_0.1.0-1_amd64.deb` | ✅ installs with dependencies, loads PDFium from `/usr/lib/folio`, opens a book under Xvfb; `apt remove` is clean |
| T20 | Validation | `desktop-file-validate`, `appstreamcli validate --no-net`, `glib-compile-schemas --strict` | ✅ (one appstream *pedantic* note: uppercase letters in the reverse-DNS id, which the spec chose) |
| T21 | Scanned book search notice | open scanned fixture, Ctrl+F "chapter" | ✅ search pane shows "This is a scanned book with no searchable text" |

## Bugs found by these tests and fixed in M1

1. **Duplicate back button in the reader header.** `AdwNavigationView`
   added its own button next to ours. Fixed with `set_show_back_button(false)`.
2. **The view jumped 10–24 pages after closing search** (T8 → T9). Cause:
   `GtkViewport` `scroll-to-focus`, triggered when the canvas grabbed focus.
   Fixed by disabling it (DECISIONS D11). Verified with
   `search-escape-position.sh`.
3. **Theme toasts queued behind each other** and showed a stale theme name.
   Fixed (D17).
4. **The password was asked twice** (import, then open). Fixed (D18).
5. **The thumbnail list did not follow the current page** when switched to
   after reading. Fixed: it now scrolls on every pane switch.
6. **`page_turn` was never logged for pre-rendered pages.** Fixed: it is now
   measured to the painted frame (D23).
7. **`import_ms` included the time spent in the password dialog.** Fixed (D24).

## Not verified in M1 (needs real hardware or a person)

- **150 % fractional scaling.** Weston 13 headless only supports integer
  scales. The code renders at `gdk::Surface::scale()` (a fractional f64)
  rounded up to device pixels, but there is no screenshot proof at 1.5×.
- **Drag and drop from a file manager.** A `DropTarget` for `GdkFileList` is
  installed but untested; xdotool cannot synthesize a DnD from another app.
- **Pinch zoom and touchpad swipe.** `GestureZoom` and horizontal-scroll
  handling are in place, but there is no touch device.
- **Smooth-scrolling frame rate (PERF-3).**
- **"Open with Folio" in a real file manager, and "Set as default PDF
  reader".**
