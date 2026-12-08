#!/usr/bin/env bash
# Proactively kills known-safe build daemons (gradle, kotlin, flutter_tester)
# before systemd-oomd is forced to kill something disruptive (e.g. quickshell)
# when combined RAM+swap usage crosses a warning threshold.
# Triggered every 2min by mem-guard.timer. Logs to ~/.cache/mem-guard.log.
set -euo pipefail

WARN_PCT=75   # % of (mem+swap) used before we act — below systemd-oomd's own 90% kill line
LOG="$HOME/.cache/mem-guard.log"

read -r mem_total mem_used swap_total swap_used < <(
  free -b | awk '/^Mem:/{mt=$2; mu=$3} /^Swap:/{st=$2; su=$3} END{print mt, mu, st, su}'
)

total=$((mem_total + swap_total))
used=$((mem_used + swap_used))
[ "$total" -gt 0 ] || exit 0
pct=$((used * 100 / total))

[ "$pct" -lt "$WARN_PCT" ] && exit 0

# Known-safe-to-kill: build/test daemons that always restart cleanly, no work lost.
killed=()
for pattern in 'GradleDaemon' 'KotlinCompileDaemon' 'flutter_tester'; do
  pids=$(pgrep -f "$pattern" || true)
  if [ -n "$pids" ]; then
    # shellcheck disable=SC2086
    kill -TERM $pids 2>/dev/null || true
    killed+=("$pattern")
  fi
done

if [ "${#killed[@]}" -gt 0 ]; then
  msg="Memory+swap at ${pct}% — killed: ${killed[*]}"
  echo "$(date -Is) $msg" >> "$LOG"
  command -v notify-send >/dev/null && notify-send -u critical "Memory tinggi (${pct}%)" "Mematikan build daemon: ${killed[*]}"
else
  echo "$(date -Is) Memory+swap at ${pct}% but no known-safe daemon running to kill" >> "$LOG"
  command -v notify-send >/dev/null && notify-send -u critical "Memory tinggi (${pct}%)" "Tidak ada build daemon aman untuk dimatikan — cek manual"
fi
