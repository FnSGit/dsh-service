# dsh-service

Install the [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) browser UI (`dsh web`) as a macOS **launchd user agent** — available on login, auto-restarted on crash, no terminal required.

Self-contained: `install.sh` needs nothing but `node`/`npm` on PATH, so it works under `curl | bash`.

## Quick start

One-shot install (default: global `npm` `dsh`, port 3080, `127.0.0.1`):

```sh
export DEEPSEEK_API_KEY=...          # optional DEEPSEEK_BASE_URL too
curl -fsSL https://raw.githubusercontent.com/FnSGit/dsh-service/main/install.sh | bash
# → open http://127.0.0.1:3080/
```

From a clone:

```sh
git clone https://github.com/FnSGit/dsh-service.git
cd dsh-service && ./install.sh
```

## Two run modes

| Mode | What it runs | When to use |
| --- | --- | --- |
| `npm` (default) | The globally-installed `@deepseek-ai/dsh` (`npm i -g @deepseek-ai/dsh`) | Most users. Upgrades via `npm update -g @deepseek-ai/dsh`. |
| `source` | A built source checkout, `apps/cli/lib/bin.js` | Contributors tracking `master`. |

### npm mode (default)

```sh
./install.sh                         # auto-installs @deepseek-ai/dsh if missing
./install.sh --no-install-dsh        # assume it's already installed
```

### source mode

Point `--repo-root` at a deepseek-harness checkout you've built:

```sh
cd deepseek-harness && pnpm install && pnpm run build:lib:host && pnpm run build:web
/path/to/dsh-service/install.sh --mode source --repo-root "$PWD"
```

The plist's `WorkingDirectory` becomes the repo root; the web UI still lets
you pick a per-session workspace inside the browser.

## Options

```
--mode npm|source    Run mode (default: npm)
--repo-root DIR      source mode: deepseek-harness checkout (required for --mode source)
--port N             Listen port (default: 3080)
--host H             Bind host (default: 127.0.0.1)
--dsh-home DIR       DSH_HOME session data dir (default: ~/.dsh)
--label LABEL        launchd label (default: ai.deepseek.harness.web)
--no-install-dsh     npm mode: do not auto npm i -g; require dsh on PATH
```

`DEEPSEEK_API_KEY` and `DEEPSEEK_BASE_URL` are read from the calling shell
and inlined into the deployed plist (file mode `600`, owner-only). Re-run
`install.sh` after rotating the key.

## What the agent does

- Runs inside the GUI session (`LimitLoadToSessionType = Aqua`).
- `KeepAlive = { SuccessfulExit = false, Crashed = true }` — restarts on
  crash, stops cleanly on a zero exit (e.g. `launchctl bootout`).
- `ThrottleInterval = 10` caps crash-loop churn.
- Logs to `~/Library/Logs/dsh-web/{out,err}.log` (launchd does not rotate;
  pair with `newsyslog` or a rotator if they grow).

## Day-to-day

```sh
./status.sh                                   # state + http probe + recent logs
./logs.sh                                      # tail -F stdout/stderr
./logs.sh --out --lines 50                     # last 50 stdout lines, then exit
./start.sh                                     # load + run the agent (idempotent)
./stop.sh                                      # stop + unload, keep the plist
./restart.sh                                   # hot restart in place (kickstart -k)
./uninstall.sh                                 # stop + remove plist
./uninstall.sh --purge                         # also drop logs + ~/.dsh
```

`stop.sh` unloads the job with `launchctl bootout` (not `kill`): the plist's
`KeepAlive` re-launches on a non-zero exit, so a plain SIGTERM can get
restarted by launchd. Unloading is the reliable stop; `start.sh` loads it
again. `restart.sh` is just `kickstart -k` when already loaded, or loads
fresh otherwise.

## Upgrading

npm mode:

```sh
npm update -g @deepseek-ai/dsh
./restart.sh
```

source mode, after pulling new code:

```sh
cd deepseek-harness && pnpm run build:lib:host && pnpm run build:web
./restart.sh   # from the dsh-service dir; = launchctl kickstart -k gui/$UID/ai.deepseek.harness.web
```

`restart.sh` runs `launchctl kickstart -k`, which kills the running instance
so launchd re-execs the new build.

## Generated plist

`install.sh` emits the plist inline (no external template), so `curl | bash`
needs only the one script. A deployed plist looks like:

```xml
<plist version="1.0">
<dict>
  <key>Label</key><string>ai.deepseek.harness.web</string>
  <key>ProgramArguments</key>
  <array>
    <string>/path/to/node</string>
    <string>/path/to/dsh</string>   <!-- or .../apps/cli/lib/bin.js in source mode -->
    <string>web</string>
    <string>--host</string><string>127.0.0.1</string>
    <string>--port</string><string>3080</string>
  </array>
  <key>WorkingDirectory</key><string>...</string>
  <key>EnvironmentVariables</key>
  <dict><!-- PATH, DSH_HOME, NODE_ENV, DEEPSEEK_API_KEY, DEEPSEEK_BASE_URL --></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/><key>Crashed</key><true/></dict>
</dict>
</plist>
```
