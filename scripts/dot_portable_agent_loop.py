#!/usr/bin/env python3
"""Exercise real typed agent orchestration with fake model/permission/tool
adapters. No provider, user profile, native persistence, or network calls."""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import portable_retrieval as portable

if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix='main-agent-loop-') as name:
    work = Path(name)
    portable.prepare(work)
    for name in ('AgentLoop', 'AgentMemoryTool', 'AgentMissionModelContract', 'ReceiptGuard'):
        shutil.copyfile(portable.CORE / (name + '.swift'), work / 'core' / (name + '.swift'))
    shutil.copyfile(portable.TESTS / 'AgentLoopTests.swift', work / 'tests' / 'AgentLoopTests.swift')
    subprocess.run(['swift', 'test', '--jobs', '2', '--filter', 'AgentLoopTests', *sys.argv[1:]], cwd=work, check=True)
