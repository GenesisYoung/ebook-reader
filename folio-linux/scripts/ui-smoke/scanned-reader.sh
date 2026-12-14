#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none FOLIO_PDFIUM_PATH=$PWD/vendor/pdfium/lib/libpdfium.so
export FOLIO_TEST_IMPORT=$1
O=$2
./target/release/folio &
PID=$!
sleep 6
shot(){ xwd -root -silent | convert xwd:- "$O/$1.png"; }
W=$(xdotool search --sync --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null; xdotool windowsize $W 1200 780
sleep 2; shot s1-open
for i in 1 2 3 4 5; do xdotool key --window $W Right; sleep 0.3; done; sleep 1.5; shot s2-turned
xdotool key --window $W ctrl+2; sleep 2; shot s3-spread
xdotool key --window $W ctrl+shift+t; sleep 0.4; xdotool key --window $W ctrl+shift+t; sleep 2; shot s4-theme
xdotool key --window $W F9; sleep 3; shot s5-sidebar
xdotool key --window $W ctrl+d; sleep 1; xdotool key --window $W ctrl+alt+4; sleep 1; shot s6-bookmark
xdotool key --window $W ctrl+w; sleep 2; shot s7-library
kill $PID; wait
