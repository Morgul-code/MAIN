import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor DialogueObservationOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}
@MainActor private final class DialogueObservationLocalFixture: AIProvider {
    var capabilities: Capabilities { .init(mode: .local, model: "fixture-local", problem: nil) }
    var requests = 0
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws { requests += 1; throw Failure.denied }
}
@MainActor struct DialogueObservationWorkspaceTests {
    private struct ArchiveFixture: Encodable {
        let id: UUID
        let saved: Date
        let messages: [SavedDialogue.Pair]
        let mode: String
        let audience: String?
    }
    @Test func actualArchiveProjectionExcludesMixedOrCloudRowsWithoutText() throws {
        let now = Date()
        let ordinary = SavedDialogue.Pair(id: UUID(), question: "fixture-private-question", answer: "fixture-private-answer")
        let receipt = SavedDialogue.Pair(id: UUID(), question: "fixture-private-receipt", answer: "fixture-receipt-answer", localOnly: true)
        func entry(_ mode: Mode, rows: [SavedDialogue.Pair], audience: String? = nil) throws -> SavedDialogue {
            try JSONDecoder().decode(SavedDialogue.self, from: JSONEncoder().encode(ArchiveFixture(
                id: UUID(), saved: now, messages: rows, mode: mode.rawValue, audience: audience)))
        }
        let good = try entry(.local, rows: [ordinary])
        let mixed = try entry(.local, rows: [ordinary, receipt])
        let cloud = try entry(.gemini, rows: [ordinary])
        let registered = try entry(.local, rows: [ordinary], audience: "fixture-audience")
        let descriptors = [good, mixed, cloud, registered].map(\.dialogueObservationMetadata)
        #expect(try DialogueObservationPolicy.eligible(descriptors, now: now).map(\.archiveID) == [good.id])
        let dir = URL.temporaryDirectory.appendingPathComponent("main-dialogue-projection-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = try LocalObservationHost(directory: dir, keys: ProfileKeys())
        let events = try host.projectDialogue(descriptors, now: now)
        #expect(events.count == 1 && events.first?.kind == .dialogue)
        let text = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!text.contains("fixture-") && !text.contains(good.id.uuidString) && !text.contains(ordinary.id.uuidString))
    }
    @Test func explicitOptInDedupAckRevokeMissingRowsRestartAndProfileScope() async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent("main-dialogue-observe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keys = ProfileKeys(), server = DialogueObservationOffline(), now = Date()
        let path = dir.appendingPathComponent("owner")
        let space = try Workspace(directory: path, keys: keys, server: server)
        let provider = DialogueObservationLocalFixture(), chat = Dialogue(provider)
        let archiveID = UUID()
        try chat.restorePlainSession(id: archiveID, draft: "", rows: [("fixture-secret-question", "fixture-secret-answer")])
        #expect(throws: DomainError.forbidden) { try space.archive(chat, confidential: true, now: now) }
        try space.archive(chat, confidential: false, now: now)
        let pairID = try #require(space.history(for: chat, confidential: false, now: now).first?.messages.first?.id)
        let disabled = try await space.dialogueObservationPage(confidential: false, now: now)
        #expect(disabled.entries.isEmpty && disabled.status.health == .disabled)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshDialogueObservation(confidential: false, now: now)
        }
        try await space.enableDialogueObservation(confidential: false)
        let first = try await space.refreshDialogueObservation(confidential: false, now: now)
        #expect(first.accepted == 1 && first.pending == 1)
        let original = try await space.dialogueObservationPage(confidential: false, now: now)
        let event = try #require(original.pending.first?.event)
        let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        #expect(!encoded.contains("fixture-") && !encoded.contains(archiveID.uuidString) && !encoded.contains(pairID.uuidString))
        try await space.acknowledgeDialogueObservation([event.id], page: original, confidential: false, now: now)
        let repeated = try await space.refreshDialogueObservation(confidential: false, now: now)
        #expect(repeated.duplicates == 1 && repeated.pending == 0)
        let reopened = try Workspace(directory: path, keys: keys, server: server)
        let resumed = try await reopened.dialogueObservationPage(confidential: false, now: now)
        #expect(resumed.pending.isEmpty && resumed.entries.first?.event.id == event.id)
        await #expect(throws: ObservationIssue.denied) {
            try await reopened.acknowledgeDialogueObservation([event.id], page: original, confidential: false, now: now)
        }
        let other = try Workspace(directory: dir.appendingPathComponent("other"), keys: ProfileKeys(), server: server)
        let isolated = try await other.dialogueObservationPage(confidential: false, now: now)
        #expect(isolated.entries.isEmpty && isolated.status.health == .disabled)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await reopened.dialogueObservationPage(confidential: true, now: now)
        }
        try await reopened.disableDialogueObservation(confidential: false)
        try await reopened.enableDialogueObservation(confidential: false)
        _ = try await reopened.refreshDialogueObservation(confidential: false, now: now)
        let oldGrantPage = try await reopened.dialogueObservationPage(confidential: false, now: now)
        try await reopened.disableDialogueObservation(confidential: false)
        try await reopened.enableDialogueObservation(confidential: false)
        _ = try await reopened.refreshDialogueObservation(confidential: false, now: now)
        await #expect(throws: ObservationIssue.staleGrant) {
            try await reopened.acknowledgeDialogueObservation([event.id], page: oldGrantPage, confidential: false, now: now)
        }
        let beforeDelete = try await reopened.dialogueObservationPage(confidential: false, now: now)
        try reopened.removeDialogue(archiveID, chat: chat, confidential: false, now: now)
        #expect(!reopened.dialogueObservationCurrent(beforeDelete, confidential: false))
        let missing = try await reopened.dialogueObservationPage(confidential: false, now: now)
        #expect(missing.entries.isEmpty)
        _ = try await reopened.refreshDialogueObservation(confidential: false, now: now)
        let empty = try await reopened.dialogueObservationPage(confidential: false, now: now)
        #expect(empty.entries.isEmpty)
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await space.dialogueObservationPage(confidential: false, now: now)
        }
        var denied = Grants(); denied.blockedContext = [.finance]
        try reopened.allow(denied)
        let forbidden = try await reopened.dialogueObservationPage(confidential: false, now: now)
        #expect(!forbidden.allowed && forbidden.entries.isEmpty)
        try await reopened.disableDialogueObservation(confidential: false)
        #expect(await server.count() == 0 && provider.requests == 0)
    }
}
