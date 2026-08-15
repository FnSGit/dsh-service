#!/usr/bin/env bash
# dsh-service — remove the dsh web launchd agent.
#
# Usage: ./uninstall.sh [--label LABEL] [--purge]
#
# --purge  also delete the log directory (~/Library/Logs/dsh-web) and DSH_HOME
#          session data. Without it, only the launchd registration is removed.

set -euo pipefail

label="ai.deepseek.harness.web"
purge="0"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --label) label="$2"; shift 2 ;;
    --purge) purge="1"; shift 1 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 64 ;;
  esac
done

uid_num="$(id -u)"
dest="$HOME/Library/LaunchAgents/$label.plist"

launchctl bootout "gui/$uid_num/$label" 2>/dev/null || true
launchctl disable "gui/$uid_num/$label" 2>/dev/null || true

if [[ -f "$dest" ]]; then
  rm -f "$dest"
  echo "removed $dest"
else
  echo "no plist at $dest (already gone)"
fi

if [[ "$purge" == "1" ]]; then
  log_dir="$HOME/Library/Logs/dsh-web"
  rm -rf "$log_dir" && echo "removed $log_dir"
  # DSH_HOME holds session data; only delete the default location to avoid
  # nuking a custom path the user pointed --dsh-home at.
  default_dsh_home="$HOME/.dsh"
  if [[ -d "$default_dsh_home" ]]; then
    rm -rf "$default_dsh_home" && echo "removed $default_dsh_home"
  fi
fi

echo "uninstalled $label"
