import Foundation
import MainDomain
import Testing
@testable import MainCore

struct ObservationNativeStorageTests {
    @Test func encryptedProfileBoundRestartAndTamperFailsClosed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("main-observation-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = ProfileKeys()
        let store = EncryptedObservationStorage(directory: directory, keys: profile)
        let service = try ObservationService(storage: store, limit: 4)
        let scope = ObservationScope(source: .todoist, id: UUID())
        let grant = try await service.enable(scope: scope, kinds: [.taskChanged])
        let now = Date()
        let event = ObservationEvent(id: UUID(), scope: scope, subject: UUID(),
                                     kind: .taskChanged, observedAt: now)
        _ = try await service.ingest([event], grant: grant, now: now)
        let file = directory.appendingPathComponent("observation-v1.bin")
        let raw = try Data(contentsOf: file)
        #expect(!String(decoding: raw, as: UTF8.self).contains(event.id.uuidString))
        let restored = try ObservationService(storage: store, limit: 4)
        #expect(await restored.pending() == [event])
        let wrong = EncryptedObservationStorage(directory: directory, keys: ProfileKeys())
        #expect(throws: ObservationIssue.storage) { _ = try ObservationService(storage: wrong, limit: 4) }
        var corrupted = raw
        corrupted[corrupted.startIndex] ^= 1
        try ProtectedFiles.write(corrupted, to: file)
        #expect(throws: ObservationIssue.storage) { _ = try ObservationService(storage: store, limit: 4) }
    }

    @Test func pureProjectionsRetainNoProviderRecordTextOrIdentifiers() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ids = ObservationIdentity(eventID: UUID(), subjectID: UUID(), observedAt: now)
        let todoist = TodoistSnapshot(tasks: [.init(id: "fixture-original", title: "fixture-title",
            due: nil, deadline: nil, recurring: false, overdue: false, priority: 4,
            dueAt: nil, deadlineAt: nil)], fetched: now)
        let scope = ObservationScope(source: .todoist, id: UUID())
        let tasks = ObservationProjection.todoist(todoist, scope: scope, identity: { _ in ids })
        let task = try #require(tasks.first)
        #expect(task.priority == .important && task.subject == ids.subjectID)
        let encoded = String(decoding: try JSONEncoder().encode(tasks), as: UTF8.self)
        #expect(!encoded.contains("fixture-title") && !encoded.contains("fixture-original"))
        let inbox = GmailInbox(messages: [.init(id: "fixture-id", sender: "fixture-sender", subject: "fixture-subject",
            date: "fixture-date", unread: true, important: true)], hasMore: false, fetched: now)
        let mail = ObservationProjection.gmail(inbox, scope: .init(source: .gmail, id: UUID()), identity: { _ in ids })
        #expect(mail.first?.kind == .message && mail.first?.priority == .important)
        let mailJSON = String(decoding: try JSONEncoder().encode(mail), as: UTF8.self)
        #expect(!mailJSON.contains("fixture-sender") && !mailJSON.contains("fixture-subject"))
        #expect(ObservationProjection.gmail(inbox, scope: scope, identity: { _ in ids }).isEmpty)
    }
}
