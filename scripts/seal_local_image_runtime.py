#!/usr/bin/env python3
"""Seal an already prepared local MFLUX runtime (no install, downloads, inference, or commands)."""
import argparse
import hashlib
import json
from pathlib import Path
import os
import stat

VERSION = "0.25.0"
WHEEL_SHA = "7a24a0abcb9b89021f2698d4f67e9592a2a2615ede82647e9a0e11880228abf6"
ROOT = Path.home() / "Library/Application Support/MAIN/ImagePreview-v1"


def digest(path):
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode):
        raise ValueError(f"Not a regular file: {path.name}")
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    if path.lstat().st_size != info.st_size:
        raise ValueError("File changed during verification")
    return info.st_size, h.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wheel", type=Path, required=True, help="Official MFLUX 0.25.0 wheel used for the manual install")
    args = parser.parse_args()
    if args.wheel.name != "mflux-0.25.0-py3-none-any.whl" or digest(args.wheel)[1] != WHEEL_SHA:
        raise SystemExit("Wheel identity did not match the official pinned SHA-256")
    if ROOT.resolve() != ROOT or not ROOT.is_dir():
        raise SystemExit("The expected local root is missing or resolves through a symlink.")
    runtime = ROOT / "runtime"
    if runtime.resolve() != runtime or not runtime.is_dir():
        raise SystemExit("Prepare a real runtime directory, not a symlink.")
    cfg = runtime / "pyvenv.cfg"
    values = {line.replace(" ", "") for line in cfg.read_text().splitlines()}
    if "home=/Library/Frameworks/Python.framework/Versions/3.13/bin" not in values or "include-system-site-packages=false" not in values:
        raise SystemExit("Use the Python.org macOS Python 3.13 framework and an isolated copied venv.")
    metadata = runtime / "lib/python3.13/site-packages/mflux-0.25.0.dist-info/METADATA"
    if not metadata.is_file() or "Version: 0.25.0" not in metadata.read_text().splitlines():
        raise SystemExit("The pinned MFLUX package is not present.")
    if not os.access(runtime / "bin/python3.13", os.X_OK):
        raise SystemExit("Copied Python interpreter not present/executable.")
    entries = []
    total = 0
    for folder, dirs, files in os.walk(runtime, followlinks=False):
        for name in dirs + files:
            p = Path(folder) / name
            if p.is_symlink():
                raise SystemExit(f"Symlinks are not allowed in the sealed runtime: {p.relative_to(runtime)}")
        for name in files:
            p = Path(folder) / name
            relative = p.relative_to(runtime).as_posix()
            if len(relative.encode()) > 1024 or "\\" in relative or any(ord(c) < 32 for c in relative):
                raise SystemExit("Unsafe runtime filename")
            size, sha = digest(p)
            if size > 10_000_000_000:
                raise SystemExit("Single runtime file exceeds the preview limit")
            total += size
            entries.append({"path": relative, "bytes": size, "digest": sha})
            if len(entries) > 40000 or total > 20_000_000_000:
                raise SystemExit("Runtime exceeds preview limits")
    manifest = {"format": 1, "version": VERSION, "wheelSHA256": WHEEL_SHA,
                "files": sorted(entries, key=lambda x: x["path"])}
    dest = ROOT / "runtime-seal.json"
    # Never overwrite a previously approved seal. The owner must explicitly
    # review/reprepare a changed runtime and remove the old seal themselves.
    fd = os.open(dest, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(manifest, f, ensure_ascii=False, separators=(",", ":"))
    print(f"Sealed {len(entries)} installed files, {total / 1e9:.2f} GB. No model or runtime was downloaded or executed by this script.")


if __name__ == "__main__":
    main()
