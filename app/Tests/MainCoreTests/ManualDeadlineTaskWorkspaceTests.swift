import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor ManualDeadlineOffline: ServerConnection {
    private var calls = 0
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { calls += 1; throw DomainError.unavailable }
    func count() -> Int { calls }
}

@MainActor struct ManualDeadlineTaskWorkspaceTests {
    private func importDeadline(_ space: Workspace, source: ManualObservationSource, now: Date, due: Date) async throws -> ManualObservationPage {
        let formatter = ISO8601DateFormatter()
        let raw = "MAIN-METADATA-v1\ndeadline " + formatter.string(from: now) + " " + formatter.string(from: due)
        let input = try ManualObservationImport.parse(raw, source: source, now: now)
        let page = try await space.manualObservationPage(source, confidential: false)
        _ = try await space.importManualObservation(input, page: page, confidential: false, now: now)
        return try await space.manualObservationPage(source, confidential: false)
    }

    @Test func explicitCreateAndDurableDedupAcrossRegrant() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-deadline-task-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let keys = ProfileKeys(), server = ManualDeadlineOffline()
        let space = try Workspace(directory: path, keys: keys, server: server)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let due = now.addingTimeInterval(86_400)
        try await space.enableManualObservation(.finance, confidential: false)
        let page = try await importDeadline(space, source: .finance, now: now, due: due)
        let row = try #require(page.pending.first)
        let preview = try #require(space.manualDeadlineTaskPreview(row, page: page, confidential: false))
        #expect(preview.due == due)
        #expect(preview.title.hasPrefix("Проверить финансовый срок"))
        #expect(space.manualDeadlineTaskPreview(row, page: page, confidential: true) == nil)
        #expect(throws: ObservationIssue.denied) {
            _ = try space.createManualDeadlineTask(preview, ownerConfirmed: false, confidential: false, now: now)
        }
        let receipt = try space.createManualDeadlineTask(preview, ownerConfirmed: true, confidential: false, now: now)
        #expect(receipt.delivery == .device)
        #expect(space.records.first(where: { $0.id == receipt.target })?.current?.due == due)
        #expect(throws: ObservationIssue.denied) {
            _ = try space.createManualDeadlineTask(preview, ownerConfirmed: true, confidential: false, now: now)
        }
        let reopened = try Workspace(directory: path, keys: keys, server: server)
        try await reopened.disableManualObservation(.finance, confidential: false)
        try await reopened.enableManualObservation(.finance, confidential: false)
        let again = try await importDeadline(reopened, source: .finance, now: now.addingTimeInterval(1), due: due)
        let repeated = try #require(again.pending.first)
        #expect(reopened.manualDeadlineTaskPreview(repeated, page: again, confidential: false) == nil)
        #expect(reopened.records.filter { $0.current?.text == preview.title }.count == 1)
        #expect(await server.count() == 0)
    }

    @Test func staleGrantAndAcknowledgedEventRejectWithoutTask() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent("main-deadline-stale-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let keys = ProfileKeys(), server = ManualDeadlineOffline()
        let space = try Workspace(directory: path, keys: keys, server: server)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let due = now.addingTimeInterval(3600)
        try await space.enableManualObservation(.mobile, confidential: false)
        let page = try await importDeadline(space, source: .mobile, now: now, due: due)
        let row = try #require(page.pending.first)
        let preview = try #require(space.manualDeadlineTaskPreview(row, page: page, confidential: false))
        let other = try Workspace(directory: path, keys: keys, server: server)
        try await other.acknowledgeManualObservation([row.event.id], page: try await other.manualObservationPage(.mobile, confidential: false), confidential: false)
        #expect(throws: ObservationIssue.staleGrant) {
            _ = try space.createManualDeadlineTask(preview, ownerConfirmed: true, confidential: false, now: now)
        }
        try await other.disableManualObservation(.mobile, confidential: false)
        try await other.enableManualObservation(.mobile, confidential: false)
        _ = try await importDeadline(other, source: .mobile, now: now, due: due)
        #expect(throws: ObservationIssue.staleGrant) {
            _ = try space.createManualDeadlineTask(preview, ownerConfirmed: true, confidential: false, now: now)
        }
        let createdTasks = space.records.filter { $0.current?.isTask == true }
        #expect(createdTasks.isEmpty)
        #expect(await server.count() == 0)
    }
}
