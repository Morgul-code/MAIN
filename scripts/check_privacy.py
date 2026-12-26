"""Check local Git candidates without printing matching text or reading private documents."""
from pathlib import Path
import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", *args], text=True)


ignored = [
    "MAIN_Product_Architecture.md", "MAIN_Codex_Kickoff.md", ".env.local",
    "private/test-task.json", "profiles/example.json", "data/cache.sqlite",
    "artifacts/dialogue.png", "logs/example.log", ".local/home/.ollama/id_ed25519",
    ".local/models/blobs/model", "credentials.json", "access-token.json",
    "private/m1-lab/server/main.sqlite", "private/m1-lab/client/replica.sealed",
    "private/daily-v1/profile-identity.v2.json", "private/daily-v1/client/replica.sealed", "private/main-signing-identity",
    "example.mainbackup", "profile.mainprofile", "replica.sealed", "example.sqlite-journal",
    "host/store.secret", "host/server.key", "host/server.pem", "devices/A/server.der",
    "devices/A/device.secret", "recovery/archive.secret", "sample.previous.mainbackup",
    ".build/m3-lab/host/A.registration", ".build/m3-lab/port", "signing.key", "voice.m4a", ".build/tests.log", "MAIN.app/Contents/MacOS/MAIN"
]
candidates = sorted(set(git("ls-files", "-co", "--exclude-standard", "-z").strip("\0").split("\0")))
excluded = set(git("check-ignore", "--", *ignored).splitlines())
if set(ignored) != excluded:
    sys.exit("A private path is not ignored or is already tracked.")
print("Ignored paths OK:", len(ignored))

patterns = [
    r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----",
    r"\bsk-[a-zA-Z0-9_-]{20,}", r"\bgh[pousr]_[a-zA-Z0-9]{20,}",
    r"\beyJ[\w-]{12,}\.[\w-]{10,}\.[\w-]{8,}",
    r"(?i)\bbearer\s+[a-z0-9._-]{16,}",
    r"""(?i)(?:access_token|refresh_token|id_token|api_key|password)["']?\s*[:=]\s*["'][^"' \n]{12,}""",
    r"/Users/[\w.-]+/", r"\b[\w.+-]+@[\w-]+\.[A-Za-z]{2,}\b"
]
problems = []
for name in candidates:
    p = Path(name)
    if p.is_symlink() or p.stat().st_size > 1_000_000 or name.startswith(("MAIN_", "private/", ".local/")):
        sys.exit("Unsupported or private Git candidate. Review the Git status.")
    source = p.read_text()
    if any(re.search(pattern, source) for pattern in patterns):
        problems.append(name)
    if any(line.rstrip() != line for line in source.splitlines()) or source.endswith("\n\n"):
        problems.append(name + " (whitespace)")
if problems:
    sys.exit("Review candidate files: " + ", ".join(problems))
print("No known secret patterns or trailing whitespace:", len(candidates), "Git candidates")
