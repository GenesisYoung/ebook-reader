#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so
FOLIO_TEST_IMPORT=$1 ./target/release/folio & PID=$!
sleep 6
W=$(xdotool search --sync --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null
for q in "principle of locality" "pipeline" "第1章" "zzzz-not-there"; do
  echo "query: $q"
  xdotool key --window $W ctrl+f; sleep 0.5; xdotool key ctrl+a; xdotool type --delay 30 "$q"; sleep 5
  xdotool key Escape; sleep 0.5
done
grep VmHWM /proc/$PID/status
kill $PID; wait
