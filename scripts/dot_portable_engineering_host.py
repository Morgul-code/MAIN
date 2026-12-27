#!/usr/bin/env python3
"""Swift tests of exact dry-run state machine/host with synthetic in-memory repository.
Native encrypted storage and SwiftUI require the macOS suite.
"""
from pathlib import Path
import shutil, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-engineering-host-') as name:
    work=Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    for file in ("EngineeringJob.swift", "EngineeringDryRunHost.swift"):
        shutil.copyfile(ROOT/'app/Sources/MainCore'/file,work/'core'/file)
    for file in ("EngineeringJobTests.swift", "EngineeringDryRunHostTests.swift"):
        shutil.copyfile(ROOT/'app/Tests/MainCoreTests'/file,work/'tests'/file)
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableEngineeringHost", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"EngineeringTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]],cwd=work,check=True)
