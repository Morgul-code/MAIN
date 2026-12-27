import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor ManualObservationOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}
@MainActor struct ManualObservationWorkspaceTests {
    @Test func explicitOptInDedupAckCrossScopeRestartAndRevocation() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-manual-import-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let keys = ProfileKeys(), server = ManualObservationOffline()
        let space = try Workspace(directory: path, keys: keys, server: server)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let raw = "MAIN-METADATA-v1\ndeadline 2027-01-15T00:00:00Z 2027-01-18T12:00:00Z"
        let finance = try ManualObservationImport.parse(raw, source: .finance, now: now)
        let mobile = try ManualObservationImport.parse(raw, source: .mobile, now: now)
        let disabled = try await space.manualObservationPage(.finance, confidential: false)
        #expect(disabled.grant == nil && disabled.entries.isEmpty)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.importManualObservation(finance, page: disabled, confidential: false, now: now)
        }
        try await space.enableManualObservation(.finance, confidential: false)
        let enabled = try await space.manualObservationPage(.finance, confidential: false)
        let first = try await space.importManualObservation(finance, page: enabled, confidential: false, now: now)
        #expect(first.accepted == 1 && first.duplicates == 0)
        let repeated = try await space.importManualObservation(finance, page: enabled, confidential: false, now: now)
        #expect(repeated.accepted == 0 && repeated.duplicates == 1)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await space.importManualObservation(mobile, page: enabled, confidential: false, now: now)
        }
        let observed = try await space.manualObservationPage(.finance, confidential: false)
        let id = try #require(observed.pending.first?.event.id)
        try await space.acknowledgeManualObservation([id], page: observed, confidential: false)
        let reopened = try Workspace(directory: path, keys: keys, server: server)
        let archived = try await reopened.manualObservationPage(.finance, confidential: false)
        #expect(archived.entries.first?.event.id == id && archived.pending.isEmpty)
        try await reopened.enableManualObservation(.mobile, confidential: false)
        let mobilePage = try await reopened.manualObservationPage(.mobile, confidential: false)
        _ = try await reopened.importManualObservation(mobile, page: mobilePage, confidential: false, now: now)
        let mobileImported = try await reopened.manualObservationPage(.mobile, confidential: false)
        #expect(mobileImported.pending.first?.event.id != id)
        try await reopened.disableManualObservation(.finance, confidential: false)
        try await reopened.enableManualObservation(.finance, confidential: false)
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await reopened.importManualObservation(finance, page: archived, confidential: false, now: now)
        }
        let empty = try await reopened.manualObservationPage(.finance, confidential: false)
        #expect(empty.entries.isEmpty)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await reopened.manualObservationPage(.mobile, confidential: true)
        }
        var denied = Grants(); denied.blockedContext = [.finance]
        try reopened.allow(denied)
        await #expect(throws: ObservationIssue.denied) {
            _ = try await reopened.manualObservationPage(.mobile, confidential: false)
        }
        try await reopened.disableManualObservation(.mobile, confidential: false)
        #expect(await server.count() == 0)
    }
}
