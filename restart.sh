#!/usr/bin/env bash
# dsh-service — restart the dsh web launchd agent.
#
# If the job is loaded, hot-restarts it in place with `kickstart -k`
# (kill the running instance, then launchd re-execs it). If it isn't
# loaded, loads it from the plist (equivalent to ./start.sh).
#
# Use this after swapping the binary / rebuilding in source mode so the
# new code is picked up.
#
# Usage: ./restart.sh [--label LABEL]
#        ./restart.sh --label ai.deepseek.harness.web

set -euo pipefail

label="ai.deepseek.harness.web"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --label) label="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 64 ;;
  esac
done

uid_num="$(id -u)"
domain="gui/$uid_num"
target="$domain/$label"
plist="$HOME/Library/LaunchAgents/$label.plist"

if [[ ! -f "$plist" ]]; then
  echo "fatal: plist not found at $plist" >&2
  echo "       run ./install.sh first." >&2
  exit 1
fi

# Loaded → kill and restart in place.
if launchctl print "$target" >/dev/null 2>&1; then
  launchctl kickstart -k "$target"
  echo "restarted $label (hot restart via kickstart -k)"
# Not loaded → load fresh (a plain kickstart would fail on an unloaded job).
else
  launchctl enable "$target" 2>/dev/null || true
  launchctl bootstrap "$domain" "$plist"
  echo "started $label (was not loaded; loaded from $plist)"
fi

echo "verify: ./status.sh"
