import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct EngineeringNativeStorageTests {
    private func isolated() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("main-engineering-native-" + UUID().uuidString)
    }

    @Test func encryptedProfileBindingAndPersistentDryRunAcrossReopen() throws {
        let directory = isolated()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), project = UUID()
        let firstStore = EncryptedEngineeringStorage(directory: directory, keys: keys)
        let first = EngineeringDryRunHost(repository: firstStore)
        let id = try first.create(projectID: project, selectedProjects: [project], preset: .full, ownerConfirmed: true)
        let partial = try first.run(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(partial.records.count == 1 && partial.status == .ready)

        let file = directory.appendingPathComponent("engineering-v1.bin")
        let raw = try Data(contentsOf: file)
        let rawText = String(decoding: raw, as: UTF8.self)
        #expect(!rawText.contains(project.uuidString) && !rawText.contains("Fixture/Example.swift"))
        #expect(!rawText.contains("MAIN synthetic dry-run") && !rawText.contains(id.uuidString))
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["engineering-v1.bin"])

        let reopened = EngineeringDryRunHost(repository: EncryptedEngineeringStorage(directory: directory, keys: keys))
        let result = try reopened.run(jobID: id, selectedProjects: [project], ownerConfirmed: true, all: true)
        #expect(result.status == .complete && result.records.count == 3)
        #expect(result.records.allSatisfy { $0.receipt.actualTokens == 0 })

        let wrongOwner = EncryptedEngineeringStorage(directory: directory, keys: ProfileKeys())
        #expect(throws: EngineeringIssue.corruptCheckpoint) { _ = try wrongOwner.checkpoints() }
        let wrongSecret = EncryptedEngineeringStorage(directory: directory, keys: ProfileKeys(owner: keys.owner))
        #expect(throws: EngineeringIssue.corruptCheckpoint) { _ = try wrongSecret.checkpoints() }

        var corrupted = try Data(contentsOf: file)
        corrupted[corrupted.startIndex] ^= 1
        try ProtectedFiles.write(corrupted, to: file)
        #expect(throws: EngineeringIssue.corruptCheckpoint) { _ = try firstStore.checkpoints() }
        #expect(throws: EngineeringIssue.corruptCheckpoint) {
            _ = try first.create(projectID: project, selectedProjects: [project], preset: .inspect, ownerConfirmed: true)
        }
        #expect(try Data(contentsOf: file) == corrupted)
    }

    @Test func crossInstanceCASAndRestartUnknownAreNeverRedispatched() throws {
        let directory = isolated()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), project = UUID()
        let a = EncryptedEngineeringStorage(directory: directory, keys: keys)
        let b = EncryptedEngineeringStorage(directory: directory, keys: keys)
        let host = EngineeringDryRunHost(repository: a)
        let id = try host.create(projectID: project, selectedProjects: [project], preset: .full, ownerConfirmed: true)
        let current = try EngineeringJobCoordinator.restore(jobID: id, store: a, budget: a)
        let stale = try EngineeringJobCoordinator.restore(jobID: id, store: b, budget: b)
        let grant = EngineeringWorkspaceGrant(jobID: id, selection: current.checkpoint.plan.selection, expires: Date().addingTimeInterval(60))
        try current.activate(grant: grant)
        #expect(throws: EngineeringIssue.staleCheckpoint) { try stale.activate(grant: grant) }
        let permit = try current.prepareNext()
        let interrupted = try EngineeringJobCoordinator.restore(jobID: id, store: b, budget: b)
        #expect(interrupted.checkpoint.status == .needsReconciliation)
        #expect(throws: EngineeringIssue.staleCheckpoint) { try current.claim(permit) }
        let reopened = EngineeringDryRunHost(repository: b)
        #expect(throws: EngineeringIssue.wrongState) {
            _ = try reopened.run(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        }
        let result = try reopened.reconcileUnknown(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(result.status == .uncertain && result.records.count == 1)
        try b.settle(permit.reservation, outcome: .unknown)
        #expect(throws: EngineeringIssue.budgetDenied) { try b.settle(permit.reservation, outcome: .completed(actualTokens: 0)) }
    }

    @Test func permissionsSymlinksAndGenericPlanRejected() throws {
        let directory = isolated(), outside = isolated()
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: outside)
        }
        let keys = ProfileKeys(), project = UUID()
        let store = EncryptedEngineeringStorage(directory: directory, keys: keys)
        let host = EngineeringDryRunHost(repository: store)
        let id = try host.create(projectID: project, selectedProjects: [project], preset: .inspect, ownerConfirmed: true)
        let file = directory.appendingPathComponent("engineering-v1.bin")
        let bytes = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(throws: EngineeringIssue.corruptCheckpoint) { _ = try store.load(jobID: id) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try ProtectedFiles.prepare(outside)
        let sentinel = outside.appendingPathComponent("sentinel")
        try ProtectedFiles.write(bytes, to: sentinel)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: sentinel)
        #expect(throws: EngineeringIssue.corruptCheckpoint) { _ = try store.checkpoints() }
        #expect(try Data(contentsOf: sentinel) == bytes)
        try FileManager.default.removeItem(at: file)
        try ProtectedFiles.write(bytes, to: file)

        let path = try EngineeringRelativePath("Sources/Actual.swift")
        let selection = try EngineeringSelection(projectID: project, workspaceID: UUID(), permissions: [.init(path: path, kind: .readSource)])
        let generic = try EngineeringPlan(selection: selection, objective: "generic unsupported plan", steps: [
            EngineeringStep(operation: .readSource(path: path), tokenCeiling: 64)])
        #expect(throws: EngineeringIssue.denied) {
            _ = try EngineeringJobCoordinator(plan: generic, store: store, budget: store)
        }
        #expect(try host.jobs().count == 1)
    }

    @Test func noRawUnknownFieldsAndOrphanHoldSettledOnlyAsNotDispatched() throws {
        let directory = isolated()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = ProfileKeys(), project = UUID(), store = EncryptedEngineeringStorage(directory: directory, keys: keys)
        let host = EngineeringDryRunHost(repository: store)
        let id = try host.create(projectID: project, selectedProjects: [project], preset: .inspect, ownerConfirmed: true)
        let job = try EngineeringJobCoordinator.restore(jobID: id, store: store, budget: store)
        let grant = EngineeringWorkspaceGrant(jobID: id, selection: job.checkpoint.plan.selection, expires: Date().addingTimeInterval(60))
        try job.activate(grant: grant)
        let step = try #require(job.checkpoint.plan.steps.first)
        let request = EngineeringBudgetRequest(contour: .engineering, jobID: id, stepID: step.id, tokenCeiling: step.tokenCeiling)
        let hold = try store.reserve(request)
        #expect(try store.reserve(request) == hold)
        #expect(throws: EngineeringIssue.budgetDenied) { try store.settle(hold, outcome: .completed(actualTokens: 1)) }
        let newHost = EngineeringDryRunHost(repository: EncryptedEngineeringStorage(directory: directory, keys: keys))
        let cancelled = try newHost.cancel(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(cancelled.status == .cancelled)
        try store.settle(hold, outcome: .notDispatched)
        #expect(throws: EngineeringIssue.budgetDenied) { _ = try store.reserve(request) }

        let cleanPlan = try EngineeringDryRunCatalog.plan(projectID: project, preset: .inspect)
        // Capture the initial canonical shape from another encrypted store.
        let otherDirectory = isolated()
        defer { try? FileManager.default.removeItem(at: otherDirectory) }
        let other = EncryptedEngineeringStorage(directory: otherDirectory, keys: keys)
        _ = try EngineeringJobCoordinator(plan: cleanPlan, store: other, budget: other)
        let loaded = try other.load(jobID: cleanPlan.id)
        let bytes = try #require(loaded)
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["unexpected_source_content"] = "fixture-secret-never-store"
        let injected = try JSONSerialization.data(withJSONObject: object)
        try store.save(jobID: cleanPlan.id, expectedRevision: nil, checkpoint: injected)
        let stillLoaded = try store.load(jobID: cleanPlan.id)
        let cleanBytes = try #require(stillLoaded)
        #expect(!String(decoding: cleanBytes, as: UTF8.self).contains("fixture-secret-never-store"))
    }
}
