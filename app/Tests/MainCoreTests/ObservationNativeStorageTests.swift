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

    @Test func sharedNativeStoresPreserveACKAndRejectStaleCASAndDamagedDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("main-observation-cas-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys()
        let store = EncryptedObservationStorage(directory: directory, keys: keys)
        let secondStore = EncryptedObservationStorage(directory: directory, keys: keys)
        let first = try ObservationService(storage: store, limit: 4)
        let scope = ObservationScope(source: .todoist, id: UUID())
        let grant = try await first.enableCache(scope: scope, kinds: [.taskChanged])
        let now = Date()
        let event = ObservationEvent(id: UUID(), scope: scope, subject: UUID(),
                                     kind: .taskChanged, observedAt: now)
        _ = try await first.ingest([event], grant: grant, now: now)
        let before = try #require(try secondStore.load())
        let second = try ObservationService(storage: secondStore, limit: 4)
        try await first.acknowledge([event.id], grant: grant)
        #expect(throws: ObservationIssue.staleGrant) { try secondStore.save(before, replacing: before) }
        #expect(await second.pending().isEmpty)
        _ = try await second.replaceCacheSnapshot([event], grant: grant, now: now)
        #expect(await first.pending().isEmpty)
        try await first.disableCache(source: scope.source)
        #expect(await second.snapshot().grants.isEmpty)
        let newGrant = try await first.enableCache(scope: scope, kinds: [.taskChanged])
        _ = try await first.ingest([event], grant: newGrant, now: now)
        await #expect(throws: ObservationIssue.staleGrant) {
            try await second.acknowledge([event.id], grant: grant)
        }
        #expect(await second.pending() == [event])
        let file = directory.appendingPathComponent("observation-v1.bin")
        let current = try #require(try store.load())
        // Damage a live profile's encrypted file. No stale pending/grant
        // can be displayed or written back after authenticated read fails.
        var raw = try Data(contentsOf: file)
        raw[raw.startIndex] ^= 1
        try ProtectedFiles.write(raw, to: file)
        #expect(await second.pending().isEmpty)
        #expect(await second.snapshot().grants.isEmpty)
        await #expect(throws: ObservationIssue.storage) { _ = try await second.checkedSnapshot() }
        await #expect(throws: ObservationIssue.storage) {
            _ = try await first.ingest([event], grant: newGrant, now: now)
        }
        #expect(throws: (any Error).self) { try store.save(current, replacing: current) }
        #expect(try Data(contentsOf: file) == raw)
    }

    @Test func observationStoreRejectsSymlinkAndOversizedExistingFileWithoutReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("main-observation-files-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = EncryptedObservationStorage(directory: directory, keys: ProfileKeys())
        try ProtectedFiles.prepare(directory)
        let file = directory.appendingPathComponent("observation-v1.bin")
        let other = directory.appendingPathComponent("other-fixture")
        let marker = Data("synthetic untouched".utf8)
        try ProtectedFiles.write(marker, to: other)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        #expect(throws: (any Error).self) { _ = try store.load() }
        #expect(throws: (any Error).self) { try store.save(marker, replacing: nil) }
        #expect(try Data(contentsOf: other) == marker)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        try FileManager.default.removeItem(at: file)

        try ProtectedFiles.write(Data(count: 12_000_001), to: file)
        #expect(throws: (any Error).self) { _ = try store.load() }
        #expect(throws: (any Error).self) { try store.save(marker, replacing: nil) }
        #expect((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue == 12_000_001)
    }

    @Test func productionObservationWritesRequireAnExactReplicaRevisionInsideTheLock() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("main-observation-profile-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = EncryptedObservationStorage(directory: directory, keys: ProfileKeys(), requiresProfileRevision: true)
        let service = try ObservationService(storage: store, limit: 4)
        let scope = ObservationScope(source: .todoist, id: UUID())
        let missing = ObservationProfileRevision(sealed: nil)
        await #expect(throws: ObservationIssue.staleGrant) {
            _ = try await service.enable(scope: scope, kinds: [.taskChanged])
        }
        #expect(try store.load() == nil)
        let grant = try await service.enable(scope: scope, kinds: [.taskChanged], profileRevision: missing)
        let replica = directory.appendingPathComponent("replica.sealed")
        // Synthetic opaque bytes, not real permissions or plaintext records.
        let first = Data("fixture-revision-A".utf8), second = Data("fixture-revision-B".utf8)
        try WorkspaceReplicaGate.locked(directory: directory) { try ProtectedFiles.write(first, to: replica) }
        let stamp = ObservationProfileRevision(sealed: first)
        let observedAt = Date(), event = ObservationEvent(id: UUID(), scope: scope, subject: UUID(),
            kind: .taskChanged, observedAt: observedAt)
        _ = try await service.ingest([event], grant: grant, now: observedAt, profileRevision: stamp)
        let previous = try #require(try store.load())
        // A cooperating Workspace changes its encrypted revision after the
        // observer has captured the old stamp, before the observation write.
        try WorkspaceReplicaGate.locked(directory: directory) { try ProtectedFiles.write(second, to: replica) }
        await #expect(throws: ObservationIssue.staleGrant) {
            try await service.acknowledge([event.id], grant: grant, profileRevision: stamp)
        }
        await #expect(throws: ObservationIssue.staleGrant) {
            try await service.disable(scope: scope, profileRevision: stamp)
        }
        #expect(try store.load() == previous)
        #expect(await service.pending() == [event])
        let current = ObservationProfileRevision(sealed: second)
        try await service.acknowledge([event.id], grant: grant, profileRevision: current)
        #expect(await service.pending().isEmpty)
    }

    @Test func pendingDeadlineReadUnderSharedLockRejectsChangedOrAcknowledgedGrant() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("main-deadline-lock-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = EncryptedObservationStorage(directory: directory, keys: ProfileKeys())
        let observer = try ObservationService(storage: storage, limit: 1024)
        let scope = ObservationScope(source: .finance, id: UUID())
        let grant = try await observer.enable(scope: scope, kinds: [.deadline])
        let now = Date()
        let event = ObservationEvent(id: UUID(), scope: scope, subject: UUID(),
            kind: .deadline, observedAt: now, dueAt: now.addingTimeInterval(3600))
        _ = try await observer.ingest([event], grant: grant, now: now)
        let original = try storage.load()
        try WorkspaceReplicaGate.locked(directory: directory) {
            try storage.validatePendingDeadlineWhileLocked(event, grant: grant)
        }
        #expect(try storage.load() == original)
        try await observer.acknowledge([event.id], grant: grant)
        #expect(throws: ObservationIssue.staleGrant) {
            try WorkspaceReplicaGate.locked(directory: directory) {
                try storage.validatePendingDeadlineWhileLocked(event, grant: grant)
            }
        }
        try await observer.disable(scope: scope)
        let renewed = try await observer.enable(scope: scope, kinds: [.deadline])
        _ = try await observer.ingest([event], grant: renewed, now: now)
        #expect(throws: ObservationIssue.staleGrant) {
            try WorkspaceReplicaGate.locked(directory: directory) {
                try storage.validatePendingDeadlineWhileLocked(event, grant: grant)
            }
        }
        try WorkspaceReplicaGate.locked(directory: directory) {
            try storage.validatePendingDeadlineWhileLocked(event, grant: renewed)
        }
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
