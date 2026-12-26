import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class TemporaryProvider: AIProvider {
    var model = "Synthetic local A"
    var response = "Ordinary synthetic reply"
    var failed = false
    var requests = 0
    var capabilities: Capabilities { .init(mode: .local, model: model, problem: nil) }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests += 1
        emit(response)
        if failed { throw Failure.offline }
    }
}

@MainActor struct TemporaryDialogueTests {
    @Test func switchesRestoreOrdinaryReplyAndDraftWithoutModelOrProtectedTurn() async throws {
        let provider = TemporaryProvider(), chat = Dialogue(provider), profile = UUID()
        let now = Date(), first = chat.conversationID
        chat.draft = "Synthetic question one"
        await chat.send()?.value
        chat.localReply("Local request", "Confidential synthetic card")
        chat.draft = "Unsent draft one"
        let parked = chat.parkCurrent(profile: profile, confidential: false, now: now)
        #expect(parked.retained && parked.omitted == 1 && !parked.blocked)
        #expect(parked.notice?.contains("Защищённые") == true)
        chat.startNextChat()
        #expect(chat.conversationID != first && chat.exchanges.isEmpty && !chat.hasDraft)
        let entry = try #require(chat.temporaryChats(profile: profile, now: now).first)
        #expect(entry.id == first && entry.hasDraft && entry.expires == now.addingTimeInterval(900))
        #expect(!entry.matches("Confidential synthetic card") && !entry.matches("Unsent draft one"))
        chat.draft = "Unsent draft two"
        let second = chat.conversationID
        let other = chat.parkCurrent(profile: profile, confidential: false, preserving: first, now: now.addingTimeInterval(1))
        #expect(other.retained && other.notice == nil)
        #expect(chat.resumeTemporary(first, profile: profile, confidential: false, now: now.addingTimeInterval(2)))
        #expect(chat.draft == "Unsent draft one" && chat.exchanges.count == 1)
        #expect(chat.transcript.contains("Ordinary synthetic reply") && !chat.transcript.contains("Confidential synthetic card"))
        #expect(provider.requests == 1 && chat.ordinaryContext().count == 2)
        #expect(chat.parkCurrent(profile: profile, confidential: false, preserving: second, now: now.addingTimeInterval(3)).retained)
        #expect(chat.resumeTemporary(second, profile: profile, confidential: false, now: now.addingTimeInterval(4)))
        #expect(chat.draft == "Unsent draft two" && chat.exchanges.isEmpty && provider.requests == 1)
    }

    @Test func expirationProfileModelPrivateAndResetFailClosed() throws {
        let provider = TemporaryProvider(), chat = Dialogue(provider), profile = UUID()
        let now = Date()
        chat.draft = "Draft A"
        let id = chat.conversationID
        #expect(chat.parkCurrent(profile: profile, confidential: true, now: now).blocked)
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.startNextChat()
        #expect(chat.temporaryChats(profile: UUID(), now: now).isEmpty)
        #expect(!chat.resumeTemporary(id, profile: profile, confidential: true, now: now))
        provider.model = "Synthetic local B"
        #expect(chat.temporaryChats(profile: profile, now: now).isEmpty)
        #expect(!chat.resumeTemporary(id, profile: profile, confidential: false, now: now))
        provider.model = "Synthetic local A"
        #expect(chat.temporaryChats(profile: profile, now: now).isEmpty)
        chat.draft = "Draft expiry"
        let expires = chat.conversationID
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.startNextChat()
        #expect(chat.temporaryChats(profile: profile, now: now.addingTimeInterval(899)).count == 1)
        #expect(!chat.resumeTemporary(expires, profile: profile, confidential: false, now: now.addingTimeInterval(900)))
        chat.draft = "Draft reset"
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.reset(to: TemporaryProvider())
        #expect(chat.temporaryChats(profile: profile, now: now).isEmpty)
    }

    @Test func capsAndBlockedOversizedDraft() throws {
        let chat = Dialogue(TemporaryProvider()), profile = UUID(), now = Date()
        var first: UUID?
        for i in 0..<10 {
            chat.draft = "Draft \(i)"
            if i == 0 { first = chat.conversationID }
            let parked = chat.parkCurrent(profile: profile, confidential: false, now: now.addingTimeInterval(Double(i)))
            #expect(parked.retained)
            if i >= TemporaryDialogue.countLimit { #expect(parked.evicted == 1 && parked.notice != nil) }
            chat.startNextChat()
        }
        let visible = chat.temporaryChats(profile: profile, now: now.addingTimeInterval(10))
        #expect(visible.count == TemporaryDialogue.countLimit && !visible.contains(where: { $0.id == first }))
        chat.draft = String(repeating: "a", count: TemporaryDialogue.perChatBytes + 1)
        let blocked = chat.parkCurrent(profile: profile, confidential: false, now: now.addingTimeInterval(11))
        #expect(blocked.blocked && chat.hasDraft)
        chat.draft = ""
    }

    @Test func failureDraftAndPartialReplyRestoreButDoNotReplay() async throws {
        let provider = TemporaryProvider(), chat = Dialogue(provider), profile = UUID(), now = Date()
        provider.failed = true; provider.response = "Partial reply"
        chat.draft = "Ordinary request"
        await chat.send()?.value
        #expect(chat.exchanges.last?.state == .failed(.offline) && chat.hasDraft)
        let original = chat.conversationID
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.startNextChat()
        #expect(chat.resumeTemporary(original, profile: profile, confidential: false, now: now.addingTimeInterval(20)))
        #expect(chat.exchanges.last?.state == .failed(.offline) && chat.draft == "Ordinary request")
        #expect(chat.transcript.contains("Partial reply") && chat.ordinaryContext().isEmpty)
    }

    @Test func geminiCredentialSessionChangeCannotRecoverEarlierDraft() throws {
        let provider = GeminiChatProvider(), chat = Dialogue(provider), profile = UUID(), now = Date()
        try provider.configure(key: "synthetic-test-one")
        chat.draft = "First synthetic draft"
        let first = chat.conversationID
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.startNextChat()
        try provider.configure(key: "synthetic-test-two")
        #expect(chat.temporaryChats(profile: profile, now: now).isEmpty)
        #expect(!chat.resumeTemporary(first, profile: profile, confidential: false, now: now))
        #expect(!chat.hasDraft)
    }
    private struct ArchiveFixture: Encodable {
        let id: UUID
        let saved: Date
        let messages: [SavedDialogue.Pair]
        let mode: String
        let audience: String? = nil
        let title: String? = nil
    }

    @Test func preservesOnlyPreviouslyArchivedDisplayRowsOnDiskNotInCache() async throws {
        let chat = Dialogue(TemporaryProvider()), profile = UUID(), now = Date()
        for question in ["Synthetic A", "Synthetic B"] {
            chat.draft = question; await chat.send()?.value
        }
        let priorOrdinary = SavedDialogue.stored(chat, confidential: false)
        let persisted = SavedDialogue.Pair(id: UUID(), question: "Old local command", answer: "Previously archived local receipt label", localOnly: true)
        let old = try JSONDecoder().decode(SavedDialogue.self, from: JSONEncoder().encode(ArchiveFixture(
            id: chat.conversationID, saved: now, messages: [priorOrdinary[0], persisted, priorOrdinary[1]], mode: Mode.local.rawValue)))
        let id = chat.conversationID
        #expect(chat.parkCurrent(profile: profile, confidential: false, now: now).retained)
        chat.startNextChat()
        #expect(chat.resumeTemporary(id, profile: profile, confidential: false, now: now.addingTimeInterval(1)))
        #expect(chat.restoredTemporary && !chat.transcript.contains(persisted.answer))
        chat.draft = "Synthetic C"; await chat.send()?.value
        let next = try SavedDialogue(dialogue: chat, confidential: false, now: now.addingTimeInterval(2), id: id)
        let merged = next.preservingArchivedLocalOnly(from: old)
        #expect(merged.messages.map(\.question) == ["Synthetic A", persisted.question, "Synthetic B", "Synthetic C"])
        #expect(merged.messages[1] == persisted && chat.ordinaryContext().allSatisfy { !$0.content.contains(persisted.answer) })
        // Already merged pairs are not duplicated on another autosave.
        #expect(merged.preservingArchivedLocalOnly(from: old).messages == merged.messages)
        let unrelated = try SavedDialogue(dialogue: chat, confidential: false, now: now, id: UUID())
        #expect(unrelated.preservingArchivedLocalOnly(from: old).messages == unrelated.messages)
    }

}
