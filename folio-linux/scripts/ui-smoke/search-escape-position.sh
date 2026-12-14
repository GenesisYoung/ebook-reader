#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none
export FOLIO_TEST_IMPORT=$1
O=$2
./target/debug/folio &
PID=$!
sleep 6
shot(){ xwd -root -silent | convert xwd:- -crop 300x40+100+0 "$O/$1.png"; }
W=$(xdotool search --sync --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null; xdotool windowsize $W 1200 780
sleep 2
xdotool key --window $W ctrl+f; sleep 0.5; xdotool type --delay 60 "principle of locality"; sleep 4; shot r0
xdotool key Return; sleep 2; shot r1
xdotool key Escape; sleep 1.5; shot r2
xdotool key --window $W F9; sleep 1.5; shot r3
xdotool key --window $W ctrl+alt+1; sleep 1.5; shot r4
kill $PID; wait
