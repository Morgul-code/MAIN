#!/usr/bin/env python3
"""Verify an Ollama local manifest, including wrapped upstream manifests.

Ollama may store a wrapper whose final layer holds the original pinned
manifest. Accept only the exact pinned bytes (raw or as a referenced blob),
then verify every referenced blob in both manifests. No network or edits.
"""
import hashlib
import json
from pathlib import Path
import re
import sys

HEX = re.compile(r"[0-9a-f]{64}")

def checksum(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def verify(root, manifest, expected):
    root, manifest = Path(root).resolve(), Path(manifest).resolve()
    if not HEX.fullmatch(expected) or not manifest.is_relative_to(root) or not manifest.is_file():
        return False

    def read_manifest(path):
        if path.stat().st_size > 1_000_000:
            raise ValueError("manifest too large")
        data = json.loads(path.read_bytes())
        if not isinstance(data, dict) or not isinstance(data.get("layers"), list):
            raise ValueError("not a manifest")
        return data

    cache = set()
    def blob(desc):
        raw = desc["digest"]
        if not isinstance(raw, str) or not raw.startswith("sha256:") or not HEX.fullmatch(raw[7:]):
            raise ValueError("invalid digest")
        digest = raw[7:]
        p = (root / "blobs" / ("sha256-" + digest)).resolve()
        if not p.is_relative_to(root / "blobs") or not p.is_file():
            raise ValueError("missing blob")
        if type(desc.get("size")) is not int or p.stat().st_size != desc["size"]:
            raise ValueError("invalid size")
        if digest not in cache:
            if checksum(p) != digest:
                raise ValueError("blob checksum mismatch")
            cache.add(digest)
        return p

    def refs(data):
        return [data["config"], *data["layers"]]

    try:
        outer = read_manifest(manifest)
        paths = {d["digest"]: blob(d) for d in refs(outer)}
        if checksum(manifest) == expected:
            return True
        pinned = paths.get("sha256:" + expected)
        if pinned is None or checksum(pinned) != expected:
            return False
        for d in refs(read_manifest(pinned)):
            blob(d)
        return True
    except (OSError, ValueError, TypeError, KeyError):
        return False

if __name__ == "__main__":
    if len(sys.argv) != 4 or not verify(*sys.argv[1:]):
        sys.exit(1)
