#!/usr/bin/env python3
"""Exercise real MorningBriefing pure Swift projection on Linux. No connectors,
accounts, paid providers or user data. Workspace persistence/native UI excluded.
"""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import portable_retrieval as portable

if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix='main-briefing-') as name:
    work = Path(name)
    portable.prepare(work)
    for name in ('Planner', 'MorningBriefing'):
        shutil.copyfile(portable.CORE / (name + '.swift'), work / 'core' / (name + '.swift'))
    shutil.copyfile(portable.TESTS / 'MorningBriefingTests.swift', work / 'tests' / 'MorningBriefingTests.swift')
    subprocess.run(['swift', 'test', '--jobs', '2', '--filter', 'MorningBriefingTests', *sys.argv[1:]], cwd=work, check=True)
