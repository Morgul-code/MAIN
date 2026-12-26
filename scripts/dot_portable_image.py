#!/usr/bin/env python3
"""Pure local image command/flow tests, no model, PNG rendering or external process."""
from pathlib import Path
import shutil, subprocess, sys, tempfile

root = Path(__file__).resolve().parents[1]
if sys.argv[1:] not in ([], ["--disable-sandbox"]):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix="main-image-contract-") as name:
    work = Path(name)
    (work / "Sources/MainCore").mkdir(parents=True)
    (work / "Tests/MainCoreTests").mkdir(parents=True)
    shutil.copyfile(root / "app/Sources/MainCore/LocalImageContract.swift", work / "Sources/MainCore/LocalImageContract.swift")
    shutil.copyfile(root / "app/Tests/MainCoreTests/LocalImageContractTests.swift", work / "Tests/MainCoreTests/LocalImageContractTests.swift")
    (work / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"LocalImagePortable", targets:[.target(name:"MainCore"), .testTarget(name:"MainCoreTests", dependencies:["MainCore"])])
''')
    subprocess.run(["swift", "test", "--jobs", "2", *sys.argv[1:]], cwd=work, check=True)
