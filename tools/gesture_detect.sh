#!/bin/bash
# gesture_detect.sh — start/stop/scan runtime detectors for ANY app run on an iOS Simulator
# (gesture stress, profiling, parity checks, runtime-issue hunts, manual review). Run it whenever
# you drive the app: it catches crashes, UIKit transition warnings and every TCA/SwiftUI runtime
# issue (Xcode "purple warning").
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
  "[com.apple.runtime-issues:"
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
    # runtime issues (purple warnings): group by category and show the TCA Action path when there is one
    if grep -q -F "[com.apple.runtime-issues:" "$src" 2>/dev/null; then
      echo "RUNTIME ISSUES (TCA / SwiftUI purple warnings):"
      awk '/\[com\.apple\.runtime-issues:/ { match($0, /runtime-issues:[^\]]*/); cat=substr($0, RSTART+15, RLENGTH-15); msg=$0; sub(/.*\] /, "", msg); getline nxt; getline nxt2; getline act; gsub(/^[ \t]+/, "", act); if (cat != "ComposableArchitecture" || act !~ /Action/) act = "-"; key=cat " | " substr(msg,1,140) " | " act; c[key]++ } END { for (k in c) printf "    x%d  %s\n", c[k], k }' "$src" | sed 's/  Action: */ Action: /' | sort -r
    fi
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
