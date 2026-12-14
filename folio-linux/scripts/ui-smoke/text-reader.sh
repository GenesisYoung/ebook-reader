#!/bin/bash
cd "$(dirname "$0")/../.."
export FOLIO_DATA_DIR=$SMOKE_DATA FOLIO_LOG=info GDK_BACKEND=x11 GTK_A11Y=none
export FOLIO_TEST_IMPORT=$1
O=$2
./target/debug/folio &
PID=$!
sleep 6
shot(){ xwd -root -silent | convert xwd:- "$O/$1.png"; }
W=$(xdotool search --sync --onlyvisible --class folio | head -1); xdotool windowactivate --sync $W 2>/dev/null; xdotool windowsize $W 1200 780
sleep 2
xdotool key --window $W ctrl+l; sleep 0.5; xdotool type --delay 50 "42"; xdotool key Return; sleep 2; shot t1-goto
xdotool key --window $W ctrl+f; sleep 0.5; xdotool type --delay 60 "principle of locality"; sleep 4; shot t2-search
xdotool key Return; sleep 2; shot t3-next
xdotool key Escape; sleep 0.5; xdotool key --window $W F9; sleep 0.5; xdotool key --window $W ctrl+alt+1; sleep 2; shot t4-outline
xdotool mousemove 500 300 mousedown 1 mousemove 700 330 mousemove 900 360 mouseup 1; sleep 1; shot t5-select
xdotool key ctrl+c; sleep 0.5; xclip -o -selection clipboard > $O/clip.txt 2>/dev/null
xdotool key --window $W ctrl+3; xdotool key --window $W ctrl+1; sleep 2; shot t6-single
xdotool key --window $W ctrl+shift+e; sleep 2; shot t7-export
kill $PID; wait
