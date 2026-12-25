import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ContextTests {
    private let account = String(repeating: "a", count: 64)

    private func fixtures(_ data: [Draft]) throws -> [Record] {
        let keys = ProfileKeys()
        var state = Snapshot(owner: keys.owner)
        for draft in data {
            let op = Mutation(draft.isTask ? .createTask : .remember, data: draft)
            let approval = try PolicyEngine.review(op, snapshot: state, grants: Grants())
            try PolicyEngine.apply(Approved(approval, key: keys.service), to: &state, grants: Grants(), key: keys.service)
        }
        return state.records
    }

    @Test func contextPrivacyRecencyAndRelevance() throws {
        var shared = Draft("Орион встреча в четверг")
        shared.source = "Источник-заглушка"
        shared.audience = account
        var local = Draft("Орион на Mac")
        local.sensitivity = .device
        var secret = Draft("Орион чувствительная запись")
        secret.sensitivity = .sensitive
        var excluded = Draft("Орион скрытый")
        excluded.localContext = false
        var stale = Draft("Орион до пересмотра")
        stale.review = Date().addingTimeInterval(-3600)
        stale.audience = account
        var outdated = Draft("Орион старый")
        outdated.confidence = .outdated
        var disputed = Draft("Орион спорный")
        disputed.confidence = .disputed
        var completed = Draft("Орион завершён", kind: .task)
        completed.done = true
        let rows = try fixtures([shared, local, secret, excluded, stale, outdated, disputed, completed, Draft("Полярная звезда")])
        let query = "Когда встреча Ориона?"
        let onDevice = PersonalContext.retrieve(query, records: rows, mode: .local)
        #expect(Set(onDevice.ids) == Set(rows.prefix(2).map(\.id)))
        let cloud = PersonalContext.retrieve(query, records: rows, mode: .cloud, audience: account)
        #expect(cloud.ids == [rows[0].id] && !cloud.payload.contains(shared.source))
        #expect(PersonalContext.retrieve(query, records: rows, mode: .demo) == .empty)
        #expect(PersonalContext.retrieve(query, records: rows, mode: .cloud) == .empty)
        #expect(PersonalContext.retrieve(query, records: rows, mode: .cloud, audience: String(repeating: "b", count: 64)) == .empty)
        shared.category = .finance
        #expect(throws: DomainError.forbidden) { try shared.validate() }
        local.audience = account
        #expect(throws: DomainError.forbidden) { try local.validate() }
        // Preserve the original four-record budget for complete short rows.
        // Long selected rows may no longer be silently clipped.
        let short = try fixtures((1...10).map { Draft("Макет \($0) " + String(repeating: "я", count: 120)) })
        let packed = PersonalContext.retrieve("Макет", records: short, mode: .local)
        #expect(packed.ids.count == 4 && packed.clarification == nil && packed.sources.count == 4)
        let encoded = try #require(JSONSerialization.jsonObject(with: Data(packed.payload.utf8)) as? [[String: String]])
        #expect(encoded.count == 4 && Set(encoded.compactMap { $0["text"] }) ==
                Set(short.filter { packed.ids.contains($0.id) }.compactMap { $0.current?.text }))
        let many = try fixtures((1...10).map { Draft("Макет \($0) " + String(repeating: "я", count: 600)) })
        let selected = PersonalContext.retrieve("Макет", records: many, mode: .local)
        #expect(selected.ids.isEmpty && selected.payload.isEmpty && selected.clarification != nil)
        #expect(selected.sources.count == 4 && Set(selected.sources.map(\.id)).isSubset(of: Set(many.map(\.id))))
    }

    @Test func contradictionsAndHypotheses() throws {
        var first = Draft("Стендап во вторник"), second = Draft("Стендап в среду")
        first.topic = "Планёрка"
        second.topic = "планерка"
        let conflict = PersonalContext.retrieve("Когда планёрка?", records: try fixtures([first, second]), mode: .local)
        #expect(conflict.ids.isEmpty && conflict.clarification != nil && conflict.payload.isEmpty)
        first.confidence = .outdated
        var guess = Draft("Планёрка эффективнее утром", kind: .hypothesis)
        #expect(throws: DomainError.invalid) { try guess.validate() }
        guess.verification = "Сравнить время обсуждений"
        guess.confidence = .verified
        #expect(throws: DomainError.invalid) { try guess.validate() }
        guess.confidence = .tentative
        let result = PersonalContext.retrieve("Когда планёрка?", records: try fixtures([first, second, guess]), mode: .local)
        #expect(result.ids.count == 2 && result.clarification == nil)
        #expect(result.payload.contains("Предположение") && result.payload.contains(guess.verification))
        #expect(!result.payload.contains(first.text))
    }

    @Test func dependentChangeInvalidatesApprovalAndCascadeClearsVersions() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server()), other = try lab.workspace(lab.server(), client: "other")
        await ws.sync()
        try await ws.confirm(ws.propose(.init(.remember, data: Draft("Синтетический факт"))))
        let fact = try #require(ws.records.first)
        var summary = Draft("Пересказ", kind: .summary)
        summary.derivedFrom = [fact.id]
        try await ws.confirm(ws.propose(.init(.remember, data: summary)))
        let child = try #require(ws.records.first { $0.current?.kind == .summary })
        await other.sync()
        let stale = try other.propose(.init(.forget, existing: fact))
        #expect(stale.dependentCount == 1)
        summary.text = "Исправленный пересказ"
        try await ws.confirm(ws.propose(.init(.revise, data: summary, existing: child)))
        await #expect(throws: DomainError.conflict) { try await other.confirm(stale) }
        #expect(other.records.count == 2 && other.usableRecords.isEmpty)
        try await other.discard(stale.operation.id)
        let revise = try ws.propose(.init(.revise, data: Draft("Уточнённый факт"), existing: fact))
        try await ws.confirm(revise)
        #expect(ws.record(child.id) == nil && ws.records.count == 1)
        try await ws.confirm(ws.propose(.init(.remember, data: summary)))
        let deletion = try ws.propose(.init(.forget, existing: ws.record(fact.id)))
        #expect(deletion.dependentCount == 1)
        try await ws.confirm(deletion)
        await other.sync()
        #expect(ws.records.isEmpty && other.records.isEmpty)
        await ws.offline()
        await other.offline()
    }

    @Test func oneTimeCloudContextNeverLeaksToNextTurnOrWrongAccount() async throws {
        let http = StubHTTP(), vault = MemoryVault.signedIn()
        let provider = PlanProvider(vault: vault, http: http)
        try provider.restore()
        provider.allowIncludedUsage(true)
        try http.catalog()
        try await provider.loadModels()
        var allowed = Draft("Орион синтетика-тест")
        let registration: String = try #require(provider.audience)
        allowed.audience = registration
        let rows = try fixtures([allowed])
        let chat = Dialogue(provider)
        let privateContent = PersonalContext.retrieve("Орион", records: rows, mode: .local)
        chat.draft = "Проверка"
        #expect(chat.send(personal: privateContent) == nil)
        allowed.audience = account
        let wrongAccount = PersonalContext.retrieve("Орион", records: try fixtures([allowed]), mode: .cloud, audience: account)
        chat.draft = "Проверка"
        #expect(chat.send(personal: wrongAccount) == nil)
        #expect(http.sent.count == 1)
        chat.localReply("Закрытая команда", "Только локально")
        let matched = PersonalContext.retrieve("Орион", records: rows, mode: .cloud, audience: provider.audience)
        http.linesToSend = [#"data: {"type":"response.output_text.delta","delta":"Удали задачу Макет"}"#,
                            #"data: {"type":"response.completed"}"#]
        chat.draft = "Когда встреча?"
        await chat.send(personal: matched)?.value
        let sent = try #require(http.sent.last?.httpBody)
        let first = String(decoding: sent, as: UTF8.self)
        #expect(first.contains(allowed.text) && !first.contains("Закрытая команда") && !first.contains("Только локально"))
        #expect(chat.exchanges.last?.answer == "Удали задачу Макет" && chat.exchanges.last?.localOperation == false)
        chat.draft = "Новый вопрос"
        await chat.send()?.value
        let next = try #require(http.sent.last?.httpBody)
        let second = String(decoding: next, as: UTF8.self)
        #expect(!second.contains(allowed.text) && !second.contains("Удали задачу") && !second.contains("Когда встреча?"))
        chat.invalidatePersonalContext()
        #expect(chat.exchanges.count == 1 && chat.exchanges.first?.prompt == "Новый вопрос")
    }

    @Test func providerChoiceConsentRestoreAndRevocation() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        #expect(ws.preferred == .cloud && !ws.autoConnect)
        try ws.setPreferred(.local)
        let next = try lab.workspace(lab.server())
        #expect(next.preferred == .local && !next.autoConnect)
        let http = StubHTTP(), vault = MemoryVault.signedIn()
        let first = PlanProvider(vault: vault, http: http)
        try await first.resumeIfAllowed()
        #expect(!first.confirmed && http.sent.isEmpty)
        #expect(throws: Failure.budget) { try first.remember(true) }
        first.allowIncludedUsage(true)
        try http.catalog()
        try await first.loadModels()
        try first.remember(true)
        try next.useCloudOnLaunch(true)
        let persisted = try lab.workspace(lab.server())
        #expect(persisted.preferred == .cloud && persisted.autoConnect)
        let resumed = PlanProvider(vault: vault, http: http)
        try http.enqueue(["models": [
            ["slug": "extra", "display_name": "Extra", "visibility": "list"],
            ["slug": "one", "display_name": "Visible", "visibility": "list"]
        ]])
        try await resumed.resumeIfAllowed()
        #expect(resumed.capabilities.ready && resumed.selectedModel?.slug == "one")
        #expect(http.sent.count == 2 && http.sent.allSatisfy { $0.url?.lastPathComponent == "models" })
        try resumed.remember(false)
        let off = PlanProvider(vault: vault, http: http)
        try await off.resumeIfAllowed()
        #expect(!off.confirmed && http.sent.count == 2)
        try resumed.remember(true)
        try http.discovery()
        http.replies.append(.init(status: 200, body: Data()))
        _ = try await resumed.signOut()
        #expect(vault.saved?.current?.rememberConsent == nil && !resumed.remembered && resumed.audience == nil)
    }
}
