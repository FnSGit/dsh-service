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

## 分支模型

部署 checkout 固定在 **`blunt/release`**（fork `FnSGit/deepseek-harness` 的集成分支），
不是上游 `master`：

```
upstream/master (deepseek-ai)  ┐
                               ├─ merge → blunt/release → push origin → 部署 checkout pull
本地 feat/* 改动                ┘
```

`git pull` 拉的是**当前分支的 upstream**，所以分支本身错了就会静默部署上游代码——
脚本用闸门 1 拦住这种情况。集成在独立 worktree 里做，部署 checkout 只 pull + build。

## 用法

```sh
.agents/skills/dsh-deploy/scripts/update.sh
.agents/skills/dsh-deploy/scripts/update.sh --repo-root /path/to/deepseek-harness
DSH_REPO_ROOT=/path .agents/skills/dsh-deploy/scripts/update.sh
DSH_DEPLOY_BRANCH=main .agents/skills/dsh-deploy/scripts/update.sh   # 临时换部署分支
```

## 脚本做了什么

1. **部署前三道闸门**（任一失败即中止，不构建）：
   1. 当前分支必须是 `$DSH_DEPLOY_BRANCH`（默认 `blunt/release`）
   2. 工作区必须干净——`build:lib*` 从工作树 `.ts` 编译，未提交改动会进产物
   3. pull 后本地 `HEAD` 必须等于 `origin/$DSH_DEPLOY_BRANCH`——`--ff-only` 在本地领先时
      静默不动，忘记 push 的集成分支在这里暴露
2. **git pull** —— `git -C $REPO_ROOT pull --ff-only`
3. **pnpm install** —— `pnpm install --frozen-lockfile`
4. **build** —— `build:native-system` + `build:lib`（host **和** client 两个 face）+ `build:web`
   （输出存日志，失败才回显）。只跑 `build:lib:host` 会留下陈旧的 `packages/client/*/lib`
   ——`build:web` 的 vite 构建读的就是这些产物，不重建会因 shell 打包 react 而失败。
5. **安装 dsh 命令** —— 把构建产物装成 `$DSH_CLI_BIN_DIR/dsh`（默认 `~/bin/dsh`）的 sh
   启动器：固定 node 绝对路径 + 源码 `apps/cli/lib/bin.js`，因此不依赖调用方 PATH 里的
   node 版本。`~/bin` 在 `.zshrc` 中排在 nvm 之前，会覆盖 `npm i -g @deepseek-ai/dsh` 装的
   旧版（本机实测旧版 0.1.0-rc.6，源码 0.3.0-rc.4）。`DSH_SKIP_CLI=1` 跳过。
6. **部署/重启**（智能判断）：
   - source 模式 **且** label 已加载 → `launchctl kickstart -k` 热重启
   - 其他情况（npm 模式 / 未部署 / label 未加载）→ `install.sh --mode source` 重新注册
   - 端口 / host / `DSH_HOME` / `DEEPSEEK_API_KEY` / `DEEPSEEK_BASE_URL` 从现有 plist 继承；
     活动 plist 缺失时回落到同目录的 `<label>.plist.disabled`
7. **验证** —— 轮询直到响应；再从 `out.log` 本次重启**新写入**的行里取启动 token，
   带 cookie jar 跟随 303 验证页面真的能打开，成功则打印登录链接

## 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `--repo-root DIR` | `~/IDE/ai-agent/deepseek-harness` | deepseek-harness 源码 checkout |
| `--label LABEL` | `ai.deepseek.harness.web` | launchd label |

环境变量：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `DSH_REPO_ROOT` | `~/IDE/ai-agent/deepseek-harness` | 同 `--repo-root` |
| `DSH_DEPLOY_BRANCH` | `blunt/release` | 部署分支，闸门 1 校验 |
| `DSH_CLI_BIN_DIR` | `~/bin` | `dsh` 命令安装目录（须在 PATH 中先于 nvm 的 bin） |
| `DSH_SKIP_CLI` | 未设 | 设为 `1` 跳过 `dsh` 命令安装 |

## 前置条件

- Node `^24.22.3 || >=26.13.1`（源码 `engines` 要求；低版本只报警告不阻断）、pnpm、git、python3、curl
- 源码目录是 deepseek-harness 的 git checkout，且当前分支 = 部署分支
- `install.sh` 位于本 skill 所属 `dsh-service` 项目根目录（脚本自动定位）

## 注意

- **web 的 `/` 返回 401 是正常的**：`host-authentication-token` 拒绝匿名请求，带启动 token
  才 303 → 200。脚本已按此判定，不把 401 当失败。
- **启动 URL 约 47s 才落盘**：由 web-app 的 `announceReady` 在完整 Loader 树结算后打印，
  脚本等待 90s。别把"没有 token"当成部署失败。
- **`install.sh --mode npm` 拒绝 source 启动器**：`~/bin/dsh` 是 sh 脚本，npm 模式会用
  `node` 执行 `ProgramArguments` 里的 dsh，拿 shell 脚本当 JS 跑会静默起不来，故显式 exit 64。
- **启动 token 每次重启都变**，只有 `~/Library/Logs/dsh-web/out.log` 里有；`out.log` 跨重启
  累积，脚本只认本次重启后新增的行。
- **API key 有两条来源**，页面写入的 `~/.dsh/.credentials.yaml` 优先级高于 plist 的
  `DEEPSEEK_API_KEY`；想用 plist 的值需先在「设置 → Models → API 密钥」清除。
- `pnpm install --frozen-lockfile` 要求 `pnpm-lock.yaml` 与 `package.json` 一致。
- **`node_modules` 残留会导致构建失败**：上游 `1c6078dca6` 起只在 workspace root 声明
  `@types/react`，但旧 checkout 里 `packages/*/node_modules/@types/react` 的软链仍指向
  v18，导致 `host compiler exited with 2`（ReactPortal/ReactNode 不兼容）。清理：

  ```sh
  find packages apps -type l \( -path '*/node_modules/@types/react' -o -path '*/node_modules/@types/react-dom' \) \
    | while read -r l; do case "$(readlink "$l")" in *18*) rm -f "$l";; esac; done
  ```

  同理，**陈旧的 `packages/client/*/lib`** 会让 `build:web` 失败（shell 打包 react）；
  根治办法是每次都跑完整的 `build:lib`（两个 face），脚本已如此。
- build 日志保存在临时文件，路径见脚本成功输出（macOS `$TMPDIR/dsh-deploy-build.*`）。
- bash 3.2（macOS 自带）陷阱：变量后紧跟中文全角标点时必须用 `${VAR}` 形式，
  否则多字节被吞进变量名导致 `unbound variable`——脚本内已统一规避。

## 相关脚本

- `install.sh` —— 首次部署 / 手动切换（npm↔source）/ 轮换密钥；`--mode npm` 会拒绝
  source 启动器（见上）
- `start.sh` —— 加载并启动 agent（幂等）
- `stop.sh` —— 停止并卸载 job（保留 plist，`launchctl bootout`）
- `restart.sh` —— 热重启（`launchctl kickstart -k`）
- `status.sh` —— 服务状态 + HTTP 探活 + 近期日志
- `logs.sh` —— `tail -F` stdout/stderr
- `uninstall.sh` —— 停止并移除 plist（`--purge` 同时删日志与 `~/.dsh`）

## 日常升级（已是 source 模式）

```sh
/skill:dsh-deploy
# 或
.agents/skills/dsh-deploy/scripts/update.sh
```

等价于手动：

```sh
cd ~/IDE/ai-agent/deepseek-harness
git pull --ff-only                                  # 在 blunt/release，工作区干净
pnpm install --frozen-lockfile
pnpm run build:native-system && pnpm run build:lib && pnpm run build:web
# 装 dsh 命令（update.sh 的第 [4/5] 步）
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' \
  "$(command -v node)" "$PWD/apps/cli/lib/bin.js" > ~/bin/dsh && chmod 755 ~/bin/dsh
launchctl kickstart -k gui/$UID/ai.deepseek.harness.web
```
