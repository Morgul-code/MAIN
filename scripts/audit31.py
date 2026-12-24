"""Disposable synthetic M3.1 session. No account lookup or external inference in local mode."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

from m3_lab import APP, BUILD, PROJECT, provision, running


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("route", choices=["local", "live"])
    parser.add_argument("--included-only", action="store_true",
                        help="Owner has confirmed app credits and automatic top-up are disabled")
    parser.add_argument("--limit", type=int, choices=range(1, 11))
    args = parser.parse_args()
    if args.route == "live":
        if not (args.included_only and args.limit):
            parser.error("Live mode needs explicit owner consent, --included-only and --limit 1..10")
    elif args.included_only or args.limit is not None:
        parser.error("Local mode accepts no cloud permissions")
    if subprocess.run(["pgrep", "-x", "MAIN"], stdout=subprocess.DEVNULL).returncode != 1:
        raise SystemExit("Закройте другой экземпляр MAIN до проверки.")
    with tempfile.TemporaryDirectory(prefix="lab-m31-", dir=BUILD) as folder:
        root = Path(folder)
        provision(root)
        with running(root):
            invocation = [APP, "--audit31", root.name, args.route]
            if args.route == "live":
                invocation.extend(["--included-only", str(args.limit)])
            result = subprocess.run(invocation, cwd=PROJECT, timeout=600 + 160 * (args.limit or 0))
            if result.returncode:
                raise SystemExit("Серия остановлена. Автоматического повтора нет.")
    print("M31 · temporary lab closed", flush=True)


if __name__ == "__main__":
    main()
