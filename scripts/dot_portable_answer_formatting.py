#!/usr/bin/env python3
"""Display-only block/math parser with actual portable Swift tests."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-answer-formatting-") as name:
    work = Path(name)
    (work / "core").mkdir()
    (work / "tests").mkdir()
    for source in ("AnswerPresentation", "MainRouteCommand"):
        shutil.copyfile(root / "app/Sources/MainCore" / (source + ".swift"), work / "core" / (source + ".swift"))
        shutil.copyfile(root / "app/Tests/MainCoreTests" / (source + "Tests.swift"), work / "tests" / (source + "Tests.swift"))
    (work / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "AnswerFormatting", targets: [
    .target(name: "MainCore", path: "core"),
    .testTarget(name: "AnswerFormattingTests", dependencies: ["MainCore"], path: "tests")
])
""")
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
