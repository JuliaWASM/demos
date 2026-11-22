#!/bin/bash
# capped.sh LOG SECONDS julia-args... : one Julia run with --heap-size-hint=6G, killed past 12 GiB RSS or SECONDS;
# the peak RSS (/usr/bin/time -v) is appended to LOG.
log=$1; secs=$2; shift 2
D=$(cd "$(dirname "$0")/.." && pwd)
JULIA_DEPOT_PATH="$D/depot:$HOME/.julia:" /usr/bin/time -v julia --heap-size-hint=6G --project="$D/env" "$@" > "$log" 2>&1 &
tp=$!
start=$SECONDS; peak=0
while kill -0 $tp 2>/dev/null; do
  sleep 3
  jp=$(pgrep -P $tp julia | head -1)
  [ -n "$jp" ] || continue
  rss=$(awk '/VmRSS/{print $2}' /proc/$jp/status 2>/dev/null); rss=${rss:-0}
  [ "$rss" -gt "$peak" ] && peak=$rss
  if [ "$rss" -gt 12582912 ]; then echo "KILLED: RSS $rss KB > 12 GiB" >> "$log"; kill $jp; fi
  if [ $((SECONDS - start)) -gt "$secs" ]; then echo "KILLED: over $secs s" >> "$log"; kill $jp; fi
done
wait $tp
echo "watchdog peak RSS ${peak} KB" >> "$log"
grep -E 'Maximum resident|KILLED|watchdog|Elapsed' "$log"
