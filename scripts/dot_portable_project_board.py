#!/usr/bin/env python3
"""Offline project board tests with actual domain and attachment secret guard.
Native sealed Workspace, protected file import, and SwiftUI require Mac tests.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-project-board-") as name:
    work = Path(name)
    prepare(work)
    for path in (work / "core").glob("*.swift"):
        path.unlink()
    for path in (work / "tests").glob("*.swift"):
        if path.name != "Examples.swift":
            path.unlink()
    shutil.copyfile(CORE / "ProjectBoard.swift", work / "core/ProjectBoard.swift")
    shutil.copyfile(TESTS / "ProjectBoardTests.swift", work / "tests/ProjectBoardTests.swift")
    attachment = (CORE / "Attachment.swift").read_text()
    (work / "core/AttachmentFilter.swift").write_text(
        "import Foundation\nenum Attachment {\n" + between(attachment, "    static func suspect(", "    package static func read(") + "}\n"
    )
    subprocess.run(["swift", "test", "--jobs", "3", "--filter", "ProjectBoardTests", *sys.argv[1:]], cwd=work, check=True)
