import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor ObservationCacheOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}

@MainActor struct ObservationCacheWorkspaceTests {
    private let binding = String(repeating: "a", count: 64)
    private func mail(fetched: Date, id: String = "fixture-message", important: Bool = true) -> ObservationCache {
        .gmail(.init(messages: [.init(id: id, sender: "fixture-sender", subject: "fixture-subject",
                                     date: "fixture-date", unread: true, important: important)],
                    hasMore: false, fetched: fetched))
    }
    @Test func exactReadScopeSeparateOptInFreshCacheAndRestart() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("main-cache-observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = ProfileKeys(), server = ObservationCacheOffline(), now = Date()
        let space = try Workspace(directory: folder, keys: keys, server: server)
        let cache = mail(fetched: now)
        await #expect(throws: ObservationIssue.denied) {
            try await space.enableObservationCache(.gmail, binding: binding, confidential: false)
        }
        try space.setAgentServiceReadGrant(.gmail, grant: AgentServiceStoredGrant(source: .gmail, binding: binding))
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshObservationCache(cache, binding: binding, confidential: false, now: now)
        }
        try await space.enableObservationCache(.gmail, binding: binding, confidential: false)
        let first = try await space.refreshObservationCache(cache, binding: binding, confidential: false, now: now)
        #expect(first.accepted == 1)
        let page = try await space.observationCachePage(.gmail, binding: binding, cache: cache, confidential: false, now: now)
        let event = try #require(page.pending.first?.event)
        #expect(event.kind == .message && event.priority == .important)
        let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        #expect(!json.contains("fixture-"))
        try await space.acknowledgeObservationCache([event.id], page: page, binding: binding,
            cache: cache, confidential: false, now: now)
        let restarted = try Workspace(directory: folder, keys: keys, server: server)
        let hidden = try await restarted.observationCachePage(.gmail, binding: binding, cache: nil, confidential: false, now: now)
        #expect(hidden.entries.isEmpty && !hidden.cacheFresh)
        let newer = now.addingTimeInterval(60)
        let same = mail(fetched: newer)
        let repeatRead = try await restarted.refreshObservationCache(same, binding: binding, confidential: false, now: newer)
        #expect(repeatRead.duplicates == 1 && repeatRead.pending == 0)
        let changed = mail(fetched: newer, important: false)
        let changedReceipt = try await restarted.refreshObservationCache(changed, binding: binding, confidential: false, now: newer)
        #expect(changedReceipt.accepted == 1 && changedReceipt.pending == 1)
        let obsolete = try await restarted.observationCachePage(.gmail, binding: binding, cache: cache, confidential: false, now: newer)
        #expect(obsolete.entries.isEmpty)
        let stale = try await restarted.observationCachePage(.gmail, binding: binding, cache: changed, confidential: false,
            now: newer.addingTimeInterval(301))
        #expect(!stale.cacheFresh && stale.entries.isEmpty)
        try restarted.setAgentServiceReadGrant(.gmail, grant: nil)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await restarted.observationCachePage(.gmail, binding: binding, cache: changed, confidential: false, now: newer)
        }
        try await restarted.disableObservationCache(.gmail, confidential: false)
        let overview = try await restarted.observationCacheOverview(confidential: false)
        #expect(overview.first(where: { $0.source == .gmail })?.enabled == false)
        #expect(await server.count() == 0)
    }

    @Test func autoAdmissionCannotUseRecreatedGrant() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("main-auto-cache-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = ObservationCacheOffline(), now = Date()
        let space = try Workspace(directory: folder, keys: ProfileKeys(), server: server)
        try space.setAgentServiceReadGrant(.gmail, grant: AgentServiceStoredGrant(source: .gmail, binding: binding))
        try await space.enableObservationCache(.gmail, binding: binding, confidential: false)
        let cache = mail(fetched: now)
        let page = try await space.observationCachePage(.gmail, binding: binding, cache: cache, confidential: false, now: now)
        let epoch = try #require(page.grantGeneration)
        try await space.disableObservationCache(.gmail, confidential: false)
        try await space.enableObservationCache(.gmail, binding: binding, confidential: false)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.refreshObservationCache(cache, binding: binding, confidential: false,
                                                       now: now, expectedGrantGeneration: epoch)
        }
        let next = try await space.observationCachePage(.gmail, binding: binding, cache: cache, confidential: false, now: now)
        let nextEpoch = try #require(next.grantGeneration)
        #expect(nextEpoch != epoch && next.entries.isEmpty)
        let receipt = try await space.refreshObservationCache(cache, binding: binding, confidential: false,
                                                              now: now, expectedGrantGeneration: nextEpoch)
        #expect(receipt.accepted == 1)
        #expect(await server.count() == 0)
    }

    @Test func selectedCalendarFingerprintTimingAndScopeLimit() throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-calendar-observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let host = try LocalObservationHost(directory: path, keys: ProfileKeys())
        let now = Date(), window = try #require(CalendarReadWindow(now: now))
        let rows: [CalendarReadRow] = (1...22).map {
            .init(title: "fixture-title", start: now.addingTimeInterval(Double($0) * 60),
                  end: now.addingTimeInterval(Double($0) * 60 + 1800), allDay: false,
                  fingerprint: String(format: "%064x", $0))
        }
        let cache = ObservationCache.calendar(.preview(rows, in: window), fetched: now)
        let events = try host.projectCache(cache, binding: binding, now: now)
        #expect(events.count == 20 && cache.partial)
        #expect(Set(events.map(\.subject)).count == 20)
        let other = try host.projectCache(cache, binding: String(repeating: "b", count: 64), now: now)
        #expect(Set(events.map(\.id)).isDisjoint(with: other.map(\.id)))
        #expect(AttentionEngine().evaluate(events, now: now).groups.contains { $0.reasons.contains(.scheduleConflict) })
        #expect(throws: ObservationIssue.denied) {
            _ = try host.projectCache(cache, binding: binding, now: now.addingTimeInterval(301))
        }
    }
}
