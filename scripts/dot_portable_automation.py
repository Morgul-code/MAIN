#!/usr/bin/env python3
"""Offline scheduler and read-only reports with synthetic fixtures.
Uses actual schedule, reports and agenda arithmetic; no networking or profile.
"""
from pathlib import Path
import tempfile, shutil, subprocess, sys
from portable_retrieval import prepare, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-automation-") as name:
    work = Path(name)
    prepare(work)
    for filename in ("Planner.swift", "DayBrief.swift", "LocalAutomationSchedule.swift", "LocalAutomationReports.swift"):
        shutil.copyfile(CORE/filename, work/"core"/filename)
    for filename in ("LocalAutomationScheduleTests.swift", "LocalAutomationReportTests.swift"):
        shutil.copyfile(TESTS/filename, work/"tests"/filename)
    subprocess.run(["swift","test","--jobs","3","--filter","LocalAutomation(Schedule|Report)Tests",*sys.argv[1:]], cwd=work, check=True)
