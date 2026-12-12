#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=${FOLIO_LOG:-info} GDK_BACKEND=x11 GTK_A11Y=none FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so
export FOLIO_TEST_IMPORT=$1
echo "== run 1 (import)"
./target/release/folio & PID=$!; sleep 6; kill $PID; wait
sync; echo 3 > /proc/sys/vm/drop_caches
echo "== run 2 (cold cache, book in library)"
./target/release/folio & PID=$!
sleep 6
W=$(xdotool search --sync --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null
xdotool key --window $W ctrl+1; sleep 2
for i in $(seq 1 12); do xdotool key --window $W Right; sleep 0.6; done
for i in $(seq 1 3); do xdotool key --window $W End; sleep 0.8; xdotool key --window $W Home; sleep 0.8; done
xdotool key --window $W ctrl+3; sleep 1
for i in $(seq 1 60); do xdotool key --window $W Page_Down; sleep 0.15; done
sleep 2
grep -E "VmRSS|VmHWM" /proc/$PID/status
kill $PID; wait
