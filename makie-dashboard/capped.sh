#!/bin/bash
# capped.sh LOG SECONDS julia-args... : one Julia run (--project=env, --heap-size-hint=6G) under /usr/bin/time -v,
# killed past 12 GiB RSS or SECONDS. Exits with Julia's exit status; a watchdog kill is a failure (status 124).
# The peak RSS (/usr/bin/time -v, and the watchdog's own) is appended to LOG.
# JULIA (default: julia, e.g. juliaup's 1.13), JULIA_ARGS (its arguments on one line, split on spaces and tabs,
# e.g. +1.13 for juliaup's channel; a newline in it is an error) and JULIA_DEPOT_PATH (default: depot/ in front of the default depots) are taken from the
# environment when set.
set -u
log=$1; secs=$2; shift 2
D=$(cd "$(dirname "$0")" && pwd)
export JULIA_DEPOT_PATH="${JULIA_DEPOT_PATH:-$D/depot:}"
case ${JULIA_ARGS:-} in
  *$'\n'*) echo "capped.sh: JULIA_ARGS contains a newline; put its arguments on one line, separated by spaces" >&2; exit 1 ;;
esac
read -r -a jargs <<< "${JULIA_ARGS:-}"
# the julia binary itself, not juliaup's launcher: the watchdog reads the RSS of /usr/bin/time's child
jl=$("${JULIA:-julia}" "${jargs[@]}" --startup-file=no -e 'print(joinpath(Sys.BINDIR, Base.julia_exename()))') \
  || { echo "capped.sh: can't run ${JULIA:-julia} ${JULIA_ARGS:-}" >&2; exit 1; }
# a leading +channel is for juliaup's launcher only; the other arguments go to the binary
case ${jargs[0]:-} in +*) jargs=("${jargs[@]:1}") ;; esac
limit=12582912   # KB
/usr/bin/time -v "$jl" "${jargs[@]}" --startup-file=no --heap-size-hint=6G --project="$D/env" "$@" > "$log" 2>&1 &
tp=$!
start=$SECONDS; peak=0; killed=""
while kill -0 $tp 2>/dev/null; do
  sleep 3
  jp=$(pgrep -P $tp | head -1)
  [ -n "$jp" ] || continue
  rss=$(awk '/VmRSS/{print $2}' /proc/$jp/status 2>/dev/null); rss=${rss:-0}
  [ "$rss" -gt "$peak" ] && peak=$rss
  if [ -z "$killed" ]; then
    if [ "$rss" -gt "$limit" ]; then killed="RSS $rss KB > 12 GiB"; fi
    if [ $((SECONDS - start)) -gt "$secs" ]; then killed="over $secs s"; fi
    if [ -n "$killed" ]; then
      kill "$jp" 2>/dev/null
      ( sleep 15; kill -9 "$jp" 2>/dev/null ) &
    fi
  fi
done
wait $tp; rc=$?
# (after the run: /usr/bin/time writes the log through its own file offset)
if [ -n "$killed" ]; then echo "KILLED: $killed" >> "$log"; rc=124; fi
echo "watchdog peak RSS ${peak} KB; exit status $rc" >> "$log"
grep -E 'Maximum resident|KILLED|watchdog|Elapsed' "$log" || true
exit $rc
