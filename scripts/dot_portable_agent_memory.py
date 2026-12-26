#!/usr/bin/env python3
"""Exercise the actual bounded agent memory tool on portable Swift.
No model/embedding requests, native persistence or external accounts.
"""
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import portable_retrieval as portable

if sys.argv[1:] not in ([], ['--disable-sandbox']):
    sys.exit(__doc__)
with tempfile.TemporaryDirectory(prefix='main-agent-memory-') as name:
    work = Path(name)
    portable.prepare(work)
    shutil.copyfile(portable.CORE / 'AgentMemoryTool.swift', work / 'core' / 'AgentMemoryTool.swift')
    shutil.copyfile(portable.TESTS / 'AgentMemoryToolTests.swift', work / 'tests' / 'AgentMemoryToolTests.swift')
    subprocess.run(['swift', 'test', '--jobs', '2', '--filter', 'AgentMemoryToolTests', *sys.argv[1:]], cwd=work, check=True)
