#!/usr/bin/env python3
"""Actual pure scroll policy + native observable adapter; no GUI claims."""
from pathlib import Path
import tempfile, shutil, subprocess, sys
root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-chat-scroll-") as name:
    work = Path(name)
    (work / "core").mkdir()
    (work / "tests").mkdir()
    shutil.copyfile(root / "app/Sources/MainCore/ChatScrollFollowPolicy.swift", work / "core/ChatScrollFollowPolicy.swift")
    shutil.copyfile(root / "app/Tests/MainCoreTests/ChatScrollFollowPolicyTests.swift", work / "tests/ChatScrollFollowPolicyTests.swift")
    # Compile the actual observable controller, without SwiftUI-only view.
    source = (root / "app/Sources/MainApp/ChatFollowScroll.swift").read_text()
    start = source.index("@Observable @MainActor final class ChatScrollState")
    end = source.index("/// Native scroll phase/geometry support", start)
    (work / "tests/ChatScrollState.swift").write_text("import Observation\nimport MainCore\n" + source[start:end])
    test = (root / "app/Tests/MainAppTests/ChatScrollStateTests.swift").read_text()
    (work / "tests/ChatScrollStateTests.swift").write_text(test.replace("@testable import MainApp\n", ""))
    (work / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "ChatScrollTests", targets: [
    .target(name: "MainCore", path: "core"),
    .testTarget(name: "ScrollPolicyTests", dependencies: ["MainCore"], path: "tests")
])
""")
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
