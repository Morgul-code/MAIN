#!/usr/bin/env python3
"""Offline Gmail OAuth and read-only tests (actual request/parse code).
No live account, keys, API, macOS loopback listener or Keychain.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-gmail-") as name:
    work = Path(name)
    (work / "core").mkdir()
    (work / "tests").mkdir()
    for source in ("GmailReader.swift", "GmailDisplay.swift"):
        shutil.copyfile(root / "app/Sources/MainCore" / source, work / "core" / source)
    shutil.copyfile(root / "app/Tests/MainCoreTests/GmailReaderTests.swift", work / "tests/GmailReaderTests.swift")
    (work / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "PortableGmail", targets: [
    .target(name: "MainCore", path: "core"),
    .testTarget(name: "GmailTests", dependencies: ["MainCore"], path: "tests")
])
''')
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
