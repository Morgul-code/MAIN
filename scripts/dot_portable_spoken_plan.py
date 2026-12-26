#!/usr/bin/env python3
"""Offline Swift command tests with exact Commands.swift and portable domain fixtures.
No model/API, no UI or security acceptance. Uses actual Conversation and Planner.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-spoken-plan-") as name:
    work = Path(name)
    prepare(work)
    support = work / "core" / "Support.swift"
    support.write_text(support.read_text().split("package enum Intent {", 1)[0])
    for name in ("Commands", "Conversation", "AgentServiceWriteIngress", "AgentChatCommand", "AgentServiceReadRequest", "AgentMission", "AppCapabilitiesQuery", "AgentMissionModelContract", "ThoughtInbox", "MainRouteCommand", "Planner", "Modules", "ActivityLanguage", "ReadOnlyChecks", "ActionRequest", "ActionResolver", "DayBrief", "AppointmentDraft", "ReceiptGuard", "SimpleTaskCommand", "VoiceRateCommand", "ChatHistoryCommand", "TodoistCommand", "CalendarRead", "CalendarChatRequest", "LocalTaskFollowup"):
        shutil.copyfile(CORE / (name + ".swift"), work / "core" / (name + ".swift"))
    for name in ("SpokenPlanTests", "ActionResolverTests", "LocalDisplayTests", "DayBriefTests", "AppointmentFlowTests", "ReceiptGuardTests", "SimpleTaskVoiceTests", "LocalTaskQueryTests", "LocalTaskFollowupTests"):
        shutil.copyfile(TESTS / (name + ".swift"), work / "tests" / (name + ".swift"))
    subprocess.run(["swift", "test", "--jobs", "3", "--filter", "SpokenPlanTests|ActionResolverTests|LocalDisplayTests|DayBriefTests|AppointmentFlowTests|ReceiptGuardTests|SimpleTaskVoiceTests|LocalTaskQueryTests|LocalTaskFollowupTests", *sys.argv[1:]], cwd=work, check=True)
