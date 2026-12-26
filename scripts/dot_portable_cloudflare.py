#!/usr/bin/env python3
"""Pure Cloudflare request/flow tests, no keys, network or live inference."""
from pathlib import Path
import shutil, subprocess, sys, tempfile

root = Path(__file__).resolve().parents[1]
if sys.argv[1:] not in ([], ["--disable-sandbox"]):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix="main-cloudflare-contract-") as name:
    work = Path(name)
    (work / "Sources/MainCore").mkdir(parents=True)
    (work / "Tests/MainCoreTests").mkdir(parents=True)
    shutil.copyfile(root / "app/Sources/MainCore/AgentMissionModelContract.swift", work / "Sources/MainCore/AgentMissionModelContract.swift")
    shutil.copyfile(root / "app/Sources/MainCore/CloudflarePreview.swift", work / "Sources/MainCore/CloudflarePreview.swift")
    shutil.copyfile(root / "app/Tests/MainCoreTests/CloudflarePreviewTests.swift", work / "Tests/MainCoreTests/CloudflarePreviewTests.swift")
    (work / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"CloudflarePortable", targets:[.target(name:"MainCore"), .testTarget(name:"MainCoreTests", dependencies:["MainCore"])])
''')
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
