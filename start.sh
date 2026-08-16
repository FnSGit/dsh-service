#!/usr/bin/env bash
# dsh-service — start the dsh web launchd agent.
#
# Loads the plist with launchctl if it isn't loaded yet, then kicks the
# service so the process is running. Idempotent: safe to re-run.
#
# The plist must already exist (run ./install.sh first); this script never
# creates or rewrites it.
#
# Usage: ./start.sh [--label LABEL]
#        ./start.sh --label ai.deepseek.harness.web

set -euo pipefail

label="ai.deepseek.harness.web"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --label) label="$2"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 64 ;;
  esac
done

uid_num="$(id -u)"
domain="gui/$uid_num"
target="$domain/$label"
plist="$HOME/Library/LaunchAgents/$label.plist"

if [[ ! -f "$plist" ]]; then
  echo "fatal: plist not found at $plist" >&2
  echo "       run ./install.sh first (this script only loads an existing plist)." >&2
  exit 1
fi

# Already loaded → make sure it's enabled and kick the process. kickstart is a
# no-op when the process is already running, so this is safe.
if launchctl print "$target" >/dev/null 2>&1; then
  launchctl enable "$target" 2>/dev/null || true
  launchctl kickstart "$target" 2>/dev/null || true
  echo "started $label (already loaded; kicked)"
# Not loaded → load from the plist. bootstrap starts it via RunAtLoad.
else
  launchctl enable "$target" 2>/dev/null || true
  launchctl bootstrap "$domain" "$plist"
  echo "started $label (loaded from $plist)"
fi

echo "verify: ./status.sh   (or) launchctl print $target"
