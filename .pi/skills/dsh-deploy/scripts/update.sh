#!/usr/bin/env bash
# dsh-deploy — 更新并（重新）部署 DeepSeek Harness web 服务（source 模式）。
#
# 流程：git pull → pnpm install + build:lib:host + build:web → 部署/重启 → HTTP 探活
#
# 智能模式判断：
#   - 若当前 plist 已指向源码 apps/cli/lib/bin.js（source 模式）→ 仅 kickstart -k 热重启
#   - 否则（npm 模式或未部署）→ 调用 install.sh --mode source 切换
#   端口 / host / DSH_HOME / API key / base_url 自动从现有 plist 继承。
#
# 用法：
#   ./update.sh                                 # 用默认源码路径 ~/IDE/ai-agent/deepseek-harness
#   ./update.sh --repo-root /path/to/deepseek-harness
#   DSH_REPO_ROOT=/path ./update.sh
#
# 选项：
#   --repo-root DIR   deepseek-harness 源码 checkout（默认 $DSH_REPO_ROOT 或 ~/IDE/ai-agent/deepseek-harness）
#   --label LABEL     launchd label（默认 ai.deepseek.harness.web）
#   -h, --help        显示帮助

set -euo pipefail

REPO_ROOT="${DSH_REPO_ROOT:-$HOME/IDE/ai-agent/deepseek-harness}"
LABEL="ai.deepseek.harness.web"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

usage() { sed -n '2,20p' "$0" 2>/dev/null || true; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-root) REPO_ROOT="$2"; shift 2 ;;
    --label)    LABEL="$2"; PLIST="$HOME/Library/LaunchAgents/$2.plist"; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; usage >&2; exit 64 ;;
  esac
done

# --- 定位同项目的 install.sh（skill 目录 = .pi/skills/dsh-deploy/scripts）---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DSH_SERVICE_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
INSTALL_SH="$DSH_SERVICE_ROOT/install.sh"

# --- 前置检查 ---
require() { command -v "$1" >/dev/null 2>&1 || { echo "fatal: '$1' 未找到。$2" >&2; exit 127; }; }
require node    "安装 Node ^22.19 或 >=24（nvm）。"
require pnpm    "安装 pnpm（corepack / npm i -g pnpm）。"
require git     "git 应随 Xcode CLT 提供。"
require python3 "macOS 自带。"
require curl    "macOS 自带。"
[[ -d "$REPO_ROOT/.git" ]] || { echo "fatal: $REPO_ROOT 不是 git 仓库。" >&2; exit 1; }
[[ -x "$INSTALL_SH" ]]     || { echo "fatal: 找不到 install.sh: $INSTALL_SH" >&2; exit 1; }

# --- 从现有 plist 继承参数（若存在）---
# 注意：用独立 _inherit_plist.py 而非内联 heredoc —— bash 3.2 对
# `eval "$(... <<'PY'...PY)"` 直接嵌套解析有 bug，拆文件规避。
INH_API_KEY=""; INH_BASE_URL=""; INH_DSH_HOME=""; INH_PORT="3080"; INH_HOST="127.0.0.1"; IS_SOURCE=0
if [[ -f "$PLIST" ]]; then
  eval "$(python3 "$SCRIPT_DIR/_inherit_plist.py" "$PLIST" "$REPO_ROOT")"
fi

echo "==> 源码:   $REPO_ROOT"
echo "==> 服务:   $LABEL  (当前: $([ "$IS_SOURCE" = 1 ] && echo source || echo npm/未部署))"
echo "==> 监听:   http://$INH_HOST:$INH_PORT"

# --- [1/4] 拉取最新代码 ---
echo "=== [1/4] git pull ==="
git -C "$REPO_ROOT" pull --ff-only

# --- [2/4] 安装依赖 ---
echo "=== [2/4] pnpm install ==="
( cd "$REPO_ROOT" && pnpm install --frozen-lockfile )

# --- [3/4] 构建（输出落日志，失败才回显尾部）---
echo "=== [3/4] build:lib:host + build:web ==="
BUILD_LOG="$(mktemp -t dsh-deploy-build.XXXXXX)"
if ( cd "$REPO_ROOT" && pnpm run build:lib:host && pnpm run build:web ) > "$BUILD_LOG" 2>&1; then
  echo "    build 完成（日志: ${BUILD_LOG}）"
else
  echo "❌ build 失败，日志尾部:" >&2
  tail -40 "$BUILD_LOG" >&2 || true
  exit 1
fi

# 校验关键产物
[[ -f "$REPO_ROOT/apps/cli/lib/bin.js" ]]     || { echo "fatal: build 后 apps/cli/lib/bin.js 不存在" >&2; exit 1; }
[[ -f "$REPO_ROOT/apps/web/dist/index.html" ]] || { echo "fatal: build 后 apps/web/dist/index.html 不存在" >&2; exit 1; }

# --- [4/4] 部署 / 重启 ---
echo "=== [4/4] 部署 ==="
UID_NUM="$(id -u)"
if [[ "$IS_SOURCE" == "1" ]]; then
  echo "    已是 source 模式 → kickstart -k 热重启"
  launchctl kickstart -k "gui/$UID_NUM/$LABEL"
else
  echo "    非 source 模式 → install.sh --mode source 切换"
  export DEEPSEEK_API_KEY="$INH_API_KEY"
  export DEEPSEEK_BASE_URL="$INH_BASE_URL"
  # shellcheck disable=SC2086
  "$INSTALL_SH" --mode source --repo-root "$REPO_ROOT" \
    --port "$INH_PORT" --host "$INH_HOST" --label "$LABEL" \
    ${INH_DSH_HOME:+--dsh-home "$INH_DSH_HOME"}
fi

# --- 等待 + HTTP 探活验证 ---
echo "=== 验证 ==="
code="000"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  sleep 1
  code="$(curl -s -o /dev/null -w "%{http_code}" "http://$INH_HOST:$INH_PORT/" 2>/dev/null || echo 000)"
  [[ "$code" == "200" ]] && break
done

if [[ "$code" == "200" ]]; then
  echo "✅ 部署成功 → http://$INH_HOST:$INH_PORT"
  echo "    状态: launchctl print gui/$UID_NUM/$LABEL"
  echo "    日志: tail -F ~/Library/Logs/dsh-web/{out,err}.log"
else
  echo "❌ 启动失败（HTTP ${code}）。日志尾部:" >&2
  tail -20 "$HOME/Library/Logs/dsh-web/err.log" 2>/dev/null >&2 || true
  exit 1
fi
