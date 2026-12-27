import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class BoundRouterHistoryFixture: AIProvider {
    var model = "fixture/alpha:free"
    var owner: String
    var isolatedSessionID: UUID? = UUID()
    var isolatedArchiveAudience: String? { owner }
    var capabilities: Capabilities { .init(mode: .openrouter, model: model, problem: nil) }
    var sent: [[Turn]] = []
    init(owner: String = "fixture-key-audience") { self.owner = owner }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        sent.append(messages)
        emit("Fixture ordinary response")
    }
}

@MainActor struct OpenRouterHistoryBindingTests {
    @Test func sameCredentialDifferentModelNeverResumesOrSendsPreviousHistory() async throws {
        let provider = BoundRouterHistoryFixture(), chat = Dialogue(provider)
        chat.draft = "Fixture marker from model alpha"
        await chat.send()?.value
        let now = Date(), entry = try SavedDialogue(dialogue: chat, confidential: false, now: now)
        #expect(entry.boundOpenRouterModelID == provider.model && entry.canResume(with: chat))
        provider.model = "fixture/beta:free"
        chat.draft = "Independent fixture beta"
        #expect(!entry.canResume(with: chat))
        #expect(throws: Failure.denied) { try chat.resume(entry, now: now) }
        #expect(chat.draft == "Independent fixture beta")
        await chat.send()?.value
        #expect(provider.sent.count == 2)
        #expect(provider.sent.last?.contains(where: { $0.content.contains("marker from model alpha") }) == false)
        let beta = try SavedDialogue(dialogue: chat, confidential: false, now: now)
        #expect(beta.boundOpenRouterModelID == "fixture/beta:free" && beta.messages.count == 1)
        let same = BoundRouterHistoryFixture(), reopened = Dialogue(same)
        try reopened.resume(entry, now: now)
        #expect(reopened.transcript.contains("marker from model alpha") && same.sent.isEmpty)
        let other = Dialogue(BoundRouterHistoryFixture(owner: "different-fixture-audience"))
        #expect(throws: Failure.denied) { try other.resume(entry, now: now) }
    }

    @Test func explicitModelSwitchKeepsIndependentTemporaryDraftsWithinSameKeyOnly() async throws {
        let provider = BoundRouterHistoryFixture(), chat = Dialogue(provider)
        let profile = UUID(), alpha = provider.model, beta = "fixture/beta:free"
        chat.draft = "Fixture A conversation"
        await chat.send()?.value
        chat.draft = "Draft A"
        let aID = chat.conversationID
        let first = try chat.switchOpenRouterModel(to: beta, profile: profile, confidential: false, archived: [], select: { provider.model = beta })
        #expect(!first.blocked && first.retained && chat.exchanges.isEmpty && !chat.hasDraft)
        #expect(chat.temporaryChats(profile: profile).isEmpty && chat.hasOpenRouterTemporaryChats(profile: profile))
        chat.draft = "Fixture B conversation"
        await chat.send()?.value
        chat.draft = "Draft B"
        let bID = chat.conversationID
        let second = try chat.switchOpenRouterModel(to: alpha, profile: profile, confidential: false, archived: [], select: { provider.model = alpha })
        #expect(!second.blocked && chat.conversationID == aID && chat.draft == "Draft A")
        #expect(chat.transcript.contains("Fixture A conversation") && !chat.transcript.contains("Fixture B conversation"))
        #expect(!chat.resumeTemporary(bID, profile: profile, confidential: false))
        #expect(chat.temporaryChats(profile: UUID()).isEmpty)
        let third = try chat.switchOpenRouterModel(to: beta, profile: profile, confidential: false, archived: [], select: { provider.model = beta })
        #expect(!third.blocked && chat.conversationID == bID && chat.draft == "Draft B")
        #expect(chat.transcript.contains("Fixture B conversation") && !chat.transcript.contains("Fixture A conversation"))
        #expect(provider.sent.count == 2 && !provider.sent[1].contains(where: { $0.content.contains("Fixture A conversation") }))
        provider.owner = "other-credential"
        provider.isolatedSessionID = UUID()
        #expect(!chat.hasOpenRouterTemporaryChats(profile: profile))
        #expect(!chat.resumeTemporary(aID, profile: profile, confidential: false))
    }

    @Test func modelSwitchPreservesUnboundDraftAndNeverEvictsOtherDrafts() throws {
        let provider = BoundRouterHistoryFixture(), chat = Dialogue(provider), profile = UUID()
        let alpha = provider.model, beta = "fixture/beta:free"
        provider.model = ""
        chat.localReply("Local fixture command", "Local-only fixture display")
        chat.draft = "Unsent before selecting a model"
        let first = try chat.switchOpenRouterModel(to: alpha, profile: profile, confidential: false, archived: [], select: { provider.model = alpha })
        #expect(!first.blocked && chat.draft == "Unsent before selecting a model" && chat.exchanges.last?.localOperation == true)
        chat.reset()
        for i in 0..<8 {
            chat.draft = "Retained draft " + String(i)
            #expect(chat.parkCurrent(profile: profile, confidential: false).retained)
            chat.startNextChat()
        }
        chat.draft = "Current draft that must not be lost"
        let denied = try chat.switchOpenRouterModel(to: beta, profile: profile, confidential: false, archived: [], select: { provider.model = beta })
        #expect(denied.blocked && provider.model == alpha && chat.draft == "Current draft that must not be lost")
        #expect(chat.temporaryChats(profile: profile).count == 8 && provider.sent.isEmpty)
    }

    @Test func legacyUnanimousModelLabelsMigrateButAmbiguousArchiveIsReadOnly() async throws {
        let provider = BoundRouterHistoryFixture(), chat = Dialogue(provider)
        for text in ["Fixture question one", "Fixture question two"] {
            chat.draft = text; await chat.send()?.value
        }
        let now = Date(), entry = try SavedDialogue(dialogue: chat, confidential: false, now: now)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        object.removeValue(forKey: "routerModelID")
        let legacy = try JSONDecoder().decode(SavedDialogue.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.boundOpenRouterModelID == provider.model && legacy.canResume(with: chat))
        var rows = try #require(object["messages"] as? [[String:Any]])
        rows[1]["modelLabel"] = "fixture/beta:free"
        object["messages"] = rows
        let ambiguous = try JSONDecoder().decode(SavedDialogue.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(ambiguous.boundOpenRouterModelID == nil && !ambiguous.canResume(with: chat))
        #expect(ambiguous.messages.count == 2 && ambiguous.displayTitle.contains("Fixture"))
        #expect(throws: Failure.denied) { try chat.resume(ambiguous, now: now) }
    }
}
