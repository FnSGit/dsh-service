#!/usr/bin/env bash
# dsh-deploy — 更新并（重新）部署 DeepSeek Harness web 服务（source 模式）。
#
# 流程：git pull → pnpm install → native + build:lib(host+client) + build:web
#       → 安装 dsh 命令到 PATH → 部署/重启 → HTTP 探活
#
# 智能模式判断：
#   - plist 已指向源码 apps/cli/lib/bin.js（source 模式）且 label 已加载 → kickstart -k 热重启
#   - 否则（npm 模式 / 未部署 / label 未加载）→ 调用 install.sh --mode source 重新注册
#   端口 / host / DSH_HOME / API key / base_url 自动从现有 plist 继承（活动 plist 缺失时
#   回落到同目录的 <label>.plist.disabled）。
#
# 部署前闸门（[1/5] 之前）：
#   1. 当前分支必须是 DSH_DEPLOY_BRANCH（默认 blunt/release）——`git pull` 拉的是当前
#      分支的 upstream，在错误分支上部署会静默部署上游代码。
#   2. 工作区必须干净——build:lib:host 从工作树 .ts 编译，未提交改动会编进产物。
#   3. pull 后本地 HEAD 必须等于 origin/$DEPLOY_BRANCH——--ff-only 在"本地领先"
#      时静默不动，忘了 push 的集成分支会在这里暴露。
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
#
# 环境变量：
#   DSH_REPO_ROOT     同 --repo-root
#   DSH_DEPLOY_BRANCH 部署分支，默认 blunt/release
#   DSH_CLI_BIN_DIR   dsh 命令安装目录，默认 ~/bin（PATH 中先于 nvm，覆盖 npm 版 dsh）
#   DSH_SKIP_CLI=1    跳过 dsh 命令安装

set -euo pipefail

REPO_ROOT="${DSH_REPO_ROOT:-$HOME/IDE/ai-agent/deepseek-harness}"
LABEL="ai.deepseek.harness.web"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

usage() { sed -n '2,35p' "$0" 2>/dev/null || true; }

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
# 活动 plist 缺失但存在 `<label>.plist.disabled` 时从后者继承：被手工停用过的
# 部署仍带着端口 / DSH_HOME / API key，不继承会让重新 install 覆盖成空值。
INH_API_KEY=""; INH_BASE_URL=""; INH_DSH_HOME=""; INH_PORT="3080"; INH_HOST="127.0.0.1"; IS_SOURCE=0
INHERIT_FROM=""
if [[ -f "$PLIST" ]]; then
  INHERIT_FROM="$PLIST"
elif [[ -f "$PLIST.disabled" ]]; then
  INHERIT_FROM="$PLIST.disabled"
fi
if [[ -n "$INHERIT_FROM" ]]; then
  eval "$(python3 "$SCRIPT_DIR/_inherit_plist.py" "$INHERIT_FROM" "$REPO_ROOT")"
  echo "==> 继承:   $INHERIT_FROM"
fi

DEPLOY_BRANCH="${DSH_DEPLOY_BRANCH:-blunt/release}"

echo "==> 源码:   $REPO_ROOT"
echo "==> 分支:   $DEPLOY_BRANCH"
echo "==> 服务:   $LABEL  (当前: $([ "$IS_SOURCE" = 1 ] && echo source || echo npm/未部署))"
echo "==> 监听:   http://$INH_HOST:$INH_PORT"

# --- [1/4] 拉取最新代码（分支 / 干净 / SHA 三道闸门）---
echo "=== [1/5] git pull ==="

cur_branch="$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
if [[ "$cur_branch" != "$DEPLOY_BRANCH" ]]; then
  echo "fatal: 部署分支应为 $DEPLOY_BRANCH，当前 $cur_branch。" >&2
  echo "       切换: git -C $REPO_ROOT switch $DEPLOY_BRANCH" >&2
  echo "       覆盖: DSH_DEPLOY_BRANCH=$cur_branch $0 ..." >&2
  exit 1
fi

dirty="$(git -C "$REPO_ROOT" status --porcelain)"
if [[ -n "$dirty" ]]; then
  echo "fatal: 工作区不干净，拒绝构建（未提交改动会编进产物）:" >&2
  printf '%s\n' "$dirty" | head -20 >&2
  exit 1
fi

git -C "$REPO_ROOT" pull --ff-only

local_sha="$(git -C "$REPO_ROOT" rev-parse HEAD)"
remote_sha="$(git -C "$REPO_ROOT" rev-parse --verify "origin/$DEPLOY_BRANCH" 2>/dev/null)" || {
  echo "fatal: 找不到 origin/$DEPLOY_BRANCH；先 git -C $REPO_ROOT fetch origin" >&2
  exit 1
}
if [[ "$local_sha" != "$remote_sha" ]]; then
  echo "fatal: 本地 $local_sha != origin/$DEPLOY_BRANCH $remote_sha（忘 push？）" >&2
  exit 1
fi
echo "    commit: $local_sha"

# --- [2/4] 安装依赖 ---
echo "=== [2/5] pnpm install ==="
( cd "$REPO_ROOT" && pnpm install --frozen-lockfile )

# --- [3/4] 构建（输出落日志，失败才回显尾部）---
# 必须 host + client 两个 face 都重建：apps/web 的 vite 构建读 packages/client/*/lib
# 的客户端产物，只跑 build:lib:host 会让陈旧的 client/lib（例如已不再 import react 的
# client/web）一直留在原地，build:web 因 shell 打包 react 而失败。上游 scripts/build.ts
# 的 web gate 同样依赖 client-bundle。native 产物也一并重建（幂等、亚秒级）。
echo "=== [3/5] build ==="
BUILD_LOG="$(mktemp -t dsh-deploy-build.XXXXXX)"
if ( cd "$REPO_ROOT" \
       && pnpm run build:native-system \
       && pnpm run build:lib \
       && pnpm run build:web ) > "$BUILD_LOG" 2>&1; then
  echo "    build 完成（日志: ${BUILD_LOG}）"
else
  echo "❌ build 失败，日志尾部:" >&2
  tail -40 "$BUILD_LOG" >&2 || true
  exit 1
fi

# 校验关键产物
[[ -f "$REPO_ROOT/apps/cli/lib/bin.js" ]]     || { echo "fatal: build 后 apps/cli/lib/bin.js 不存在" >&2; exit 1; }
[[ -f "$REPO_ROOT/apps/web/dist/index.html" ]] || { echo "fatal: build 后 apps/web/dist/index.html 不存在" >&2; exit 1; }

# --- [4/5] 安装 dsh 命令到 PATH ---
# `dsh` 在 PATH 上常常还是 nvm 里 `npm i -g @deepseek-ai/dsh` 装的旧版（本机实测
# 0.1.0-rc.6，与源码 0.3.0-rc.4 差一个大版本）。把构建产物包成一个固定 node 的
# 启动器写进 $DSH_CLI_BIN_DIR，而不是软链 bin.js：bin.js 走 `#!/usr/bin/env node`，
# 由调用时的 PATH 决定 node 版本；launchd / GUI 进程的 PATH 往往没有 nvm。
# 默认目录 ~/bin 在 .zshrc 里排在 nvm 之前（`export PATH="$HOME/bin:$PATH"`），
# 因此会覆盖同名的 npm 版 dsh。
echo "=== [4/5] install dsh command ==="
if [[ "${DSH_SKIP_CLI:-0}" == "1" ]]; then
  echo "    DSH_SKIP_CLI=1 → 跳过"
else
  CLI_BIN_DIR="${DSH_CLI_BIN_DIR:-$HOME/bin}"
  # node 优先级：部署用的 plist 里那个（launchd 已固定在满足 engines 的版本）→ 当前
  # shell 的 node。当前 shell 常是 nvm 的低版本（本机 v24.22.2 < ^24.22.3），只报警告，
  # 但服务和 CLI 用同一个 node 更可预期。
  CLI_NODE=""
  if [[ -n "$INHERIT_FROM" ]]; then
    cand="$(plutil -extract ProgramArguments.0 raw -o - "$INHERIT_FROM" 2>/dev/null || true)"
    if [[ -n "$cand" && -x "$cand" ]]; then
      CLI_NODE="$cand"
    fi
  fi
  if [[ -z "$CLI_NODE" ]]; then
    CLI_NODE="$(command -v node)"
    CLI_NODE="$(readlink -f "$CLI_NODE" 2>/dev/null || echo "$CLI_NODE")"
  fi
  CLI_TARGET="$CLI_BIN_DIR/dsh"
  mkdir -p "$CLI_BIN_DIR"
  # sh 启动器：固定 node 绝对路径（不依赖调用方 PATH），exec 保留调用方 cwd。
  # 包与 profile 都从 bin.js 的真实路径解析，因此在任意目录下都能用。
  CLI_TMP="$(mktemp -t dsh-cli.XXXXXX)"
  cat > "$CLI_TMP" <<CLI
#!/bin/sh
# Generated by dsh-service update.sh — source-mode dsh launcher.
# Repo: $REPO_ROOT
exec "$CLI_NODE" "$REPO_ROOT/apps/cli/lib/bin.js" "\$@"
CLI
  chmod 755 "$CLI_TMP"
  mv "$CLI_TMP" "$CLI_TARGET"
  installed_ver="$(cd "$REPO_ROOT" && "$CLI_TARGET" --version 2>/dev/null | tail -1 || true)"
  echo "    $CLI_TARGET → ${installed_ver:-（版本查询失败）}"
  resolve_via_path="$(command -v dsh 2>/dev/null || true)"
  if [[ "$resolve_via_path" != "$CLI_TARGET" ]]; then
    echo "    ⚠️ 当前 shell 的 \`dsh\` 解析为 ${resolve_via_path:-（无）}，不是 $CLI_TARGET"
    echo "       $CLI_BIN_DIR 需在 PATH 中先于它；新 shell 生效后用 \`command -v dsh\` 核对"
  fi
fi

# --- [5/5] 部署 / 重启 ---
echo "=== [5/5] 部署 ==="
UID_NUM="$(id -u)"
LOG_DIR="$HOME/Library/Logs/dsh-web"
# out.log 跨重启累积，每行一个历史 token；只认本次重启之后新写入的那一行，否则会拿到
# 上一个进程的过期 token（实测：kickstart 后立刻 grep 会读到旧的，新 token 稍后才落盘）。
PRE_LOG_LINES=0
[[ -f "$LOG_DIR/out.log" ]] && PRE_LOG_LINES="$(wc -l < "$LOG_DIR/out.log" | tr -d ' ')"
# IS_SOURCE 只看 plist 里的路径；label 未加载（曾 bootout / plist 被改名停用）时
# kickstart 会失败，此时必须走 install.sh 重新 bootstrap。
LOADED=0
launchctl print "gui/$UID_NUM/$LABEL" >/dev/null 2>&1 && LOADED=1
if [[ "$IS_SOURCE" == "1" && "$LOADED" == "1" ]]; then
  echo "    已是 source 模式且 label 已加载 → kickstart -k 热重启"
  launchctl kickstart -k "gui/$UID_NUM/$LABEL"
else
  if [[ "$IS_SOURCE" == "1" ]]; then
    echo "    source 模式但 label 未加载 → install.sh 重新注册"
  else
    echo "    非 source 模式 → install.sh --mode source 切换"
  fi
  export DEEPSEEK_API_KEY="$INH_API_KEY"
  export DEEPSEEK_BASE_URL="$INH_BASE_URL"
  # shellcheck disable=SC2086
  "$INSTALL_SH" --mode source --repo-root "$REPO_ROOT" \
    --port "$INH_PORT" --host "$INH_HOST" --label "$LABEL" \
    ${INH_DSH_HOME:+--dsh-home "$INH_DSH_HOME"}
fi

# --- 等待 + HTTP 探活验证 ---
# dsh web 默认启用 host-authentication-token：无 token 的 `/` 返回 401，带启动 token
# 才 303 → 200。因此"000 → 有响应"即证明 web server 起来了，401 是正常的鉴权响应，
# 不是启动失败。启动 token 每次进程启动都重新生成，只有 out.log 里有：
#   dsh web: http://127.0.0.1:3080/?token=...
echo "=== 验证 ==="
code="000"
launch_url=""
token_code="000"
# 每轮：等服务响应 → 只取 PRE_LOG_LINES 之后的新 token → 带 cookie jar 验证它。
# token 页先 303 并写登录 cookie，重定向后的 `/` 才 200；curl 不共享 jar 时下一个
# 请求仍是 401，所以 -c/-b 必须指向同一个临时文件。
#
# 超时 90 轮 × 1s：启动 URL 由 web-app 的 startup handoff 在完整 Loader 树结算之后
# 才打印（packages/bundle/web-app/src/index.ts 的 announceReady），本机 rc.4 实测
# 47s。等待必须覆盖它，否则“无 token”只是等得太短。
for _ in $(seq 1 90); do
  sleep 1
  code="$(curl -s -o /dev/null -w "%{http_code}" "http://$INH_HOST:$INH_PORT/" 2>/dev/null || echo 000)"
  launch_url="$(tail -n "+$((PRE_LOG_LINES + 1))" "$LOG_DIR/out.log" 2>/dev/null \
    | grep -oE "http://$INH_HOST:$INH_PORT/\?token=[A-Za-z0-9_-]+" | tail -1 || true)"
  if [[ -n "$launch_url" ]]; then
    COOKIE_JAR="$(mktemp -t dsh-deploy-cookies.XXXXXX)"
    token_code="$(curl -s -L -c "$COOKIE_JAR" -b "$COOKIE_JAR" -o /dev/null -w "%{http_code}" "$launch_url" 2>/dev/null || echo 000)"
    rm -f "$COOKIE_JAR"
  fi
  [[ "$token_code" == "200" ]] && break
done

# 401 本身也是存活证明（web server 已监听并通过 host-authentication-token 拒绝匿名
# 请求）；out.log 被轮转或 token 解析不到时不该判失败。
if [[ "$code" == "200" || "$token_code" == "200" || "$code" == "401" ]]; then
  echo "✅ 部署成功 → http://$INH_HOST:$INH_PORT"
  if [[ "$token_code" == "200" ]]; then
    echo "    登录链接（含一次性 token，已验证可打开）: $launch_url"
  elif [[ -n "$launch_url" ]]; then
    echo "    登录链接（含一次性 token，未验证）: $launch_url"
  else
    echo "    ⚠️ 未在 $LOG_DIR/out.log 找到启动 token；用 launchctl kickstart -k 重启后查看"
  fi
  echo "    状态: launchctl print gui/$UID_NUM/$LABEL"
  echo "    日志: tail -F $LOG_DIR/{out,err}.log"
else
  echo "❌ 启动失败（/ → HTTP ${code}，带 token 页 → ${token_code}）。日志尾部:" >&2
  tail -20 "$LOG_DIR/err.log" 2>/dev/null >&2 || true
  exit 1
fi
