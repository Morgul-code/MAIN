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
    # Compile the actual clipboard adapter (no AppKit dependency inside it)
    # and its real test with an injected sink instead of the user clipboard.
    readable = (root / "app/Sources/MainApp/ReadableAnswer.swift").read_text()
    start = readable.index("@MainActor enum CodeBlockClipboard")
    end = readable.index("/// Native noninteractive formatting", start)
    (work / "tests/CodeBlockClipboard.swift").write_text("import MainCore\n" + readable[start:end])
    clipboard = (root / "app/Tests/MainAppTests/ReadableAnswerClipboardTests.swift").read_text()
    (work / "tests/ReadableAnswerClipboardTests.swift").write_text(clipboard.replace("@testable import MainApp\n", ""))
    (work / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "AnswerFormatting", targets: [
    .target(name: "MainCore", path: "core"),
    .testTarget(name: "AnswerFormattingTests", dependencies: ["MainCore"], path: "tests")
])
""")
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
