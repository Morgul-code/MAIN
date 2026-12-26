#!/usr/bin/env python3
"""Offline Swift tests of typed engineering planner and checkpoint contract.
No executor, shell, actual project files, credential, provider or external service.
"""
from pathlib import Path
import shutil, subprocess, sys, tempfile
ROOT=Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='main-engineering-') as name:
    work=Path(name)
    (work/'core').mkdir(); (work/'tests').mkdir()
    shutil.copyfile(ROOT/'app/Sources/MainCore/EngineeringJob.swift',work/'core/EngineeringJob.swift')
    shutil.copyfile(ROOT/'app/Tests/MainCoreTests/EngineeringJobTests.swift',work/'tests/EngineeringJobTests.swift')
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"PortableEngineering", targets:[.target(name:"MainCore",path:"core"),
 .testTarget(name:"EngineeringTests",dependencies:["MainCore"],path:"tests")])
''')
    subprocess.run(['swift','test','--jobs','2',*sys.argv[1:]],cwd=work,check=True)
