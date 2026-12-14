#!/usr/bin/env bash
# Build the .deb (spec 5.10). Requires: cargo-deb, vendor/pdfium (scripts/fetch-pdfium.sh).
# Generates the debian copyright file from packaging/debian/copyright.in plus
# every license file shipped in the pdfium-binaries archive.
set -euo pipefail
cd "$(dirname "$0")/.."
P=vendor/pdfium
[ -f "$P/lib/libpdfium.so" ] || { echo "run scripts/fetch-pdfium.sh first" >&2; exit 1; }
OUT=target/deb-assets
mkdir -p "$OUT"
VER="chromium/$(sed -n 's/^BUILD=//p' "$P/VERSION")"
{
  sed "s|@PDFIUM_VERSION@|$VER|" packaging/debian/copyright.in
  for f in "$P/LICENSE" "$P"/licenses/*; do
    echo " ."
    echo " ==== $(basename "$f") ===="
    # Debian copyright continuation lines: leading space, empty lines as " ."
    sed -e 's/^[[:space:]]*$/./' -e 's/^/ /' "$f"
  done
} > "$OUT/copyright"
cargo build --release -p folio-app
cargo deb -p folio-app --no-build --strip "$@"
ls -l target/debian/*.deb
