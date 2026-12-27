#!/usr/bin/env python3
"""Actual Dialogue, Gemini prepare and history; synthetic mock HTTP; no native image or security acceptance."""
from pathlib import Path
import tempfile, shutil, subprocess, sys
from portable_retrieval import prepare, CORE, TESTS, between
with tempfile.TemporaryDirectory(prefix="main-chat-continuity-") as name:
    work = Path(name)
    prepare(work)
    for path in (work/"tests").glob("*.swift"): path.unlink()
    support = work/"core"/"Support.swift"
    support.unlink()
    for n in ("Commands","Conversation", "AgentServiceWriteIngress", "AgentChatCommand", "AgentServiceReadRequest", "AgentMission", "AppCapabilitiesQuery", "AgentMissionModelContract", "ThoughtInbox", "MainRouteCommand","Planner","Modules","ActivityLanguage","ReadOnlyChecks","ActionRequest","ActionResolver","DayBrief","AppointmentDraft","ReceiptGuard","SimpleTaskCommand","VoiceRateCommand", "ChatHistoryCommand", "TodoistCommand", "CalendarRead", "CalendarChatRequest","Dialogue","TemporaryDialogue","PersonalContext","History","GeminiProbe"):
        source = (CORE/(n+".swift")).read_text()
        if n == "Dialogue": source = "import MainDomain\n"+source
        if n == "GeminiProbe": source = "import FoundationNetworking\n"+source
        (work/"core"/(n+".swift")).write_text(source)
    receipt = between((CORE/"Workspace.swift").read_text(), "package enum Delivery:", "package struct PendingWrite:")
    transport = between((CORE/"Transport.swift").read_text(), "struct Reply", "private final class NoRedirect:")
    (work/"core"/"ContinuityAdapters.swift").write_text("import Foundation\nimport FoundationNetworking\nimport MainDomain\n"+receipt+transport+'''
@MainActor final class HTTP: Transport {
    init(local: Bool = false) {}
    func fetch(_ request: URLRequest) async throws -> Reply { throw Failure.denied }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
}
@MainActor final class PlanProvider: AIProvider {
    var capabilities: Capabilities { .init(mode: .cloud, model: "", problem: .denied) }
    var audience: String? { nil }
    var sessionID: UUID? { nil }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws { throw Failure.denied }
}
package enum AttachmentIssue: String, Error { case unsupported }
package struct Attachment: Equatable, Sendable, Codable {
    let image: Data? = nil
    let text: String? = nil
    let preview: Data? = nil
    var archived: Self { self }
    static func check(_ files: [Self], for mode: Mode? = nil, question: String = "") -> AttachmentIssue? { files.isEmpty ? nil : .unsupported }
    static func suspect(_ text: String) -> Bool { false }
}
''')
    shutil.copyfile(TESTS/"ChatContinuityTests.swift",work/"tests"/"ChatContinuityTests.swift")
    shutil.copyfile(TESTS/"TemporaryDialogueTests.swift",work/"tests"/"TemporaryDialogueTests.swift")
    shutil.copyfile(TESTS/"OpenRouterHistoryBindingTests.swift",work/"tests"/"OpenRouterHistoryBindingTests.swift")
    subprocess.run(["swift","test","--jobs","3","--filter","ChatContinuityTests|TemporaryDialogueTests|OpenRouterHistoryBindingTests",*sys.argv[1:]],cwd=work,check=True)
