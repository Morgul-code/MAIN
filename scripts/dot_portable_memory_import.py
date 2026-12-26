#!/usr/bin/env python3
"""Offline parser fixtures using actual import and exact conservative extraction.
The native Workspace persistence tests run on macOS, not in this harness.
"""
from pathlib import Path
import tempfile, shutil, subprocess, sys
from portable_retrieval import prepare, CORE, TESTS, between

with tempfile.TemporaryDirectory(prefix="main-memory-import-") as name:
    work = Path(name)
    prepare(work)
    support = work / "core" / "Support.swift"
    support.write_text(support.read_text().split("package enum Intent {", 1)[0])
    for name in ("Commands", "Conversation", "AgentServiceWriteIngress", "AgentChatCommand", "AgentServiceReadRequest", "AgentMission", "AppCapabilitiesQuery", "AgentMissionModelContract", "ThoughtInbox", "MainRouteCommand", "Planner", "Modules", "ActivityLanguage", "ReadOnlyChecks", "ActionRequest", "ActionResolver", "DayBrief", "AppointmentDraft", "ReceiptGuard", "SimpleTaskCommand", "VoiceRateCommand", "ChatHistoryCommand", "TodoistCommand", "CalendarRead", "CalendarChatRequest", "MemoryImport"):
        shutil.copyfile(CORE / (name + ".swift"), work / "core" / (name + ".swift"))
    candidates = (CORE / "Candidates.swift").read_text()
    dialogue = (CORE / "Dialogue.swift").read_text()
    (work / "core" / "ImportSupport.swift").write_text(
        "import Foundation\nimport MainDomain\npackage enum CandidateReader {\n"
        + between(candidates, "    package static func readOnly", "    static func decode")
        + "}\n"
        + candidates[candidates.index("package enum AutomaticMemory"):])
    # The portable command harness excludes streaming/provider implementations.
    # Preserve the exact status-query method used by CandidateReader.
    method = dialogue[dialogue.index("    nonisolated package static func statusQuery"):].split("\n    }", 1)[0] + "\n    }\n"
    with (work / "core" / "ImportSupport.swift").open("a") as f:
        f.write("package enum Dialogue {\n" + method + "}\n")
    shutil.copyfile(TESTS / "MemoryImportTests.swift", work / "tests" / "MemoryImportTests.swift")
    subprocess.run(["swift", "test", "--jobs", "3", "--filter", "MemoryImportTests", *sys.argv[1:]], cwd=work, check=True)
