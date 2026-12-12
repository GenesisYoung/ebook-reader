# UI smoke scripts

These scripts drive the real app under Xvfb with `xdotool` and save
screenshots. They are what `docs/MANUAL_TESTS.md` refers to. They are not
part of `cargo test`, because they need an X server and take ~30 s each.

```bash
sudo apt install xvfb xdotool x11-apps imagemagick xclip dbus
cargo build            # perf-*.sh and search-perf.sh use target/release instead
export SMOKE_DATA=$(mktemp -d)       # throwaway library/data folder
OUT=$(mktemp -d)
dbus-run-session -- xvfb-run -s "-screen 0 1280x800x24" \
  scripts/ui-smoke/text-reader.sh "$PWD/shared/fixtures/fixture-text-300.pdf" "$OUT"
```

| Script | Arguments | Checks |
|---|---|---|
| `scanned-reader.sh` | pdf, outdir | open, page turns, spread view, theme cycle, sidebar, bookmark, close |
| `text-reader.sh` | pdf, outdir | go to page label, search and next result, outline, drag selection, copy (`outdir/clip.txt`), layouts |
| `search-escape-position.sh` | pdf, outdir | the position must not move when search is closed or the sidebar toggled (crops of the page indicator) |
| `cli-zoom-history.sh` | outdir | second instance forwards a file (HANDLES_OPEN), zoom, fit page, history back/forward, thumbnails, fullscreen |
| `restore-position.sh` | pdf, outdir | quit and relaunch restores the same position (compare `a-before.png` and `a-after.png`) |
| `password.sh` | encrypted pdf, outdir | wrong password, then right password, opens without asking twice |
| `perf-scanned.sh` | scanned pdf | PERF-1/4/5/7: import, drop caches (root), cold open, page turns, RSS |
| `search-perf.sh` | text pdf | PERF-9 for several queries |
