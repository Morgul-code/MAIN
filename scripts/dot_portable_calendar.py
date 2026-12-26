#!/usr/bin/env python3
"""Pure CalendarRead and local booking projection only; no EventKit or profile I/O."""
from pathlib import Path
import shutil, subprocess, sys, tempfile
from portable_retrieval import ROOT, CORE, TESTS, between

if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix='main-calendar-') as name:
    work = Path(name)
    for sub in ('domain', 'core', 'tests'):
        (work/sub).mkdir()
    for file in ('Activities', 'Domain', 'Planning', 'Study', 'GradeForecast'):
        shutil.copyfile(ROOT/'engine'/f'{file}.swift', work/'domain'/f'{file}.swift')
    policy = (ROOT/'engine/Policy.swift').read_text()
    (work/'domain/Support.swift').write_text('import Foundation\n' + between(policy, 'package enum Codec', 'package struct ProfileKeys') + policy[policy.index('extension String {'):])
    for file in ('CalendarRead', 'CalendarLocalCopy', 'CalendarChatRequest', 'CalendarWeekProjection'):
        shutil.copyfile(CORE/f'{file}.swift', work/'core'/f'{file}.swift')
    for file in ('CalendarReadTests', 'CalendarDraftTests', 'CalendarChatRequestTests', 'CalendarWeekProjectionTests'):
        shutil.copyfile(TESTS/f'{file}.swift', work/'tests'/f'{file}.swift')
    (work/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name:"CalendarPortable", targets:[.target(name:"MainDomain",path:"domain"),
    .target(name:"MainCore",dependencies:["MainDomain"],path:"core"),
    .testTarget(name:"PortableTests",dependencies:["MainCore","MainDomain"],path:"tests")])
''')
    subprocess.run(['swift', 'test', '--jobs', '2', *sys.argv[1:]], cwd=work, check=True)
