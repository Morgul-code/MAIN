import Foundation
import MainDomain
import Testing
@testable import MainCore

struct DotEvidenceGraphTests {
    private struct FixtureVersion: Encodable {
        let number = 1
        let saved: Date
        let origin = Origin.editor
        let data: Draft
    }
    private struct FixtureRow: Encodable {
        let id, owner: UUID
        let created, updated: Date
        let revision = 1
        let cursor: Int
        let history: [FixtureVersion]
    }
    private let owner = UUID()
    private let now = Date()
    private func id(_ i: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", i + 1))!
    }
    private func row(_ i: Int, parents: [Int] = [], category: MemoryCategory = .general, kind: Kind = .fact,
                     sensitivity: Sensitivity = .ordinary, expiry: Date? = nil,
                     local: Bool = true, bookingParent: Int? = nil, revision: Int = 1,
                     owner otherOwner: UUID? = nil) throws -> Record {
        var d = Draft("Синтетическое свидетельство \(i)", kind: bookingParent == nil ? kind : .task)
        d.source = "Синтетическая проверка"
        d.derivedFrom = parents.map(id)
        d.category = category
        d.sensitivity = sensitivity
        d.localContext = local
        d.review = expiry
        if let bookingParent {
            d.booking = Booking(30)
            d.booking?.related = id(bookingParent)
            d.booking?.relatedRevision = revision
        }
        let fixture = FixtureRow(id: id(i), owner: otherOwner ?? owner, created: now, updated: now,
                                 cursor: i + 1, history: [FixtureVersion(saved: now, data: d)])
        return try Codec.decode(Record.self, Codec.encode(fixture))
    }
    private func selected(_ rows: [Record], queued: Set<UUID> = [], grants: Grants = Grants(),
                          connected: Bool = true) -> Set<UUID> {
        Set(UsableEvidence.rows(rows, owner: owner, queued: queued, grants: grants,
                                connected: connected, now: now).map(\.id))
    }

    @Test func sharedDependenciesResolveOnceWithoutExponentialWalk() throws {
        // This transitive graph has exponentially many paths but only 512 nodes.
        let rows = try (0..<512).map { i in
            try row(i, parents: i < 2 ? [] : [i - 1, i - 2])
        }
        let start = ProcessInfo.processInfo.systemUptime
        #expect(selected(rows) == Set(rows.map(\.id)))
        print("EVIDENCE_GRAPH_512_MS", (ProcessInfo.processInfo.systemUptime - start) * 1000)
        #expect(selected(rows, queued: [id(0)]) == [id(1)])
        #expect(selected(rows, connected: false).isEmpty)
    }

    @Test func cyclesAndUnavailableParentsDoNotLeakDescendants() throws {
        let rows = try [row(0, parents: [1]), row(1, parents: [0]), row(2, parents: [0]),
                        row(3), row(4, parents: [99]), row(5, parents: [5]),
                        row(6, parents: [3]), row(7, parents: [3, 4])]
        #expect(selected(rows) == [id(3), id(6)])
        #expect(selected(rows, queued: [id(3)]).isEmpty)
        #expect(selected(rows + [rows[3]]).isEmpty)
        #expect(selected(rows + [try row(9, owner: UUID())]).isEmpty)
    }

    @Test func permissionsExpirySensitivityAndRevisionPropagateTransitively() throws {
        let rows = try [row(0, category: .education, kind: .goal), row(1, parents: [0]), row(2, parents: [1]),
                        row(3, expiry: now.addingTimeInterval(-1)), row(4, parents: [3]),
                        row(5, local: false), row(6, parents: [5]),
                        row(7, sensitivity: .device), row(8, parents: [7]),
                        row(9, parents: [7], sensitivity: .device),
                        row(10, bookingParent: 0), row(11, bookingParent: 0, revision: 2)]
        let result = selected(rows)
        #expect(result.isSuperset(of: [id(0), id(1), id(2), id(7), id(9), id(10)]))
        #expect(result.isDisjoint(with: [id(4), id(6), id(8), id(11)]))
        #expect(selected(rows, connected: false) == [id(7), id(9)])
        var grants = Grants()
        grants.blockedContext = [.education]
        #expect(selected(rows, grants: grants).isDisjoint(with: [id(0), id(1), id(2), id(10)]))
    }
}
