#!/usr/bin/env python3
"""Offline tests of typed cloud proposal contract and actual Gemini transport with fake HTTP.
Plan adapter uses native CI tests; no OAuth or CryptoKit in this portable harness.
No macOS UI, Keychain, real server, models, accounts or networks are exercised.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from portable_retrieval import prepare, between, CORE, TESTS

with tempfile.TemporaryDirectory(prefix="main-remote-proposal-") as name:
    work = Path(name)
    prepare(work)
    for path in (work/'tests').glob('*.swift'):
        path.unlink()
    (work/'core/Support.swift').write_text('import Foundation\nimport MainDomain\n')
    for name in ('Commands', 'Conversation', 'AgentChatCommand', 'AgentServiceWriteIngress', 'AgentServiceReadRequest', 'ThoughtInbox', 'MainRouteCommand', 'Planner', 'Modules', 'ActivityLanguage',
                 'ReadOnlyChecks', 'ActionRequest', 'ActionResolver', 'DayBrief',
                 'AppointmentDraft', 'ReceiptGuard', 'PersonalContext', 'History', 'TemporaryDialogue',
                 'AgentServiceRead', 'GmailReader', 'GmailDraftWriter', 'GmailDisplay', 'TodoistReader', 'GeminiProbe', 'Candidates', 'SimpleTaskCommand', 'VoiceRateCommand', 'ChatHistoryCommand', 'TodoistCommand', 'CalendarRead', 'CalendarChatRequest'):
        shutil.copyfile(CORE/(name+'.swift'), work/'core'/(name+'.swift'))
    # M6.0 adds these dependencies to Conversation and LocalProvider.
    for name in ('AgentMission', 'AgentMissionModelContract', 'AgentMemoryTool', 'AgentLoop', 'AgentRemoteProposal', 'AppCapabilitiesQuery'):
        if (CORE/(name+'.swift')).exists():
            shutil.copyfile(CORE/(name+'.swift'), work/'core'/(name+'.swift'))
    (work/'core/Dialogue.swift').write_text('import MainDomain\n' + (CORE/'Dialogue.swift').read_text())
    (work/'core/LocalProvider.swift').write_text('import FoundationNetworking\n' + (CORE/'LocalProvider.swift').read_text())
    (work/'core/TodoistReader.swift').write_text('import FoundationNetworking\n' + (CORE/'TodoistReader.swift').read_text())
    (work/'core/MemorySearch.swift').write_text((CORE/'MemorySearch.swift').read_text().replace('import Accelerate','import FoundationNetworking'))
    (work/'core/Attachment.swift').write_text('import Foundation\n' + between((CORE/'Attachment.swift').read_text(), 'package enum AttachmentIssue:', '    package static func read(') + '}\n')
    receipt = between((CORE/'Workspace.swift').read_text(), 'package enum Delivery:', 'package struct PendingWrite:')
    transport = between((CORE/'Transport.swift').read_text(), 'struct Reply', 'private final class NoRedirect:')
    (work/'core/OfflineAdapters.swift').write_text('''import Foundation
import FoundationNetworking
import MainDomain
''' + receipt + transport + '''
enum vDSP {
    static func dot(_ a: [Float], _ b: [Float]) -> Float { zip(a,b).reduce(0) { $0 + $1.0 * $1.1 } }
}
@MainActor final class PlanProvider: AIProvider {
    var capabilities: Capabilities { .init(mode: .cloud, model: "", problem: .denied) }
    var audience: String? { nil }
    var sessionID: UUID? { nil }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws { throw Failure.denied }
    func extract(_ source: String, emit: @escaping Emit) async throws { throw Failure.denied }
}
@MainActor final class HTTP: Transport {
    init(local: Bool = false) {}
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
''')
    shutil.copyfile(TESTS/'AgentRemoteProposalTests.swift', work/'tests/AgentRemoteProposalTests.swift')
    subprocess.run(['swift','test','--jobs','3','--filter','AgentRemoteProposalTests',*sys.argv[1:]], cwd=work, check=True)
