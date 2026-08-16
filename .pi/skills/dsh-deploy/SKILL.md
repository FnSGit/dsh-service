---
name: dsh-deploy
description: 更新并部署 DeepSeek Harness web 服务（source 模式）到 macOS launchd。Use when 更新部署 dsh / 升级 dsh / 源码重新 build dsh / 重启 dsh web 服务 / dsh-deploy / 更新 deepseek-harness 源码部署。自动 git pull + pnpm build + launchd 重启或切换，并 HTTP 探活验证。
---

# dsh-deploy

将 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) web 服务以
**source 模式**更新部署到 macOS launchd user agent。

## 两个项目

| 项目 | 作用 |
| --- | --- |
| `dsh-service`（本项目） | 部署脚本：`install.sh` / `status.sh` / `logs.sh` / `uninstall.sh` |
| `deepseek-harness`（源码） | 被部署的对象：pnpm monorepo，build 产物 `apps/cli/lib/bin.js` + `apps/web/dist/` |

默认源码路径：`~/IDE/ai-agent/deepseek-harness`（见 `AGENTS.md`）。
可用 `DSH_REPO_ROOT` 环境变量或 `--repo-root` 覆盖。

## 用法

直接执行封装脚本（流程已固化，无需记忆命令）：

```sh
# 在项目根执行；脚本位于 skill 目录，靠 BASH_SOURCE 自动定位项目根的 install.sh
.pi/skills/dsh-deploy/scripts/update.sh
# 或指定源码路径
.pi/skills/dsh-deploy/scripts/update.sh --repo-root /path/to/deepseek-harness
# 或用环境变量
DSH_REPO_ROOT=/path .pi/skills/dsh-deploy/scripts/update.sh
```

## 脚本做了什么

1. **git pull** —— `git -C $REPO_ROOT pull --ff-only` 拉取 master 最新
2. **pnpm install** —— `pnpm install --frozen-lockfile`
3. **build** —— `pnpm run build:lib:host` + `pnpm run build:web`（输出存日志，失败才回显）
4. **部署/重启**（智能判断当前模式）：
   - 当前 plist 已指向源码 `apps/cli/lib/bin.js`（source 模式）→ `launchctl kickstart -k` 热重启
   - 否则（npm 模式 / 未部署）→ 调用 `install.sh --mode source` 切换
   - 端口 / host / `DSH_HOME` / `DEEPSEEK_API_KEY` / `DEEPSEEK_BASE_URL` **自动从现有 plist 继承**
5. **验证** —— 轮询 HTTP 探活（最多 10s），失败则打印 `err.log` 尾部

## 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--repo-root DIR` | `~/IDE/ai-agent/deepseek-harness` | deepseek-harness 源码 checkout |
| `--label LABEL` | `ai.deepseek.harness.web` | launchd label |

环境变量 `DSH_REPO_ROOT` 亦可覆盖默认源码路径（优先级低于 `--repo-root`）。

## 前置条件

- Node `^22.19 || >=24`（nvm）、pnpm、git、python3、curl
- 源码目录是 deepseek-harness 的 git checkout
- `install.sh` 位于本 skill 所属 `dsh-service` 项目根目录（脚本自动定位）

## 注意

- `pnpm install --frozen-lockfile` 要求 `pnpm-lock.yaml` 与 `package.json` 一致；
  拉取新提交后 lockfile 通常同步更新，无需手动干预。若失败，检查源码是否干净。
- 切换部署后，API key 仍内联在 plist（mode 600，owner-only）。轮换密钥后重跑本脚本
  ——若已是 source 模式，脚本只 kickstart 不会重写 plist；此时改密钥需手动重跑
  `install.sh --mode source ...`，或先 `uninstall.sh` 再部署。
- build 日志保存在临时文件，路径见脚本成功输出（macOS `$TMPDIR/dsh-deploy-build.*`）。
- bash 3.2（macOS 自带）陷阱：变量后紧跟中文全角标点时必须用 `${VAR}` 形式，
  否则多字节被吞进变量名导致 `unbound variable`——脚本内已统一规避。

## 相关脚本

- `install.sh` —— 首次部署 / 手动切换（npm↔source）/ 轮换密钥
- `start.sh` —— 加载并启动 agent（幂等）
- `stop.sh` —— 停止并卸载 job（保留 plist，`launchctl bootout`）
- `restart.sh` —— 热重启（`launchctl kickstart -k`）
- `status.sh` —— 服务状态 + HTTP 探活 + 近期日志
- `logs.sh` —— `tail -F` stdout/stderr
- `uninstall.sh` —— 停止并移除 plist（`--purge` 同时删日志与 `~/.dsh`）

## 日常升级（已是 source 模式）

只需本 skill 即可，无需手动记忆：

```sh
/skill:dsh-deploy          # 在 pi 中触发
# 或
.pi/skills/dsh-deploy/scripts/update.sh   # 直接执行（脚本在 skill 目录）
```

等价于手动：

```sh
cd ~/IDE/ai-agent/deepseek-harness
git pull && pnpm install --frozen-lockfile
pnpm run build:lib:host && pnpm run build:web
launchctl kickstart -k gui/$UID/ai.deepseek.harness.web
```
