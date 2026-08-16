#!/usr/bin/env bash
# dsh-service — stop the dsh web launchd agent.
#
# Unloads the launchd job with bootout, which terminates the process and
# stops launchd from auto-restarting it. The plist file is kept on disk,
# so ./start.sh can load and run the service again.
#
# Use ./uninstall.sh instead to also remove the plist (and with --purge, the
# logs and ~/.dsh).
#
# Why bootout and not `launchctl kill`: the plist's KeepAlive restarts on a
# non-zero exit. A plain SIGTERM may exit non-zero and get re-launched, so
# unloading the job is the reliable way to stop.
#
# Usage: ./stop.sh [--label LABEL]
#        ./stop.sh --label ai.deepseek.harness.web

set -euo pipefail

label="ai.deepseek.harness.web"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --label) label="$2"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 64 ;;
  esac
done

uid_num="$(id -u)"
target="gui/$uid_num/$label"

if launchctl print "$target" >/dev/null 2>&1; then
  # bootout sends SIGTERM and waits; if the process ignores it, launchd
  # escalates to SIGKILL. Either way the job is unloaded.
  launchctl bootout "$target"
  echo "stopped $label (unloaded; plist kept)"
else
  echo "$label is not loaded (already stopped)"
fi

echo "restart with: ./start.sh"
