#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none
O=$1
shot(){ xwd -root -silent | convert xwd:- "$O/$1.png"; }
./target/debug/folio & PID=$!
sleep 5
# second instance with a file argument -> forwarded to the primary (HANDLES_OPEN)
./target/debug/folio $PWD/shared/fixtures/fixture-text-300.pdf; echo "second instance exit=$?"
sleep 4
W=$(xdotool search --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null
shot u1-cli
xdotool key --window $W ctrl+plus; sleep 0.3; xdotool key --window $W ctrl+plus; sleep 1.5; shot u2-zoom
xdotool key --window $W ctrl+9; sleep 1.5; shot u3-fitpage
xdotool key --window $W ctrl+l; sleep 0.5; xdotool type --delay 50 "100"; xdotool key Return; sleep 1.5
xdotool key --window $W alt+Left; sleep 1.5; shot u4-back
xdotool key --window $W alt+Right; sleep 1.5; shot u5-forward
xdotool key --window $W ctrl+alt+3; sleep 3; shot u6-thumbs
xdotool key --window $W F11; sleep 2; shot u7-full
kill $PID; wait
