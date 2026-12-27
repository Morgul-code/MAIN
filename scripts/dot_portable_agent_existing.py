#!/usr/bin/env python3
"""Actual existing-task/project resolver on portable Swift; no accounts or IO."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix="main-agent-existing-") as name:
    work = Path(name)
    prepare(work)
    for path in (work / "core").glob("*.swift"):
        path.unlink()
    for path in (work / "tests").glob("*.swift"):
        if path.name != "Examples.swift":
            path.unlink()
    for name in ("ProjectBoard", "AgentExistingAction", "AgentMissionModelContract", "AgentProjectReadIntent"):
        shutil.copyfile(CORE / (name + ".swift"), work / "core" / (name + ".swift"))
    attachment = (CORE / "Attachment.swift").read_text()
    (work / "core/AttachmentFilter.swift").write_text(
        "import Foundation\nenum Attachment {\n" + between(attachment, "    static func suspect(", "    package static func read(") + "}\n"
    )
    shutil.copyfile(TESTS / "AgentExistingActionTests.swift", work / "tests/AgentExistingActionTests.swift")
    shutil.copyfile(TESTS / "AgentProjectReadIntentTests.swift", work / "tests/AgentProjectReadIntentTests.swift")
    subprocess.run(["swift", "test", "--jobs", "2", "--filter", "AgentExistingActionTests|AgentProjectReadIntentTests", *sys.argv[1:]], cwd=work, check=True)
