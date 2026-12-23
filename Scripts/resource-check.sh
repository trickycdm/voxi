#!/bin/zsh
# Fails when an idle Voxi uses more than its budget. Dictate once, wait about
# five minutes without touching Voxi, then run this. It only observes.
#
# The first dictation matters: a hidden animation once used ~9% CPU all day,
# but only after the pill had been shown.
set -euo pipefail

MAX_CPU_PERCENT=0.5
# Excludes the speech model (~440 MB), which macOS counts as reclaimable while
# idle and as Voxi's own for a while after each dictation.
MAX_FOOTPRINT_MB=300
SECONDS_TO_WATCH=60

pid=$(pgrep -x Voxi | head -1) || { echo "Voxi is not running"; exit 2; }

cpu_seconds() { ps -o time= -p "$pid" | awk -F: '{ s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; print s }'; }

echo "watching Voxi (pid $pid) for ${SECONDS_TO_WATCH}s; leave it alone"
before=$(cpu_seconds)
sleep "$SECONDS_TO_WATCH"
after=$(cpu_seconds)

cpu=$(awk -v a="$before" -v b="$after" -v t="$SECONDS_TO_WATCH" 'BEGIN { printf "%.2f", (b - a) * 100 / t }')
footprint=$(footprint -p "$pid" | awk '/Footprint:/ { for (i = 1; i <= NF; i++) if ($i == "Footprint:") { v = $(i + 1); u = $(i + 2) } } END { if (u == "GB") v *= 1024; if (u == "KB") v /= 1024; printf "%d", v }')

failed=0
report() { # report <name> <value> <limit> <unit>
  if awk -v v="$2" -v m="$3" 'BEGIN { exit !(v <= m) }'; then
    echo "ok:   $1 $2$4 (limit $3$4)"
  else
    echo "FAIL: $1 $2$4 (limit $3$4)"
    failed=1
  fi
}
report "idle CPU" "$cpu" "$MAX_CPU_PERCENT" "%"
report "memory footprint" "$footprint" "$MAX_FOOTPRINT_MB" " MB"
exit $failed
