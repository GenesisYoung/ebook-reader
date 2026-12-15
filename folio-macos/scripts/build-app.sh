#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-debug}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

SDK_ARGS=()
if ! xcodebuild -version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
    if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
        SDK_ARGS=(--sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk)
    fi
fi

echo "Building Folio ($CONFIG)..."
swift build --disable-sandbox ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} -c "$CONFIG" --product Folio

BIN_DIR="$(swift build --disable-sandbox ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} -c "$CONFIG" --show-bin-path)"
OUT_DIR="$ROOT_DIR/build/$(tr '[:lower:]' '[:upper:]' <<< "${CONFIG:0:1}")${CONFIG:1}"
APP_DIR="$OUT_DIR/Folio.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_DIR/Folio" "$APP_DIR/Contents/MacOS/Folio"
cp "$ROOT_DIR/Folio/Info.plist" "$APP_DIR/Contents/Info.plist"

# Optionally compile Assets.xcassets (for Assets.car) and ship full AppIcon.icns (all 10 sizes up to 1024x1024)
if xcrun --find actool >/dev/null 2>&1 && [ -d "$ROOT_DIR/Folio/Resources/Assets.xcassets" ]; then
    xcrun actool "$ROOT_DIR/Folio/Resources/Assets.xcassets" \
        --compile "$APP_DIR/Contents/Resources" \
        --platform macosx \
        --minimum-deployment-target 14.0 \
        --app-icon AppIcon \
        --output-partial-info-plist /tmp/folio-actool-partial.plist >/dev/null 2>&1 || true
fi
if [ -f "$ROOT_DIR/Folio/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Folio/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# Copy FolioCore resource bundle (contains schema_v1.sql)
if [ -d "$BIN_DIR/FolioCore_FolioCore.bundle" ]; then
    cp -R "$BIN_DIR/FolioCore_FolioCore.bundle" "$APP_DIR/Contents/Resources/"
fi

# Ad-hoc code sign with App Sandbox entitlements (Section 4.4 & 4.9) — always last after copying resources
codesign --force --sign - --entitlements "$ROOT_DIR/Folio/Folio.entitlements" "$APP_DIR"

echo "Built and signed sandboxed bundle: $APP_DIR"
codesign -dvv "$APP_DIR" 2>&1 | grep -E "Identifier=|Signature=|Authority=" || true
codesign -d --entitlements :- "$APP_DIR" 2>/dev/null || true
