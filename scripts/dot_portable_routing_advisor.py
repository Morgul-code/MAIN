#!/usr/bin/env python3
"""Offline deterministic routing policy tests, real source, no provider calls."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-routing-advisor-") as name:
    work = Path(name)
    (work / "core").mkdir()
    (work / "tests").mkdir()
    for file in ("ModelRouting", "ModelBudgetLedger", "ModelBudgetAuthority", "ModelRoutingAdvisor", "ModelAutoRoutePolicy", "ModelBudgetPresentation"):
        shutil.copyfile(ROOT / f"app/Sources/MainCore/{file}.swift", work / f"core/{file}.swift")
    for file in ("ModelBudgetRoutingTests", "ModelModuleBudgetTests", "ModelRoutingAdvisorTests", "ModelAutoRoutePolicyTests", "ModelBudgetPresentationTests"):
        shutil.copyfile(ROOT / f"app/Tests/MainCoreTests/{file}.swift", work / f"tests/{file}.swift")
    (work / "Package.swift").write_text("""// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "RoutingAdvisor", targets: [
    .target(name: "MainCore", path: "core"),
    .testTarget(name: "AdvisorTests", dependencies: ["MainCore"], path: "tests")
])
""")
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
