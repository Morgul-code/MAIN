#!/usr/bin/env python3
"""Todoist read/write API contracts and time conversion; no real service or token."""
from pathlib import Path
import tempfile, shutil, subprocess, sys
from portable_retrieval import prepare, CORE, TESTS, between
with tempfile.TemporaryDirectory(prefix="main-todoist-") as name:
    work = Path(name)
    prepare(work)
    s=(CORE/"TodoistReader.swift").read_text()
    (work/"core"/"TodoistReader.swift").write_text("import FoundationNetworking\n"+s)
    dialogue=(CORE/"Dialogue.swift").read_text()
    transport=(CORE/"Transport.swift").read_text()
    (work/"core"/"TodoistTransport.swift").write_text("import Foundation\nimport FoundationNetworking\n" +
        between(dialogue,"package enum Failure:", "package struct Turn:") +
        between(transport,"struct Reply", "private final class NoRedirect:") +
        """
@MainActor final class HTTP: Transport {
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
""")
    for filename in ("TodoistCommand.swift","TodoistWriter.swift"):
        shutil.copyfile(CORE/filename,work/"core"/filename)
    for filename in ("TodoistReaderTests.swift","TodoistWriterTests.swift"):
        shutil.copyfile(TESTS/filename,work/"tests"/filename)
    subprocess.run(["swift","test","--jobs","3","--filter","Todoist(Reader|Writer)Tests",*sys.argv[1:]],cwd=work,check=True)
