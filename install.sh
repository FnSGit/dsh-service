#!/usr/bin/env bash
# dsh-service — install the DeepSeek Harness web UI as a macOS launchd user agent.
#
# One-shot (curl | bash):
#   curl -fsSL https://raw.githubusercontent.com/FnSGit/dsh-service/main/install.sh | bash
#
# From a clone:
#   ./install.sh [--mode npm|source] [--repo-root DIR] [--port N] [--host H]
#                [--dsh-home DIR] [--label LABEL] [--no-install-dsh]
#
# Modes:
#   npm     Use the globally-installed @deepseek-ai/dsh. Auto-install it via
#           `npm i -g @deepseek-ai/dsh` when `dsh` is not on PATH (unless
#           --no-install-dsh). Default.
#   source  Use a built source checkout. --repo-root must point at a
#           deepseek-harness checkout with apps/cli/lib/bin.js already built
#           (run `pnpm run build:lib:host` there first).
#
# DEEPSEEK_API_KEY and DEEPSEEK_BASE_URL are read from the calling shell's
# environment and inlined into the deployed plist (mode 600, owner-only).
# Re-run this script after rotating the key.

set -euo pipefail

mode="npm"
repo_root=""
port="3080"
host="127.0.0.1"
dsh_home="$HOME/.dsh"
label="ai.deepseek.harness.web"
auto_install_dsh="1"

usage() { sed -n '2,28p' "$0" 2>/dev/null || true; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)          mode="$2";          shift 2 ;;
    --repo-root)     repo_root="$2";     shift 2 ;;
    --port)          port="$2";          shift 2 ;;
    --host)          host="$2";          shift 2 ;;
    --dsh-home)      dsh_home="$2";      shift 2 ;;
    --label)         label="$2";         shift 2 ;;
    --no-install-dsh) auto_install_dsh="0"; shift 1 ;;
    -h|--help)       usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; usage >&2; exit 64 ;;
  esac
done

if [[ "$mode" != "npm" && "$mode" != "source" ]]; then
  echo "fatal: --mode must be 'npm' or 'source' (got '$mode')" >&2
  exit 64
fi

# --- prerequisites: node + npm ---------------------------------------------
require() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "fatal: '$1' not found on PATH. $2" >&2
    exit 127
  }
}
require node "Install Node.js ^22.19 or >=24 (e.g. via nvm)."
require npm  "npm ships with Node; ensure it is on PATH."

# --- resolve the dsh program path ------------------------------------------
case "$mode" in
  npm)
    dsh_bin="$(command -v dsh 2>/dev/null || true)"
    if [[ -z "$dsh_bin" ]]; then
      if [[ "$auto_install_dsh" != "1" ]]; then
        echo "fatal: 'dsh' not on PATH and --no-install-dsh was set." >&2
        echo "       Run: npm i -g @deepseek-ai/dsh" >&2
        exit 127
      fi
      echo "dsh not found; installing @deepseek-ai/dsh globally..." >&2
      npm install -g @deepseek-ai/dsh
      dsh_bin="$(command -v dsh 2>/dev/null || true)"
      if [[ -z "$dsh_bin" ]]; then
        # npm global bin may not be on this shell's PATH yet.
        npm_prefix="$(npm prefix -g 2>/dev/null || true)"
        if [[ -n "$npm_prefix" && -x "$npm_prefix/bin/dsh" ]]; then
          dsh_bin="$npm_prefix/bin/dsh"
        else
          echo "fatal: installed @deepseek-ai/dsh but cannot locate the 'dsh' binary." >&2
          exit 127
        fi
      fi
    fi
    dsh_bin="$(readlink -f "$dsh_bin" 2>/dev/null || echo "$dsh_bin")"
    # update.sh 会把构建产物装成 <dir>/dsh 的 sh 启动器放到 PATH 前面。npm 模式要求
    # dsh 是 node 入口（ProgramArguments 会用 node 执行它），拿 sh 脚本当 JS 跑会静默
    # 起不来，所以这里明确拒绝并指向 source 模式。
    if head -1 "$dsh_bin" 2>/dev/null | grep -q '^#!/bin/sh' \
      && grep -q 'source-mode dsh launcher' "$dsh_bin" 2>/dev/null; then
      echo "fatal: 'dsh' on PATH is the source-mode launcher from update.sh ($dsh_bin)." >&2
      echo "       npm mode needs the npm package entry. Either use --mode source," >&2
      echo "       or run npm mode from a shell whose PATH does not include that launcher." >&2
      exit 64
    fi
    working_dir="$HOME"
    echo "mode: npm (dsh = $dsh_bin)"
    ;;
  source)
    if [[ -z "$repo_root" ]]; then
      echo "fatal: --mode source requires --repo-root <deepseek-harness checkout>" >&2
      exit 64
    fi
    repo_root="$(cd "$repo_root" && pwd)"
    dsh_bin="$repo_root/apps/cli/lib/bin.js"
    if [[ ! -f "$dsh_bin" ]]; then
      echo "fatal: $dsh_bin not found." >&2
      echo "       In $repo_root run: pnpm install && pnpm run build:lib:host" >&2
      exit 1
    fi
    working_dir="$repo_root"
    echo "mode: source (dsh = $dsh_bin, cwd = $repo_root)"
    ;;
esac

# Resolve node's absolute path for the plist. Using the real node (not
# /usr/bin/env) avoids launchd resolving 'node' against its own minimal PATH.
node_bin="$(command -v node)"
node_bin="$(readlink -f "$node_bin" 2>/dev/null || echo "$node_bin")"

# Inherit the caller's PATH so spawned shells find pnpm/git/etc.; fall back to
# a sensible default if unset.
shell_path="${PATH:-/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin}"
log_dir="$HOME/Library/Logs/dsh-web"
api_key="${DEEPSEEK_API_KEY:-}"
base_url="${DEEPSEEK_BASE_URL:-https://api.deepseek.com}"

mkdir -p "$log_dir" "$dsh_home"

if [[ -z "$api_key" ]]; then
  echo "warning: DEEPSEEK_API_KEY is empty; the web UI will fail on first chat" >&2
fi

# --- generate the plist (self-contained: no external template file) -------
# The plist is emitted inline so `curl | bash` works with no other files.
# Keep this block and the README sample in sync.
tmp="$(mktemp -t dsh-web.plist.XXXXXX)"
trap 'rm -f "$tmp"' EXIT
cat > "$tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>

    <key>ProgramArguments</key>
    <array>
        <string>$node_bin</string>
        <string>$dsh_bin</string>
        <string>web</string>
        <string>--host</string>
        <string>$host</string>
        <string>--port</string>
        <string>$port</string>
    </array>

    <key>WorkingDirectory</key>
    <string>$working_dir</string>

    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>$shell_path</string>
        <key>DSH_HOME</key>
        <string>$dsh_home</string>
        <key>NODE_ENV</key>
        <string>production</string>
        <key>DEEPSEEK_API_KEY</key>
        <string>$api_key</string>
        <key>DEEPSEEK_BASE_URL</key>
        <string>$base_url</string>
    </dict>

    <key>StandardOutPath</key>
    <string>$log_dir/out.log</string>
    <key>StandardErrorPath</key>
    <string>$log_dir/err.log</string>

    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
        <key>Crashed</key>
        <true/>
    </dict>

    <key>RunAtLoad</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
PLIST

dest="$HOME/Library/LaunchAgents/$label.plist"
mkdir -p "$(dirname "$dest")"
mv "$tmp" "$dest"
chmod 600 "$dest"
trap - EXIT

# --- register with launchd ------------------------------------------------
# Two launchd residues can block bootstrap with error 5, and set -e aborts
# before any later cleanup could run, so handle both first:
#   - a lingering `disabled` record from a prior uninstall/bootout: enable
#     clears it (harmless if none exists).
#   - booting out a *running* instance leaves the label occupied briefly;
#     the sleep lets launchd finish removing it before re-registration.
uid_num="$(id -u)"
launchctl bootout "gui/$uid_num/$label" 2>/dev/null || true
launchctl enable "gui/$uid_num/$label" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$uid_num" "$dest"
launchctl kickstart "gui/$uid_num/$label" 2>/dev/null || true

cat <<EOF
installed $dest
  mode:  $mode
  dsh:   $dsh_bin
  url:   http://$host:$port
  logs:  $log_dir
  status: launchctl print gui/$uid_num/$label
EOF
