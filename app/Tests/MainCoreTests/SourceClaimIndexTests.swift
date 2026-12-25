import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct SourceClaimIndexTests {
    @Test func exactSourceAndRelation() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Мой фонарик весит 1,25 кг. Я храню фонарик в шкафу."),
            Draft("Я купил фонарик за 800 рублей."), Draft("Я храню футляр для фонарика в ящике.")]).records
        let index = SourceClaimIndex(records: rows, now: f.now)
        for (q, v, id) in [("Сколько весит мой фонарик?", "1,25 кг", rows[0].id),
            ("Где я храню фонарик?", "в шкафу", rows[0].id), ("Сколько я заплатил за фонарик?", "800 рублей", rows[1].id)] {
            guard case let .proof(claims) = index.examine(q), let c = claims.first else { Issue.record("Missing \(q)"); continue }
            #expect(claims.count == 1 && c.recordID == id && c.value == v && c.owner == rows[0].owner && c.revision == 1)
            let text = try #require(rows.first { $0.id == id }?.current?.text)
            let span = try #require(Range(c.range, in: text))
            #expect(String(text[span]) == c.quote)
            #expect(SourceClaimIndex.revalidatedProof(claims, question: q, records: rows, now: f.now) == claims)
        }
        #expect(index.examine("Сколько весит мой футляр для фонарика?") == .unsupported)
        #expect(index.examine("Где я храню фонарик и скрипку?") == .unsupported)
    }

    @Test func actorNegationIntentionAndQualification() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Сестра хранит флягу в сумке."), Draft("Я планирую хранить флягу в шкафу."),
            Draft("Я не храню флягу в коробке."), Draft("Если я храню флягу в ящике, то она мешает."),
            Draft("Я храню флягу в ящике, но не всегда."), Draft("Раньше я хранил флягу в шкафу."),
            Draft("Моя фляга весит примерно 1 кг."), Draft("Я купил флягу за 1000 рублей или 2000 рублей.")]).records
        let index = SourceClaimIndex(records: rows, now: f.now)
        #expect(index.claims.count == 2)
        #expect(index.claims.contains { $0.actuality == .intended })
        #expect(index.claims.contains { $0.polarity == .negative })
        #expect(index.examine("Где я храню флягу?") == .absent)
        #expect(index.examine("Сколько весит моя фляга?") == .absent)
        #expect(index.examine("Сколько я заплатил за флягу?") == .absent)
        #expect(index.examine("Где ты хранишь флягу?") == .unsupported)
    }

    @Test func conflictInFullScopeAndRevocation() throws {
        let f = Examples()
        var rows = try f.snapshot([Draft("Я храню флягу в шкафу."), Draft("Я храню флягу в сумке."),
            Draft("Я не храню флягу в шкафу.")]).records
        let q = "Где я храню флягу?"
        guard case let .conflict(all) = SourceClaimIndex(records: rows, now: f.now).examine(q) else { Issue.record("Missing conflict"); return }
        #expect(all.count == 3)
        guard case let .proof(one) = SourceClaimIndex(records: [rows[0]], now: f.now).examine(q) else { Issue.record("Missing initial proof"); return }
        #expect(SourceClaimIndex.revalidatedProof(one, question: q, records: rows, now: f.now) == nil)
        var revoked = rows[0]
        revoked.clearRestoredPermissions()
        #expect(SourceClaimIndex.revalidatedProof(one, question: q, records: [revoked], now: f.now) == nil)
        rows[0].revision += 1
        #expect(SourceClaimIndex.revalidatedProof(one, question: q, records: [rows[0]], now: f.now) == nil)
        rows[0].history.removeAll()
        #expect(SourceClaimIndex.revalidatedProof(one, question: q, records: [rows[0]], now: f.now) == nil)
    }

    @Test func linksAreAtomicAndSourcesMustBeAuthorized() throws {
        let f = Examples()
        var denied = Draft("Я храню манометр на полке."); denied.localContext = false
        var expired = Draft("Я храню манометр в кладовой."); expired.review = f.now.addingTimeInterval(-1)
        var sensitive = Draft("Для измерения давления я использую тонометр."); sensitive.sensitivity = .sensitive
        let rows = try f.snapshot([Draft("Для измерения давления я использую манометр."),
            Draft("Я храню манометр в футляре."), denied, expired, sensitive]).records
        let q = "Где я храню инструмент для измерения давления?"
        guard case let .proof(two) = SourceClaimIndex(records: rows, now: f.now).examine(q) else { Issue.record("Missing two-source proof"); return }
        #expect(two.map(\.recordID) == [rows[0].id, rows[1].id])
        #expect(SourceClaimIndex(records: [rows[0],rows[2],rows[3]], now: f.now).examine(q) == .absent)
        #expect(SourceClaimIndex.revalidatedProof(two, question: q, records: [rows[0]], now: f.now) == nil)
        let other = try Examples().snapshot([Draft("Я храню манометр на столе.")]).records
        #expect(SourceClaimIndex(records: rows + other, now: f.now).claims.isEmpty)
        let duplicate = rows + [rows[0]]
        #expect(SourceClaimIndex(records: duplicate, now: f.now).claims.isEmpty)
    }

    @Test func untrustedProposalCannotAlterProofOrHideAnotherBinding() throws {
        let f = Examples()
        let rows = try f.snapshot([Draft("Для измерения давления я использую манометр."),
            Draft("Я храню манометр в футляре."), Draft("Для измерения давления я использую тонометр.")]).records
        let q = "Где я храню инструмент для измерения давления?"
        guard case let .proof(proof) = SourceClaimIndex(records:Array(rows.prefix(2)),now:f.now).examine(q) else {
            Issue.record("Missing original proof"); return
        }
        let c = proof[1]
        let forged = SourceClaimIndex.Claim(owner:c.owner,recordID:c.recordID,revision:c.revision,range:c.range,
            quote:c.quote,subject:c.subject,value:"на полке",relation:c.relation,actor:c.actor,
            polarity:c.polarity,actuality:c.actuality,temporal:c.temporal)
        #expect(SourceClaimIndex.revalidatedProof([proof[0],forged],question:q,records:Array(rows.prefix(2)),now:f.now) == nil)
        #expect(SourceClaimIndex.revalidatedProof([c],question:q,records:Array(rows.prefix(2)),now:f.now) == nil)
        guard case let .conflict(options) = SourceClaimIndex(records:rows,now:f.now).examine(q) else {
            Issue.record("Missing competing binding"); return
        }
        #expect(Set(options.map(\.recordID)) == Set([rows[0].id,rows[2].id]))
        #expect(SourceClaimIndex.revalidatedProof(proof,question:q,records:rows,now:f.now) == nil)
    }

}
