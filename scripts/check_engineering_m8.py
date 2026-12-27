"""Offline acceptance of MAINEngineer using a PTY and a disposable Python project."""
import os
from pathlib import Path
import pty
import re
import secrets
import select
import signal
import subprocess
import sys
import tempfile
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / ".build" / ("release" if "--release" in sys.argv else "debug") / "MAINEngineer"


def session(arguments, steps):
    pid, fd = pty.fork()
    if not pid:
        os.execv(str(BINARY), [str(BINARY), *arguments])
    data, pos, deadline = b"", 0, time.monotonic() + 40
    try:
        for prompt, answer in [*steps, (None, None)]:
            while not prompt or prompt.encode() not in data[pos:]:
                if time.monotonic() >= deadline or len(data) > 400000:
                    raise RuntimeError("CLI deadline or output limit")
                if not select.select([fd], [], [], 0.2)[0]:
                    continue
                try:
                    more = os.read(fd, 8192)
                except OSError:
                    more = b""
                if not more:
                    if prompt:
                        raise RuntimeError(f"Exited before {prompt}")
                    break
                data += more
            if prompt:
                pos = data.index(prompt.encode(), pos) + len(prompt.encode())
                os.write(fd, answer.encode() + b"\n")
        _, status = os.waitpid(pid, 0)
        pid = None
        if status != 0:
            raise RuntimeError("Nonzero CLI status")
        return data.decode().replace("\r\n", "\n")
    finally:
        os.close(fd)
        if pid:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)


def main():
    key = secrets.token_hex(24)
    with tempfile.TemporaryDirectory(prefix="main-m8-acceptance-", dir="/private/tmp") as tmp:
        repo = Path(tmp)
        files = {
            "balance.py": "def remaining(capacity, used):\n    return capacity + used\n",
            "test_balance.py": "from balance import remaining\nassert remaining(11, 3) == 8\nassert remaining(3, 5) == -2\n",
        }
        for path, text in files.items():
            (repo / path).write_text(text)
        login = [("не пароль MAIN", key), ("Введите READ", "READ")]
        created = session(["--new", tmp], login + [
            ("Задача для инженера", "Исправь remaining"),
            ("change —", "repair"), ("synthetic или", "synthetic"), ("Например", "3 10 4000 0"),
            ("RUN —", "RUN"), ("ACCEPT —", "SAVE"),
        ])
        job = str(uuid.UUID(re.search(r"Задача ([A-F0-9-]{36})", created).group(1))).upper()
        journal = Path("/private/tmp") / ("MAIN-M8-" + job)
        try:
            assert "Итог · verified" in created and "тесты 2/2" in created
            assert not (journal / "review.patch").exists()
            assert b"remaining" not in (journal / "state.sealed").read_bytes()
            resumed = session(["--resume", job, tmp], login + [("ACCEPT —", "ACCEPT"), ("EXPORT —", "EXPORT")])
            patch = journal / "review.patch"
            assert "Выгружен" in resumed and "Итог · verified" in resumed
            assert "+    return capacity - used" in patch.read_text()
            assert patch.stat().st_mode & 0o777 == 0o600
            subprocess.run(["/usr/bin/git", "apply", "--check", "--no-index", str(patch)], cwd=tmp, check=True)
            assert {p.name: p.read_text() for p in repo.iterdir()} == files
            print("PASS · red → green · restart · manual acceptance · git apply --check · original unchanged")
        finally:
            for file in ("review.patch", "state.sealed"):
                (journal / file).unlink(missing_ok=True)
            journal.rmdir()


if __name__ == "__main__":
    main()
