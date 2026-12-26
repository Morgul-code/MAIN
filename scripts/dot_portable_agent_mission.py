#!/usr/bin/env python3
"""Actual local mission planning and guardrails on portable Swift; no accounts or UI."""
from pathlib import Path
import shutil, subprocess, sys, tempfile
from portable_retrieval import prepare, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-agent-mission-") as name:
    work = Path(name)
    prepare(work)
    support = work / "core" / "Support.swift"
    support.write_text(support.read_text().split("package enum Intent {", 1)[0])
    for path in (work / "tests").glob("*.swift"):
        if path.name != "Examples.swift": path.unlink()
    for item in ("Commands", "Conversation", "AgentServiceReadRequest", "AgentMission", "AppCapabilitiesQuery", "AgentMissionModelContract", "Planner", "Modules", "ActivityLanguage", "ReadOnlyChecks", "ActionRequest", "ActionResolver", "DayBrief", "AppointmentDraft", "ReceiptGuard", "SimpleTaskCommand", "VoiceRateCommand", "ChatHistoryCommand", "TodoistCommand", "CalendarRead", "CalendarChatRequest", "LocalTaskFollowup", "ThoughtInbox", "MainRouteCommand"):
        shutil.copyfile(CORE / (item + ".swift"), work / "core" / (item + ".swift"))
    shutil.copyfile(TESTS / "AgentMissionTests.swift", work / "tests" / "AgentMissionTests.swift")
    subprocess.run(["swift", "test", "--jobs", "3", "--filter", "AgentMissionTests", *sys.argv[1:]], cwd=work, check=True)
