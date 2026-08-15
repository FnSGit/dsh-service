#!/usr/bin/env bash
# dsh-service — tail the dsh web agent's stdout and stderr.
#
# Usage: ./logs.sh [--out|--err|--all] [--lines N]

set -euo pipefail

which="all"
lines="0"   # 0 → -F (follow) without a head; N → tail -n N then exit
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)   which="out";  shift 1 ;;
    --err)   which="err";  shift 1 ;;
    --all)   which="all";  shift 1 ;;
    --lines) lines="$2";   shift 2 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 64 ;;
  esac
done

log_dir="$HOME/Library/Logs/dsh-web"
mkdir -p "$log_dir"   # so tail on a missing file fails cleanly, not ENOENT dir

if [[ "$lines" != "0" ]]; then
  flag=(-n "$lines")
else
  flag=(-F)
fi

case "$which" in
  out) exec tail "${flag[@]}" "$log_dir/out.log" ;;
  err) exec tail "${flag[@]}" "$log_dir/err.log" ;;
  all) exec tail "${flag[@]}" "$log_dir/out.log" "$log_dir/err.log" ;;
esac
