import Foundation
import Testing
@testable import MainCore

@MainActor private final class EngineeringStoreFixture: EngineeringCheckpointStore {
    var values: [UUID: Data] = [:]
    var denyNextSave = false
    func load(jobID: UUID) throws -> Data? { values[jobID] }
    func save(jobID: UUID, expectedRevision: Int?, checkpoint: Data) throws {
        if denyNextSave { denyNextSave = false; throw EngineeringIssue.staleCheckpoint }
        let current = try values[jobID].map { try EngineeringCheckpointCodec.decode($0).revision }
        let candidate = try EngineeringCheckpointCodec.decode(checkpoint)
        guard candidate.plan.id == jobID, current == expectedRevision,
              candidate.revision == (expectedRevision.map { $0 + 1 } ?? 0) else { throw EngineeringIssue.staleCheckpoint }
        values[jobID] = checkpoint
    }
}
@MainActor private final class EngineeringBudgetFixture: EngineeringBudgetHooks {
    var requests: [EngineeringBudgetRequest] = []
    var settlements: [UUID: EngineeringBudgetSettlement] = [:]
    var reservations: [UUID: EngineeringBudgetReservation] = [:]
    var denyReserve = false
    var denySettlement = false
    func reserve(_ request: EngineeringBudgetRequest) throws -> EngineeringBudgetReservation {
        if denyReserve { throw EngineeringIssue.budgetDenied }
        requests.append(request)
        if let prior = reservations[request.stepID], settlements[prior.id] == nil { return prior }
        let value = EngineeringBudgetReservation(request: request)
        reservations[request.stepID] = value
        return value
    }
    func settle(_ reservation: EngineeringBudgetReservation, outcome: EngineeringBudgetSettlement) throws {
        if denySettlement { throw EngineeringIssue.settlementPending }
        if let existing = settlements[reservation.id], existing != outcome { throw EngineeringIssue.invalidReceipt }
        settlements[reservation.id] = outcome
    }
}

/// Tests real atomic synthetic checkpoint bytes in an isolated temporary folder.
/// Neither this fixture nor the production coordinator opens project files.
@MainActor private final class EngineeringDiskFixture: EngineeringCheckpointStore {
    let directory: URL
    init(directory: URL) { self.directory = directory }
    private func location(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    func load(jobID: UUID) throws -> Data? {
        let path = location(jobID)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try Data(contentsOf: path)
    }
    func save(jobID: UUID, expectedRevision: Int?, checkpoint: Data) throws {
        let current = try load(jobID: jobID).map { try EngineeringCheckpointCodec.decode($0).revision }
        let candidate = try EngineeringCheckpointCodec.decode(checkpoint)
        guard candidate.plan.id == jobID, current == expectedRevision,
              candidate.revision == (expectedRevision.map { $0 + 1 } ?? 0) else { throw EngineeringIssue.staleCheckpoint }
        try checkpoint.write(to: location(jobID), options: .atomic)
    }
}

@MainActor struct EngineeringJobTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let digest = String(repeating: "a", count: 64)
    private func plan() throws -> EngineeringPlan {
        let path = try EngineeringRelativePath("Sources/Example.swift")
        let selection = try EngineeringSelection(projectID: UUID(), workspaceID: UUID(), permissions: [
            .init(path: path, kind: .readSource), .init(path: path, kind: .proposeEdit), .init(path: path, kind: .proposeTests)])
        return try EngineeringPlan(selection: selection, objective: "Inspect synthetic module", steps: [
            EngineeringStep(operation: .readSource(path: path), tokenCeiling: 100),
            EngineeringStep(operation: .proposeEdit(path: path, objective: "Propose bounded edit"), tokenCeiling: 200),
            EngineeringStep(operation: .proposeTests(paths: [path], kind: .regression, objective: "Propose checks"), tokenCeiling: 300)])
    }
    private func grant(_ plan: EngineeringPlan, expires: Date? = nil) -> EngineeringWorkspaceGrant {
        .init(jobID: plan.id, selection: plan.selection, expires: expires ?? start.addingTimeInterval(3600))
    }
    private func setup() throws -> (EngineeringJobCoordinator, EngineeringStoreFixture, EngineeringBudgetFixture) {
        let store = EngineeringStoreFixture(), budget = EngineeringBudgetFixture(), plan = try plan()
        let job = try EngineeringJobCoordinator(plan: plan, store: store, budget: budget)
        try job.activate(grant: grant(plan), now: start)
        return (job, store, budget)
    }
    private func receipt(_ permit: EngineeringDispatchPermit, outcome: EngineeringReceiptOutcome,
                         tokens: Int? = 10) -> EngineeringReceipt {
        .init(jobID: permit.jobID, stepID: permit.step.id, reservationID: permit.reservation.id,
              outcome: outcome, actualTokens: tokens)
    }
    @Test func safeExactRelativePathsAndPlanPermissionBounds() throws {
        for unsafe in ["", "/tmp/file", "../file", "src/../file", "a//b", "a/.", "C:\\file", "a\\b",
                       ".git/config", "src/.env", "src/secret.pem", "src/id_rsa", "a%2fb", "https://example.com/a",
                       String(repeating: "x", count: 81), "a/", "a b"] {
            #expect(throws: EngineeringIssue.unsafePath) { _ = try EngineeringRelativePath(unsafe) }
        }
        let p = try plan(), other = try EngineeringRelativePath("Sources/Unapproved.swift")
        let step = try EngineeringStep(operation: .readSource(path: other), tokenCeiling: 100)
        #expect(throws: EngineeringIssue.invalidPlan) {
            _ = try EngineeringPlan(selection: p.selection, objective: "outside grant", steps: [step])
        }
        #expect(throws: EngineeringIssue.invalidPlan) {
            _ = try EngineeringStep(operation: .readSource(path: other), tokenCeiling: 8_193)
        }
        #expect(throws: EngineeringIssue.invalidPlan) {
            _ = try EngineeringPlan(selection: p.selection, objective: "duplicate", steps: [p.steps[0], p.steps[0]])
        }
        #expect(throws: EngineeringIssue.invalidPlan) {
            _ = try EngineeringStep(operation: .proposeTests(paths: [other, other], kind: .unit, objective: "duplicate paths"), tokenCeiling: 10)
        }
    }

    @Test func happyPathOnlyMetadataAndDryRunOperations() throws {
        let (job, store, budget) = try setup()
        let p1 = try job.prepareNext(now: start)
        #expect(job.checkpoint.status == .awaitingReceipt && budget.requests.count == 1)
        #expect(budget.requests[0].contour == .engineering && budget.requests[0].tokenCeiling == 100)
        #expect(throws: EngineeringIssue.wrongState) { try job.receive(receipt(p1, outcome: .sourceMetadata(digest: digest, byteCount: 123))) }
        try job.claim(p1, now: start)
        #expect(throws: EngineeringIssue.denied) { try job.claim(p1, now: start) }
        try job.receive(receipt(p1, outcome: .sourceMetadata(digest: digest, byteCount: 123)))
        let p2 = try job.prepareNext(now: start)
        try job.claim(p2, now: start)
        try job.receive(receipt(p2, outcome: .editPreview(baseDigest: digest, previewDigest: String(repeating: "b", count: 64))))
        let p3 = try job.prepareNext(now: start)
        try job.claim(p3, now: start)
        try job.receive(receipt(p3, outcome: .testPlanPreview(digest: digest, caseCount: 5)))
        #expect(job.checkpoint.status == .complete && job.checkpoint.records.count == 3)
        #expect(budget.settlements.values.allSatisfy { $0 == .completed(actualTokens: 10) })
        let stored = try store.load(jobID: p1.jobID)
        let persisted = try #require(stored)
        #expect(try EngineeringCheckpointCodec.decode(persisted) == job.checkpoint)
        #expect(throws: EngineeringIssue.wrongState) { _ = try job.prepareNext(now: start) }
    }

    @Test func expiredWrongWorkspaceAndBudgetDenialNoPermit() throws {
        let plan = try plan(), store = EngineeringStoreFixture(), budget = EngineeringBudgetFixture()
        let job = try EngineeringJobCoordinator(plan: plan, store: store, budget: budget)
        let other = try EngineeringSelection(projectID: plan.selection.projectID, workspaceID: UUID(), permissions: plan.selection.permissions)
        let wrong = EngineeringWorkspaceGrant(jobID: plan.id, selection: other, expires: start.addingTimeInterval(3600))
        #expect(throws: EngineeringIssue.denied) { try job.activate(grant: wrong, now: start) }
        #expect(throws: EngineeringIssue.denied) { try job.activate(grant: grant(plan, expires: start), now: start) }
        #expect(throws: EngineeringIssue.wrongState) { _ = try job.prepareNext(now: start) }
        try job.activate(grant: grant(plan, expires: start.addingTimeInterval(1)), now: start)
        #expect(throws: EngineeringIssue.expired) { _ = try job.prepareNext(now: start.addingTimeInterval(2)) }
        try job.activate(grant: grant(plan), now: start)
        budget.denyReserve = true
        #expect(throws: EngineeringIssue.budgetDenied) { _ = try job.prepareNext(now: start) }
        #expect(job.checkpoint.status == .ready && job.checkpoint.active == nil)
    }

    @Test func restartLosesGrantAndNeverRepeatsInflightReceipt() throws {
        let (job, store, budget) = try setup(), plan = job.checkpoint.plan
        let paused = try EngineeringJobCoordinator.restore(jobID: plan.id, store: store, budget: budget)
        #expect(paused.checkpoint.status == .paused)
        #expect(throws: EngineeringIssue.wrongState) { _ = try paused.prepareNext(now: start) }
        try paused.activate(grant: grant(plan), now: start)
        let permit = try paused.prepareNext(now: start)
        try paused.claim(permit, now: start)
        let restored = try EngineeringJobCoordinator.restore(jobID: plan.id, store: store, budget: budget)
        #expect(restored.checkpoint.status == .needsReconciliation)
        #expect(throws: EngineeringIssue.wrongState) { _ = try restored.prepareNext(now: start) }
        #expect(throws: EngineeringIssue.denied) { try restored.abandonUnknown(ownerConfirmed: false) }
        try restored.abandonUnknown(ownerConfirmed: true)
        #expect(restored.checkpoint.status == .uncertain && budget.requests.count == 1)
        #expect(budget.settlements[permit.reservation.id] == .unknown)
        #expect(throws: EngineeringIssue.wrongState) { _ = try restored.prepareNext(now: start) }
    }

    @Test func cancellationAndReconciliationPreserveRealReceipt() throws {
        let (job, store, budget) = try setup(), plan = job.checkpoint.plan
        let permit = try job.prepareNext(now: start)
        try job.claim(permit, now: start)
        try job.cancel()
        #expect(job.checkpoint.status == .needsReconciliation)
        #expect(throws: EngineeringIssue.denied) {
            try job.reconcile(receipt(permit, outcome: .sourceMetadata(digest: digest, byteCount: 12)), ownerConfirmed: false)
        }
        let restored = try EngineeringJobCoordinator.restore(jobID: plan.id, store: store, budget: budget)
        try restored.reconcile(receipt(permit, outcome: .sourceMetadata(digest: digest, byteCount: 12)), ownerConfirmed: true)
        #expect(restored.checkpoint.status == .cancelled && restored.checkpoint.records.count == 1)
        #expect(budget.settlements[permit.reservation.id] == .completed(actualTokens: 10))
        let (other, _, _) = try setup()
        let unclaimed = try other.prepareNext(now: start)
        try other.cancel()
        #expect(throws: EngineeringIssue.denied) { try other.claim(unclaimed, now: start) }
        try other.abandonUnknown(ownerConfirmed: true)
        #expect(other.checkpoint.status == .uncertain)
    }

    @Test func forgedReceiptAndUnknownUsageDoNotPermitAnotherAction() throws {
        let (job, _, budget) = try setup()
        let permit = try job.prepareNext(now: start)
        try job.claim(permit, now: start)
        for bad in [
            receipt(permit, outcome: .editPreview(baseDigest: digest, previewDigest: digest)),
            receipt(permit, outcome: .sourceMetadata(digest: "not-sha", byteCount: 3)),
            receipt(permit, outcome: .sourceMetadata(digest: digest, byteCount: 262_145)),
            receipt(permit, outcome: .sourceMetadata(digest: digest, byteCount: 3), tokens: 101),
            .init(jobID: UUID(), stepID: permit.step.id, reservationID: permit.reservation.id,
                  outcome: .sourceMetadata(digest: digest, byteCount: 3), actualTokens: 1)
        ] {
            #expect(throws: EngineeringIssue.invalidReceipt) { try job.receive(bad) }
        }
        #expect(job.checkpoint.status == .awaitingReceipt && budget.settlements.isEmpty)
        try job.receive(receipt(permit, outcome: .failed(.unavailable), tokens: nil))
        #expect(job.checkpoint.status == .failed && budget.settlements[permit.reservation.id] == .failed(actualTokens: nil))
        #expect(throws: EngineeringIssue.wrongState) { _ = try job.prepareNext(now: start) }
    }

    @Test func settlementDurablyRecordedBeforeRetryAndNoDuplicateWork() throws {
        let (job, store, budget) = try setup(), plan = job.checkpoint.plan
        let permit = try job.prepareNext(now: start)
        try job.claim(permit, now: start)
        budget.denySettlement = true
        #expect(throws: EngineeringIssue.settlementPending) {
            try job.receive(receipt(permit, outcome: .sourceMetadata(digest: digest, byteCount: 123), tokens: nil))
        }
        #expect(job.checkpoint.status == .pendingSettlement)
        let restored = try EngineeringJobCoordinator.restore(jobID: plan.id, store: store, budget: budget)
        #expect(throws: EngineeringIssue.wrongState) { _ = try restored.prepareNext(now: start) }
        budget.denySettlement = false
        // CAS failure after acknowledgement must allow idempotent accounting replay.
        store.denyNextSave = true
        #expect(throws: EngineeringIssue.staleCheckpoint) { try restored.finishSettlement() }
        #expect(budget.settlements[permit.reservation.id] == .unknown)
        try restored.finishSettlement()
        #expect(restored.checkpoint.status == .paused && restored.checkpoint.records.count == 1 && budget.requests.count == 1)
        try restored.activate(grant: grant(plan), now: start)
        let next = try restored.prepareNext(now: start)
        #expect(next.step.id == plan.steps[1].id)
    }

    @Test func failedCheckpointAndStaleConcurrentClaimCannotExecute() throws {
        let (job, store, budget) = try setup(), plan = job.checkpoint.plan
        store.denyNextSave = true
        #expect(throws: EngineeringIssue.staleCheckpoint) { _ = try job.prepareNext(now: start) }
        #expect(job.checkpoint.status == .ready && job.checkpoint.active == nil)
        #expect(budget.settlements.values.contains(.notDispatched))
        // New isolated fixture; an old coordinator may have retained a permit
        // but restart changes durable revision and revokes its right to claim.
        let (other, otherStore, otherBudget) = try setup()
        let permit = try other.prepareNext(now: start)
        let restored = try EngineeringJobCoordinator.restore(jobID: other.checkpoint.plan.id, store: otherStore, budget: otherBudget)
        #expect(restored.checkpoint.status == .needsReconciliation)
        #expect(throws: EngineeringIssue.staleCheckpoint) { try other.claim(permit, now: start) }
        let stored = try store.load(jobID: plan.id)
        let persisted = try #require(stored)
        #expect(try EngineeringCheckpointCodec.decode(persisted) == job.checkpoint)
    }

    @Test func syntheticDiskCheckpointReopensAndReconcilesWithoutExecution() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("main-engineering-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let budget = EngineeringBudgetFixture(), plan = try plan()
        let store = EngineeringDiskFixture(directory: directory)
        let first = try EngineeringJobCoordinator(plan: plan, store: store, budget: budget)
        try first.activate(grant: grant(plan), now: start)
        let permit = try first.prepareNext(now: start)
        try first.claim(permit, now: start)
        let reopenedStore = EngineeringDiskFixture(directory: directory)
        let second = try EngineeringJobCoordinator.restore(jobID: plan.id, store: reopenedStore, budget: budget)
        #expect(second.checkpoint.status == .needsReconciliation)
        try second.reconcile(receipt(permit, outcome: .sourceMetadata(digest: digest, byteCount: 9)), ownerConfirmed: true)
        #expect(second.checkpoint.status == .paused && second.checkpoint.records.count == 1)
        let third = try EngineeringJobCoordinator.restore(jobID: plan.id, store: EngineeringDiskFixture(directory: directory), budget: budget)
        #expect(third.checkpoint.records.count == 1 && budget.requests.count == 1)
        #expect(throws: EngineeringIssue.wrongState) { _ = try third.prepareNext(now: start) }
    }

    @Test func corruptCheckpointRejectedAndNoGrantSerialized() throws {
        let (job, store, _) = try setup()
        let stored = try store.load(jobID: job.checkpoint.plan.id)
        let bytes = try #require(stored)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["grant"] == nil && json["outstandingPermit"] == nil)
        var corrupted = json
        corrupted["version"] = 999
        #expect(throws: EngineeringIssue.corruptCheckpoint) {
            _ = try EngineeringCheckpointCodec.decode(JSONSerialization.data(withJSONObject: corrupted))
        }
        corrupted = json; corrupted["status"] = "complete"
        #expect(throws: EngineeringIssue.corruptCheckpoint) {
            _ = try EngineeringCheckpointCodec.decode(JSONSerialization.data(withJSONObject: corrupted))
        }
        #expect(throws: EngineeringIssue.corruptCheckpoint) {
            _ = try EngineeringCheckpointCodec.decode(Data(repeating: 65, count: 128_001))
        }
    }
}
