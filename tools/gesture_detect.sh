#!/bin/bash
# gesture_detect.sh — start/stop/scan runtime detectors for gesture-stress runs on an iOS Simulator app.
#
#   gesture_detect.sh start <udid> <process-name> <outdir>   # begin log capture (background)
#   gesture_detect.sh mark  <outdir> <label>                 # write a scenario marker into the log
#   gesture_detect.sh stop  <outdir>                         # stop capture
#   gesture_detect.sh scan  <outdir> [since-marker]          # grep warnings + new crash reports; exit 1 if any hit
#
# Process name = the executable name (e.g. "My App"), not the bundle id.
set -u
cmd=${1:-}; shift || true

PATTERNS=(
  "which is already presenting"
  "whose view is not in the window hierarchy"
  "Pushing the same view controller instance more than once"
  "Unbalanced calls to begin/end appearance transitions"
  "nested push animation can result in corrupted navigation bar"
  "Finishing up a navigation transition in an unexpected state"
  "Can't add self as subview"
  "Publishing changes from within view updates"
  "Modifying state during view update"
  "tried to update multiple times per frame"
  "received a presentation action when destination state was absent"
  "was sent to a store after"
  "An \"ifLet\" at"
  "An effect completed after"
  "Main Thread Checker"
  "UIViewAlertForUnsatisfiableConstraints"
  "Terminating app due to uncaught exception"
  "NSInvalidArgumentException"
  "EXC_BAD_ACCESS"
)

case "$cmd" in
  start)
    udid=$1; proc=$2; out=$3; mkdir -p "$out"
    date +%s > "$out/start.epoch"; echo "$proc" > "$out/proc"
    : > "$out/run.log"
    xcrun simctl spawn "$udid" log stream --level debug --style compact \
      --predicate "process == \"$proc\"" >> "$out/run.log" 2>&1 &
    echo $! > "$out/logstream.pid"
    echo "capturing -> $out/run.log (pid $(cat "$out/logstream.pid"))"
    ;;
  mark)
    out=$1; label=$2
    echo "=== MARK $(date +%H:%M:%S) $label ===" >> "$out/run.log"
    ;;
  stop)
    out=$1
    [ -f "$out/logstream.pid" ] && kill "$(cat "$out/logstream.pid")" 2>/dev/null && rm -f "$out/logstream.pid"
    echo stopped
    ;;
  scan)
    out=$1; since=${2:-}
    src="$out/run.log"
    if [ -n "$since" ]; then
      src="$out/.since.log"; awk -v m="=== MARK .* $since ===" 'f||$0~m{f=1;print}' "$out/run.log" > "$src"
    fi
    hits=0
    for p in "${PATTERNS[@]}"; do
      n=$(grep -c -F -- "$p" "$src" 2>/dev/null); n=${n:-0}
      if [ "$n" -gt 0 ]; then hits=$((hits+n)); echo "HIT x$n: $p"; grep -F -- "$p" "$src" | head -2 | cut -c1-240 | sed 's/^/    /'; fi
    done
    start=$(cat "$out/start.epoch" 2>/dev/null || echo 0); proc=$(cat "$out/proc" 2>/dev/null || echo "")
    for f in ~/Library/Logs/DiagnosticReports/*.ips; do
      [ -e "$f" ] || continue
      [ "$(stat -f %m "$f")" -ge "$start" ] && grep -q -F -- "$proc" "$f" 2>/dev/null && { echo "CRASH REPORT: $f"; hits=$((hits+1)); }
    done
    echo "detector hits: $hits"
    [ "$hits" -eq 0 ]
    ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac
