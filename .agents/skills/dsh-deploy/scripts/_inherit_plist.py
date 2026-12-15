#!/usr/bin/env python3
"""从 launchd plist 继承部署参数，输出可被 bash eval 的 KEY=value 行。

用法：eval "$(python3 _inherit_plist.py <plist> <repo_root>)"

输出（每行一个赋值，值经 shlex.quote 安全转义）：
    INH_API_KEY=...
    INH_BASE_URL=...
    INH_DSH_HOME=...
    INH_PORT=...
    INH_HOST=...
    IS_SOURCE=0|1      # 1 表示当前 plist 已指向 <repo_root>/apps/cli/lib/bin.js（source 模式）
"""
import plistlib
import shlex
import sys


def main() -> None:
    plist_path, repo_root = sys.argv[1], sys.argv[2]
    d = plistlib.load(open(plist_path, "rb"))
    env = d.get("EnvironmentVariables", {})
    args = d.get("ProgramArguments", [])

    def argval(flag: str, default: str) -> str:
        return args[args.index(flag) + 1] if flag in args else default

    is_source = 1 if any(
        ("apps/cli/lib/bin.js" in str(a)) and (repo_root in str(a)) for a in args
    ) else 0

    print(f"INH_API_KEY={shlex.quote(env.get('DEEPSEEK_API_KEY', ''))}")
    print(f"INH_BASE_URL={shlex.quote(env.get('DEEPSEEK_BASE_URL', ''))}")
    print(f"INH_DSH_HOME={shlex.quote(env.get('DSH_HOME', ''))}")
    print(f"INH_PORT={shlex.quote(argval('--port', '3080'))}")
    print(f"INH_HOST={shlex.quote(argval('--host', '127.0.0.1'))}")
    print(f"IS_SOURCE={is_source}")


if __name__ == "__main__":
    main()
