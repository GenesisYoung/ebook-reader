#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none
O=$2
shot(){ xwd -root -silent | convert xwd:- "$O/$1.png"; }
FOLIO_TEST_IMPORT=$1 ./target/debug/folio & PID=$!
sleep 6
W=$(xdotool search --sync --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null
xdotool key --window $W ctrl+l; sleep 0.5; xdotool type --delay 50 "33"; xdotool key Return; sleep 1
for i in $(seq 1 7); do xdotool key --window $W Down; sleep 0.1; done; sleep 1.5; shot a-before
xdotool key --window $W ctrl+q; sleep 2; kill $PID 2>/dev/null; wait
./target/debug/folio & PID=$!
sleep 7; shot a-after
kill $PID; wait
