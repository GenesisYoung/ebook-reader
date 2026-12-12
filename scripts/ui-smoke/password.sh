#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none
O=$2
shot(){ xwd -root -silent | convert xwd:- "$O/$1.png"; }
FOLIO_TEST_IMPORT=$1 ./target/debug/folio & PID=$!
sleep 6; shot p1-dialog
xdotool type --delay 60 "wrong"; xdotool key Return; sleep 2; shot p2-wrong
xdotool key ctrl+a; xdotool type --delay 60 "folio"; xdotool key Return; sleep 4; shot p3-open
kill $PID; wait
