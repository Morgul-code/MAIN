import Foundation
import Testing
@testable import MainCore

@MainActor private final class DryRunHostFixture: EngineeringJobRepository {
    var values: [UUID: Data] = [:]
    var reservations: [UUID: EngineeringBudgetReservation] = [:]
    var settled: [UUID: EngineeringBudgetSettlement] = [:]
    var loseSettlement = false
    func checkpoints() throws -> [EngineeringCheckpoint] { try values.values.map(EngineeringCheckpointCodec.decode) }
    func load(jobID: UUID) throws -> Data? { values[jobID] }
    func save(jobID: UUID, expectedRevision: Int?, checkpoint: Data) throws {
        let prior = try values[jobID].map { try EngineeringCheckpointCodec.decode($0).revision }
        let candidate = try EngineeringCheckpointCodec.decode(checkpoint)
        guard prior == expectedRevision, candidate.plan.id == jobID,
              candidate.revision == (expectedRevision.map { $0 + 1 } ?? 0) else { throw EngineeringIssue.staleCheckpoint }
        try EngineeringDryRunCatalog.validate(candidate)
        values[jobID] = checkpoint
    }
    func reserve(_ request: EngineeringBudgetRequest) throws -> EngineeringBudgetReservation {
        if let prior = reservations[request.stepID] { return prior }
        let value = EngineeringBudgetReservation(request: request)
        reservations[request.stepID] = value
        return value
    }
    func settle(_ reservation: EngineeringBudgetReservation, outcome: EngineeringBudgetSettlement) throws {
        if loseSettlement { throw EngineeringIssue.settlementPending }
        if let prior = settled[reservation.id], prior != outcome { throw EngineeringIssue.budgetDenied }
        settled[reservation.id] = outcome
    }
}

@MainActor struct EngineeringDryRunHostTests {
    @Test func explicitVirtualSelectionAndZeroTokensAcrossWholeExample() throws {
        let repo = DryRunHostFixture(), host = EngineeringDryRunHost(repository: repo), project = UUID()
        #expect(throws: EngineeringIssue.denied) {
            _ = try host.create(projectID: project, selectedProjects: [project], preset: .full, ownerConfirmed: false)
        }
        #expect(throws: EngineeringIssue.denied) {
            _ = try host.create(projectID: project, selectedProjects: [UUID()], preset: .full, ownerConfirmed: true)
        }
        let id = try host.create(projectID: project, selectedProjects: [project], preset: .full, ownerConfirmed: true)
        let plans = try host.jobs()
        #expect(plans.count == 1 && plans.first?.status == .paused)
        #expect(plans.first?.plan.selection.projectID == project)
        #expect(throws: EngineeringIssue.denied) {
            _ = try host.run(jobID: id, selectedProjects: [project], ownerConfirmed: false)
        }
        #expect(throws: EngineeringIssue.denied) {
            _ = try host.run(jobID: id, selectedProjects: [], ownerConfirmed: true)
        }
        let result = try host.run(jobID: id, selectedProjects: [project], ownerConfirmed: true, all: true)
        #expect(result.status == .complete && result.records.count == 3)
        #expect(result.records.allSatisfy { $0.receipt.actualTokens == 0 })
        #expect(repo.reservations.count == 3 && repo.settled.values.allSatisfy { $0 == .completed(actualTokens: 0) })
        #expect(throws: EngineeringIssue.wrongState) {
            _ = try host.run(jobID: id, selectedProjects: [project], ownerConfirmed: true, all: true)
        }
    }

    @Test func reopenBetweenStepsAndCancelNoSecondDispatch() throws {
        let repo = DryRunHostFixture(), project = UUID()
        let first = EngineeringDryRunHost(repository: repo)
        let id = try first.create(projectID: project, selectedProjects: [project], preset: .full, ownerConfirmed: true)
        let partial = try first.run(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(partial.status == .ready && partial.records.count == 1)
        let second = EngineeringDryRunHost(repository: repo)
        let stopped = try second.cancel(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(stopped.status == .cancelled && stopped.records.count == 1 && repo.reservations.count == 1)
        #expect(throws: EngineeringIssue.wrongState) {
            _ = try second.run(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        }
    }

    @Test func accountingRecoveryOnlyAndExplicitUnknown() throws {
        let repo = DryRunHostFixture(), project = UUID(), host = EngineeringDryRunHost(repository: repo)
        let id = try host.create(projectID: project, selectedProjects: [project], preset: .planChanges, ownerConfirmed: true)
        repo.loseSettlement = true
        #expect(throws: EngineeringIssue.settlementPending) {
            _ = try host.run(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        }
        #expect(try host.jobs().first?.status == .pendingSettlement)
        #expect(throws: EngineeringIssue.wrongState) {
            _ = try host.run(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        }
        repo.loseSettlement = false
        let recovered = try host.retryAccounting(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(recovered.status == .paused && recovered.records.count == 1 && repo.reservations.count == 1)
        // Simulate process loss after checkpoint + claim, no receipt.
        let interrupted = try EngineeringJobCoordinator.restore(jobID: id, store: repo, budget: repo)
        try interrupted.activate(grant: .init(jobID: id, selection: interrupted.checkpoint.plan.selection, expires: Date().addingTimeInterval(60)))
        let permit = try interrupted.prepareNext()
        try interrupted.claim(permit)
        #expect(throws: EngineeringIssue.denied) {
            _ = try host.reconcileUnknown(jobID: id, selectedProjects: [project], ownerConfirmed: false)
        }
        let unknown = try host.reconcileUnknown(jobID: id, selectedProjects: [project], ownerConfirmed: true)
        #expect(unknown.status == .uncertain && unknown.records.count == 2 && repo.reservations.count == 2)
        #expect(repo.settled[permit.reservation.id] == .unknown)
    }

    @Test func arbitraryPlanAndReceiptCannotEnterDryRunCatalog() throws {
        let project = UUID(), path = try EngineeringRelativePath("Sources/Actual.swift")
        let selection = try EngineeringSelection(projectID: project, workspaceID: UUID(), permissions: [.init(path: path, kind: .readSource)])
        let plan = try EngineeringPlan(selection: selection, objective: "not a synthetic template", steps: [
            EngineeringStep(operation: .readSource(path: path), tokenCeiling: 64)])
        let repo = DryRunHostFixture()
        #expect(throws: EngineeringIssue.denied) {
            _ = try EngineeringJobCoordinator(plan: plan, store: repo, budget: repo)
        }
        let host = EngineeringDryRunHost(repository: repo)
        let id = try host.create(projectID: project, selectedProjects: [project], preset: .inspect, ownerConfirmed: true)
        let job = try EngineeringJobCoordinator.restore(jobID: id, store: repo, budget: repo)
        try job.activate(grant: .init(jobID: id, selection: job.checkpoint.plan.selection, expires: Date().addingTimeInterval(60)))
        let permit = try job.prepareNext()
        try job.claim(permit)
        let fake = EngineeringReceipt(jobID: id, stepID: permit.step.id, reservationID: permit.reservation.id,
            outcome: .sourceMetadata(digest: String(repeating: "a", count: 64), byteCount: 18), actualTokens: 0)
        #expect(throws: EngineeringIssue.invalidReceipt) { try job.receive(fake) }
        #expect(job.checkpoint.status == .awaitingReceipt)
    }
}
