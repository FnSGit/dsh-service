#!/usr/bin/env bash
# dsh-service — show dsh web agent state, reachability, and recent log lines.
#
# Usage: ./status.sh [--label LABEL] [--port N] [--host H] [--lines N]

set -euo pipefail

label="ai.deepseek.harness.web"
port="3080"
host="127.0.0.1"
lines="20"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --label) label="$2"; shift 2 ;;
    --port)  port="$2";  shift 2 ;;
    --host)  host="$2";  shift 2 ;;
    --lines) lines="$2"; shift 2 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 64 ;;
  esac
done

uid_num="$(id -u)"

echo "── launchd ──"
launchctl print "gui/$uid_num/$label" 2>&1 | grep -E "state = |pid = |last exit code|path = " | head -8 || true

echo
echo "── http ──"
code="$(curl -s -o /dev/null -w "%{http_code}" --max-time 3 "http://$host:$port/" 2>/dev/null || echo "unreachable")"
echo "http://$host:$port/ → $code"

echo
echo "── recent logs (last $lines) ──"
log_dir="$HOME/Library/Logs/dsh-web"
for f in out.log err.log; do
  p="$log_dir/$f"
  if [[ -f "$p" ]]; then
    echo "[$f]"
    tail -n "$lines" "$p"
  fi
done
