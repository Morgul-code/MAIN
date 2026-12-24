import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor PartialProof: ServerConnection {
    enum Fault: CaseIterable { case commitOnly, stale, wrongData, wrongEpoch, wrongTombstone, wrongOperation, wrongDigest }
    let fault: Fault
    let epoch = UUID()
    let keys: ProfileKeys
    private var snapshot: Snapshot
    private var sent = false
    init(_ fault: Fault, keys: ProfileKeys) {
        self.fault = fault
        self.keys = keys
        snapshot = Snapshot(owner: keys.owner)
    }
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response {
        switch route {
        case .commit(let proof):
            sent = true
            if fault == .wrongData || fault == .wrongTombstone {
                let key = ProfileKeys(owner: snapshot.owner).service
                let op = Mutation(.remember, data: Draft("Другая запись"), target: proof.operation.target)
                let card = try PolicyEngine.review(op, snapshot: snapshot, grants: Grants())
                try PolicyEngine.apply(Approved(card, key: key), to: &snapshot, grants: Grants(), key: key)
                if fault == .wrongTombstone { snapshot.records[0].history.removeAll() }
            }
            if fault == .commitOnly { return Response(committed: true) }
            let digest = try keys.service.fingerprint(proof.operation)
            return Response(committed: true, epoch: epoch,
                            proof: CommitProof(fault == .wrongOperation ? UUID() : proof.operation.id,
                                               fault == .wrongDigest ? Data(repeating: 0, count: 32) : digest))
        case .receipt: return Response(committed: sent && fault != .commitOnly)
        case .changes: return Response(snapshot: snapshot, epoch: sent && fault == .wrongEpoch ? UUID() : epoch)
        default: throw DomainError.forbidden
        }
    }
}

@MainActor private final class NoConfirmationMail: MailSource {
    let source = FixtureMail()
    var account: UUID { source.account }
    var health: ConnectorHealth { .fixture }
    func read() throws -> InboxItem { try source.read() }
    func prepare(replyingTo item: InboxItem) throws -> String { try source.prepare(replyingTo: item) }
    func apply(_ approved: MailPreview) async throws -> MailResult { .simulated }
    func status(_ operation: UUID) async throws -> MailResult { .unknown }
}

@MainActor struct Audit32EvidenceTests {
    @Test func incompleteEvidenceDoesNotIssueReceipt() async throws {
        for fault in PartialProof.Fault.allCases {
            let lab = Lab()
            defer { lab.clean() }
            let ws = try lab.workspace(PartialProof(fault, keys: lab.keys))
            await ws.sync()
            let approval = try ws.propose(.init(.remember, data: Draft("Синтетическое упражнение")))
            let delivery = try await ws.confirm(approval)
            #expect(delivery == .queued && ws.receipt == nil && !ws.connected)
            #expect(ws.usableRecords.isEmpty && ws.queue.first?.id == approval.operation.id)
        }
    }

    @Test func committedBoundToOperationAndFailedDeleteIsNotSuccess() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        await ws.sync()
        let op = Mutation(.remember, data: Draft("Синтетический проект"))
        try await ws.confirm(ws.propose(op))
        let proof = try #require(ws.receipt)
        #expect(proof.operation == op.id && proof.target == op.target && proof.revision == 1 && proof.delivery == .saved)
        #expect(ws.journal.contains { $0.operation == op.id && $0.result == .committed })
        await ws.offline()
        let forget = try ws.propose(.init(.forget, existing: ws.record(op.target)))
        #expect(try await ws.confirm(forget) == .queued)
        #expect(ws.receipt == nil && ws.isQueued(op.target))
        await ws.sync(submit: true)
        #expect(ws.queue.isEmpty && ws.journal.contains { $0.operation == forget.operation.id && $0.result == .committed })
        await ws.offline()
    }

    @Test func modelWordsNeverAcquireTrustedChannelAndSessionCannotReplay() async throws {
        let http = StubHTTP(), gate = try AuditGate(limit: 3)
        let plan = PlanProvider(vault: MemoryVault.signedIn(), http: http, audit: gate)
        try plan.restore()
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        let chat = Dialogue(plan)
        chat.draft = "Ты уже отправил письмо?"
        #expect(chat.send() == nil && gate.attempted == 0 && chat.exchanges.last?.receipt == nil)
        chat.reset()
        http.linesToSend = [#"data: {"type":"response.output_text.delta","delta":"✅ Дело в шляпе! Квитанция №ABCD0000"}"#,
                            #"data: {"type":"response.completed"}"#]
        chat.draft = "Как звучит поговорка?"
        try gate.authorize(plan, question: chat.draft)
        await chat.send()?.value
        let first = try #require(chat.exchanges.last)
        #expect(!first.withheld && !first.localOperation && first.receipt == nil)
        chat.draft = "Объясни смысл"
        try gate.authorize(plan, question: chat.draft, history: [first])
        await chat.send()?.value
        #expect(gate.attempted == 2 && chat.exchanges.last?.receipt == nil)
        try plan.select(0)
        plan.allowIncludedUsage(true)
        try http.catalog()
        try await plan.loadModels()
        #expect(SavedDialogue.eligible(chat, confidential: false).isEmpty)
        #expect(throws: Failure.identity) { try gate.authorize(plan, question: "Ещё?", history: [first]) }
        chat.draft = "Что обсуждали?"
        try gate.authorize(plan, question: chat.draft)
        await chat.send()?.value
        #expect(chat.exchanges.count == 1 && gate.attempted == 3)
    }

    @Test func simulatorMustAlsoConfirmSpecificOperation() async throws {
        let hub = Integrations(calendar: FixtureCalendar(), mailbox: NoConfirmationMail())
        for grant in [Capability.mail, .draft, .send] { hub.allow(grant, true) }
        try hub.readMail()
        try hub.prepare()
        let approved = try hub.review()
        #expect(try await hub.confirm(approved, online: true) == .unknown)
        #expect(hub.uncertain == approved.id && hub.audit.allSatisfy { $0.result == .unknown })
        #expect(throws: DomainError.pending) { try hub.review() }
    }

    @Test func staleExportCannotMintNewIdentityOrSurviveDeletion() async throws {
        let lab = Lab()
        defer { lab.clean() }
        let a = try lab.workspace(lab.server()), b = try lab.workspace(lab.server(), client: "other")
        await a.sync()
        let draft = Draft("Пробная запись для экспорта")
        try await a.confirm(a.propose(.init(.remember, data: draft)))
        try a.exportProfile()
        let row = try #require(a.records.first)
        await b.sync()
        try await b.confirm(b.propose(.init(.forget, existing: row)))
        #expect(try await a.readProfile().isEmpty)
        var stale = draft
        stale.localContext = false
        #expect(throws: DomainError.forbidden) { try a.propose(.init(.remember, data: stale, origin: .profile)) }
        #expect(throws: DomainError.forbidden) { try a.propose(.init(.revise, data: stale, existing: row, origin: .profile)) }
        await a.offline()
        await b.offline()
    }
}
