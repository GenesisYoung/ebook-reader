#!/usr/bin/env bash
# Downloads PDFium binaries (bblanchon/pdfium-binaries) into vendor/pdfium/.
set -euo pipefail
VERSION="chromium/8206"   # pinned; bump deliberately
ARCH="${1:-$(uname -m)}"
case "$ARCH" in
  x86_64|x64) PKG=pdfium-linux-x64.tgz ;;
  aarch64|arm64) PKG=pdfium-linux-arm64.tgz ;;
  *) echo "unsupported arch: $ARCH" >&2; exit 1 ;;
esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/vendor/pdfium"
mkdir -p "$DEST"
URL="https://github.com/bblanchon/pdfium-binaries/releases/download/${VERSION}/${PKG}"
echo "Fetching $URL"
curl -fL --retry 3 "$URL" -o "$DEST/$PKG"
tar -xzf "$DEST/$PKG" -C "$DEST"
rm "$DEST/$PKG"
echo "$VERSION" > "$DEST/VERSION.pinned"
echo "PDFium installed at $DEST/lib/libpdfium.so"
