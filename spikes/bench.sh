#!/bin/zsh
# Live-thumbnail cost benchmark. Needs Screen Recording + control grants for OneWindowSpike.
# Usage: spikes/bench.sh [captureFps] [size]
set -uo pipefail
cd "${0:A:h}"
FPS=${1:-10}; SIZE=${2:-240}; TFPS=${3:-30}
OUT=$PWD/out/bench-fps$FPS-size$SIZE-content$TFPS.txt; : > $OUT

sample() { # label pids...   -> avg CPU% per process over 4 x 3s samples (first top sample discarded)
  local label=$1; shift
  local args=(); for p in "$@"; do args+=(-pid $p); done
  top -l 5 -s 3 -stats pid,command,cpu,mem "${args[@]}" 2>/dev/null \
    | awk -v L="$label" '/^PID/{s++; next} s>1 && $1 ~ /^[0-9]+$/ {cpu[$2]+=$3; n[$2]++; mem[$2]=$4}
        END {for (c in cpu) printf "%-28s %-16s cpu=%6.1f%%  mem=%s\n", L, c, cpu[c]/n[c], mem[c]}' | tee -a $OUT
}

pkill -x Ticker; pkill -x OneWindowSpike; sleep 1
open -n build/Ticker.app --args --windows 20 --fps $TFPS; sleep 4
WS=$(pgrep -x WindowServer); TK=$(pgrep -x Ticker)
RP=$(pgrep -x replayd || true)
echo "# capture fps=$FPS size=$SIZE, Ticker: 20 windows redrawing at ${TFPS}fps" | tee -a $OUT
sample "baseline(no capture)" $WS $TK ${RP:+$RP}

for N in 5 10 20; do
  L=$PWD/out/thumbs-n$N-fps$FPS.log; rm -f $L
  open -n build/OneWindowSpike.app --args --mode thumbs --ticker --n $N --fps $FPS --size $SIZE --dur 30 --log $L
  sleep 8
  SP=$(pgrep -x OneWindowSpike); RP=$(pgrep -x replayd || true)
  sample "capture n=$N" $WS $TK $SP ${RP:+$RP}
  sleep 12; grep -E "t=30s|self:|started" $L | cut -c16- | tee -a $OUT
  pkill -x OneWindowSpike; sleep 2
done
pkill -x Ticker
echo "written $OUT"
