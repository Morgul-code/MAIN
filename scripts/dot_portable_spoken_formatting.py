#!/usr/bin/env python3
"""Actual text-to-speech presentation logic, without microphone or sound output."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-spoken-formatting-") as name:
    work = Path(name)
    (work / "app").mkdir()
    (work / "tests").mkdir()
    shutil.copyfile(root / "app/Sources/MainApp/SpokenText.swift", work / "app/SpokenText.swift")
    shutil.copyfile(root / "app/Tests/MainAppTests/SpokenFormattingTests.swift", work / "tests/SpokenFormattingTests.swift")
    (work / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "SpokenFormatting", targets: [
    .target(name: "MainApp", path: "app"),
    .testTarget(name: "SpokenFormattingTests", dependencies: ["MainApp"], path: "tests")
])
""")
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
