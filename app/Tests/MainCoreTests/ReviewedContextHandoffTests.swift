import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor private final class ReviewedContextMock: AIProvider {
    var capabilities: Capabilities
    var modelID: String?
    var reviewedModelIdentity: String { modelID ?? capabilities.model }
    var isolatedSessionID: UUID? = UUID()
    var isolatedArchiveAudience: String? = String(repeating: "a", count: 64)
    var requests: [[Turn]] = []
    init(_ mode: Mode) { capabilities = .init(mode: mode, model: mode == .openrouter ? "owner/model:free" : "test", problem: nil) }
    func stream(_ messages: [Turn], emit: @escaping Emit) async throws {
        requests.append(messages); emit("Синтетический ответ.")
    }
}

@MainActor struct ReviewedContextHandoffTests {
    private let account = String(repeating: "a", count: 64)

    @Test func onlyCurrentExactAudienceOrdinaryFactsAndVisibleRows() throws {
        let f = Examples()
        let provider = ReviewedContextMock(.cloud)
        let chat = Dialogue(provider)
        let scope = try #require(chat.reviewedContextScope(profile: UUID()))
        func fact(_ text: String) -> Draft {
            var d = Draft(text)
            d.observed = f.now.addingTimeInterval(-60)
            d.audience = account
            d.source = "Synthetic raw provenance never export"
            return d
        }
        let good = fact("Синтетический проект Альфа")
        var device = fact("Синтетический проект Бета")
        device.audience = nil; device.sensitivity = .device
        var sensitive = fact("Синтетический проект Гамма")
        sensitive.audience = nil; sensitive.sensitivity = .sensitive
        var noGrant = fact("Синтетический проект Дельта")
        noGrant.audience = nil
        var wrong = fact("Синтетический проект Эпсилон")
        wrong.audience = String(repeating: "b", count: 64)
        var stale = fact("Синтетический проект Дзета")
        stale.review = f.now.addingTimeInterval(-1)
        var blocked = fact("Синтетический проект Эта")
        blocked.category = .projects
        let rows = try f.snapshot([good, device, sensitive, noGrant, wrong, stale, blocked]).records
        let owner = try #require(rows.first?.owner)
        var grants = Grants()
        grants.blockedContext = [.projects]
        func search(_ source: [Record] = rows, queued: Set<UUID> = [], permission: Grants? = nil,
                    destination: ReviewedContextScope? = nil, connected: Bool = true) -> [ReviewedContextCandidate] {
            ReviewedContextHandoff.candidates(records: source, owner: owner, queued: queued,
                grants: permission ?? grants, connected: connected, scope: destination ?? scope,
                query: "проект", now: f.now)
        }
        let visible = search()
        #expect(visible.map(\.text) == [good.text])
        let preview = try ReviewedContextHandoff.prepare(scope: scope, query: "проект", selected: visible,
            visible: visible, summary: "", question: "Как подойти к задаче?", generation: 1, now: f.now)
        #expect(preview.payload.contains(good.text))
        #expect(!preview.payload.contains(good.source) && !preview.payload.contains(account) && !preview.payload.contains(rows[0].id.uuidString))
        #expect(search(queued: [visible[0].id]).isEmpty)
        #expect(search(connected: false).isEmpty)
        #expect(search(permission: Grants(memory: false)).isEmpty)
        var revoked = rows
        revoked[0].clearRestoredPermissions()
        #expect(search(revoked).isEmpty)
        let isolated = try #require(Dialogue(ReviewedContextMock(.openrouter)).reviewedContextScope(profile: scope.profile))
        #expect(search(destination: isolated).isEmpty)
        #expect(!ReviewedContextHandoff.stillValid(preview, scope: scope, visible: search(revoked), generation: 1, now: f.now))
        #expect(!ReviewedContextHandoff.stillValid(preview, scope: scope, visible: visible, generation: 2, now: f.now))
        #expect(!ReviewedContextHandoff.stillValid(preview, scope: isolated, visible: visible, generation: 1, now: f.now))
        #expect(!ReviewedContextHandoff.stillValid(preview, scope: scope, visible: visible, generation: 1, now: f.now.addingTimeInterval(121)))
        #expect(ReviewedContextHandoff.stillValid(preview, scope: scope, visible: visible, generation: 1, now: f.now))
        #expect(throws: ReviewedContextError.invalid) {
            _ = try ReviewedContextHandoff.prepare(scope: scope, query: "проект", selected: visible,
                visible: [], summary: "", question: "Вопрос", generation: 1, now: f.now)
        }
        let tooMany = (1...4).map { ReviewedContextCandidate(id: UUID(), text: "Fact \($0)", category: .general, revision: 1) }
        #expect(throws: ReviewedContextError.invalid) {
            _ = try ReviewedContextHandoff.prepare(scope: scope, query: "Fact", selected: tooMany, visible: tooMany,
                summary: "", question: "Question", generation: 1, now: f.now)
        }
    }

    @Test func searchIsBoundedAndDerivedOrRevisedFactsCannotBeSelected() throws {
        let f = Examples()
        let provider = ReviewedContextMock(.cloud), chat = Dialogue(provider)
        let scope = try #require(chat.reviewedContextScope(profile: UUID()))
        let drafts = (1...15).map { i -> Draft in
            var d = Draft("Синтетический объект " + String(format: "%02d", i))
            d.audience = account
            d.observed = f.now.addingTimeInterval(-1)
            return d
        }
        let base = try f.snapshot(drafts).records
        // Build a synthetic derived row through Codable to avoid any policy
        // fixture silently rejecting a graph shape before the actual selector.
        let parent = try #require(base.last)
        var derived = Draft("Синтетический объект 00")
        derived.audience = account; derived.derivedFrom = [parent.id]
        derived.observed = f.now.addingTimeInterval(-1)
        struct VersionFixture: Encodable {
            let number = 1, saved: Date, origin = Origin.editor, data: Draft
        }
        struct RecordFixture: Encodable {
            let id = UUID(), owner: UUID, created: Date, updated: Date, revision = 1, cursor = 64
            let history: [VersionFixture]
        }
        let synthetic = try JSONDecoder().decode(Record.self, from: JSONEncoder().encode(RecordFixture(owner: parent.owner,
            created: f.now, updated: f.now, history: [VersionFixture(saved: f.now, data: derived)])))
        func candidates(_ rows: [Record]) -> [ReviewedContextCandidate] {
            ReviewedContextHandoff.candidates(records: rows, owner: parent.owner, queued: [], grants: Grants(),
                connected: true, scope: scope, query: "объект", now: f.now)
        }
        let visible = candidates(base + [synthetic])
        #expect(visible.count == ReviewedContextHandoff.searchLimit)
        #expect(!visible.contains { $0.id == synthetic.id })
        let first = try #require(visible.first)
        let review = try ReviewedContextHandoff.prepare(scope: scope, query: "объект", selected: [first], visible: visible,
            summary: "", question: "Как подойти к задаче?", generation: 1, now: f.now)
        var changed = base
        let index = try #require(changed.firstIndex(where: { $0.id == first.id }))
        changed[index].revision += 1
        #expect(!ReviewedContextHandoff.stillValid(review, scope: scope, visible: candidates(changed),
            generation: 1, now: f.now))
    }

    @Test func manualOnlyForIsolatedAndNoRequestsDuringReview() async throws {
        let provider = ReviewedContextMock(.openrouter)
        let chat = Dialogue(provider), now = Date()
        let scope = try #require(chat.reviewedContextScope(profile: UUID()))
        let preview = try ReviewedContextHandoff.prepare(scope: scope, query: "", selected: [], visible: [],
            summary: "Мне удобны краткие объяснения.", question: "Как изучать массивы?", generation: 0, now: now)
        #expect(throws: ReviewedContextError.stale) {
            try chat.stageReviewedContext(preview, ownerConfirmed: false, current: { true })
        }
        try chat.stageReviewedContext(preview, ownerConfirmed: true, current: { true })
        #expect(chat.draft == preview.payload && chat.exchanges.isEmpty && provider.requests.isEmpty)
        #expect(chat.parkCurrent(profile: scope.profile, confidential: false).blocked)
        chat.draft += " accidental modification"
        #expect(chat.draft.isEmpty && chat.reviewedContextDraft == nil)
        #expect(provider.requests.isEmpty)
        try chat.stageReviewedContext(preview, ownerConfirmed: true, current: { true })
        provider.isolatedSessionID = UUID()
        #expect(chat.send() == nil && provider.requests.isEmpty && chat.draft.isEmpty)
    }

    @Test func identicalModelDisplayNameCannotRetainReviewedLease() throws {
        let provider = ReviewedContextMock(.cloud), chat = Dialogue(provider)
        provider.modelID = "synthetic-a"
        let scope = try #require(chat.reviewedContextScope(profile: UUID()))
        let preview = try ReviewedContextHandoff.prepare(scope: scope, query: "", selected: [], visible: [],
            summary: "Synthetic summary", question: "Synthetic question", generation: 0, now: Date())
        try chat.stageReviewedContext(preview, ownerConfirmed: true, current: { true })
        provider.modelID = "synthetic-b" // same display name, different exact destination
        #expect(chat.send() == nil && provider.requests.isEmpty && chat.draft.isEmpty)
    }

    @Test func reviewFactsAreNeverReplayedArchivedOrRestoredAndRevocationStopsDispatch() async throws {
        let provider = ReviewedContextMock(.cloud), chat = Dialogue(provider), now = Date()
        let scope = try #require(chat.reviewedContextScope(profile: UUID()))
        let fact = ReviewedContextCandidate(id: UUID(), text: "Синтетический проект Альфа", category: .projects, revision: 1)
        let preview = try ReviewedContextHandoff.prepare(scope: scope, query: "проект", selected: [fact], visible: [fact],
            summary: "", question: "Как выбрать следующий шаг?", generation: 0, now: now)
        var allowed = true
        try chat.stageReviewedContext(preview, ownerConfirmed: true, current: { allowed })
        let first = try #require(chat.send())
        allowed = false // dispatch task has not run while on MainActor
        await first.value
        #expect(provider.requests.isEmpty && chat.draft.isEmpty)
        chat.startNextChat()
        let nextScope = try #require(chat.reviewedContextScope(profile: scope.profile))
        let next = try ReviewedContextHandoff.prepare(scope: nextScope, query: "проект", selected: [fact], visible: [fact],
            summary: "", question: "Как выбрать следующий шаг?", generation: 0, now: now)
        try chat.stageReviewedContext(next, ownerConfirmed: true, current: { true })
        await chat.send()?.value
        #expect(provider.requests.count == 1 && provider.requests.first?.last?.content == next.payload)
        #expect(chat.exchanges.last?.contextCount == 1 && chat.ordinaryContext().isEmpty)
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        #expect(SavedDialogue.stored(chat, confidential: false).isEmpty)
        let park = chat.parkCurrent(profile: scope.profile, confidential: false)
        #expect(park.omitted == 1 && !park.retained)
    }
}
