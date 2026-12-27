import Foundation

/// Only explicitly selected virtual fixtures. No project names, user-entered
/// paths, source, credentials, or model prompts are captured in this format.
package enum EngineeringDryRunPreset: String, CaseIterable, Identifiable, Sendable {
    case full = "Весь синтетический цикл"
    case inspect = "Метаданные примера"
    case planChanges = "Эскиз правки и план тестов"
    package var id: String { rawValue }
}

/// Native storage and test fixtures use the same narrow interface. The
/// coordinator owns revision/state and reserve-before-permit semantics.
@MainActor package protocol EngineeringJobRepository: EngineeringCheckpointStore, EngineeringBudgetHooks {
    func checkpoints() throws -> [EngineeringCheckpoint]
}

/// A reserved template, never interpreted as an actual project path.
/// Fixed digests are SHA-256 of documented fictional data in the ADR;
/// no file is opened, read, written or executed, including fixture paths.
enum EngineeringDryRunCatalog {
    private static let sourceDigest = "b99bad590d99400b25c12c5f30bfbebbaeed74b4ce0f3ea849c6708d0e3f3073"
    private static let previewDigest = "d20bfa7b2a3a92bcf6d5264ae95a85a8ae136fb48024cd5b51f8fd35fd358011"
    private static let testDigest = "9a85d39dfae6cbb2984574bf2486a8b7dd77b5b67400c9d1a5c02d58dc693884"

    private static func operations(_ preset: EngineeringDryRunPreset) throws -> [EngineeringOperation] {
        let path = try EngineeringRelativePath("Fixture/Example.swift")
        let read = EngineeringOperation.readSource(path: path)
        let edit = EngineeringOperation.proposeEdit(path: path, objective: "Synthetic type annotation preview")
        let tests = EngineeringOperation.proposeTests(paths: [path], kind: .regression, objective: "Synthetic equality and result type checks")
        switch preset {
        case .full: return [read, edit, tests]
        case .inspect: return [read]
        case .planChanges: return [edit, tests]
        }
    }
    private static func permission(_ operation: EngineeringOperation) -> EngineeringPermission {
        switch operation {
        case .readSource(let path): .init(path: path, kind: .readSource)
        case .proposeEdit(let path, _): .init(path: path, kind: .proposeEdit)
        case .proposeTests(let paths, _, _): .init(path: paths[0], kind: .proposeTests)
        }
    }
    private static func ceiling(_ operation: EngineeringOperation) -> Int {
        switch operation { case .readSource: 64; case .proposeEdit: 128; case .proposeTests: 128 }
    }
    private static func objective(_ preset: EngineeringDryRunPreset) -> String {
        switch preset {
        case .full: "MAIN synthetic dry-run: inspection, edit preview, test plan"
        case .inspect: "MAIN synthetic dry-run: inspection"
        case .planChanges: "MAIN synthetic dry-run: edit preview, test plan"
        }
    }

    static func plan(projectID: UUID, preset: EngineeringDryRunPreset) throws -> EngineeringPlan {
        let operations = try operations(preset)
        let selection = try EngineeringSelection(projectID: projectID, workspaceID: UUID(),
            permissions: Set(operations.map(permission)))
        return try EngineeringPlan(selection: selection, objective: objective(preset),
            steps: operations.map { try EngineeringStep(operation: $0, tokenCeiling: ceiling($0)) })
    }

    static func preset(for plan: EngineeringPlan) -> EngineeringDryRunPreset? {
        for preset in EngineeringDryRunPreset.allCases {
            guard let operations = try? operations(preset), plan.objective == objective(preset),
                  plan.steps.map(\.operation) == operations,
                  plan.steps.map(\.tokenCeiling) == operations.map(ceiling),
                  plan.selection.permissions == Set(operations.map(permission)) else { continue }
            return preset
        }
        return nil
    }
    static func outcome(for operation: EngineeringOperation) -> EngineeringReceiptOutcome {
        switch operation {
        case .readSource: .sourceMetadata(digest: sourceDigest, byteCount: 18)
        case .proposeEdit: .editPreview(baseDigest: sourceDigest, previewDigest: previewDigest)
        case .proposeTests: .testPlanPreview(digest: testDigest, caseCount: 2)
        }
    }
    static func accepts(_ receipt: EngineeringReceipt, for operation: EngineeringOperation) -> Bool {
        switch receipt.outcome {
        case .unknown: receipt.actualTokens == nil
        case .failed: receipt.actualTokens == nil || receipt.actualTokens == 0
        default: receipt.outcome == outcome(for: operation) && receipt.actualTokens == 0
        }
    }
    static func settlement(for receipt: EngineeringReceipt) -> EngineeringBudgetSettlement {
        switch receipt.outcome {
        case .unknown: .unknown
        case .failed: .failed(actualTokens: receipt.actualTokens)
        default: .completed(actualTokens: 0)
        }
    }
    static func validate(_ checkpoint: EngineeringCheckpoint) throws {
        guard preset(for: checkpoint.plan) != nil else { throw EngineeringIssue.denied }
        for (index, record) in checkpoint.records.enumerated() {
            guard accepts(record.receipt, for: checkpoint.plan.steps[index].operation) else { throw EngineeringIssue.invalidReceipt }
        }
        if let active = checkpoint.active, let receipt = active.receipt {
            guard accepts(receipt, for: checkpoint.plan.steps[active.index].operation) else { throw EngineeringIssue.invalidReceipt }
        }
    }
}

/// Host for a local, bounded *simulation* only. It never uses the actual
/// project directory, project files, external tools or a language model.
/// Project selection is an opaque link for the user's dashboard, not access.
@MainActor package final class EngineeringDryRunHost {
    private let repository: any EngineeringJobRepository
    package init(repository: any EngineeringJobRepository) { self.repository = repository }

    package func jobs() throws -> [EngineeringCheckpoint] {
        let result = try repository.checkpoints()
        for job in result { try EngineeringDryRunCatalog.validate(job) }
        return result.sorted { $0.plan.id.uuidString < $1.plan.id.uuidString }
    }

    package func preset(for checkpoint: EngineeringCheckpoint) -> EngineeringDryRunPreset? {
        EngineeringDryRunCatalog.preset(for: checkpoint.plan)
    }
    package func create(projectID: UUID, selectedProjects: Set<UUID>, preset: EngineeringDryRunPreset,
                        ownerConfirmed: Bool) throws -> UUID {
        guard ownerConfirmed, selectedProjects.contains(projectID) else { throw EngineeringIssue.denied }
        let plan = try EngineeringDryRunCatalog.plan(projectID: projectID, preset: preset)
        _ = try EngineeringJobCoordinator(plan: plan, store: repository, budget: repository)
        return plan.id
    }

    private func open(jobID: UUID, selectedProjects: Set<UUID>) throws -> EngineeringJobCoordinator {
        guard let data = try repository.load(jobID: jobID) else { throw EngineeringIssue.corruptCheckpoint }
        let checkpoint = try EngineeringCheckpointCodec.decode(data)
        try EngineeringDryRunCatalog.validate(checkpoint)
        guard checkpoint.plan.id == jobID,
              selectedProjects.contains(checkpoint.plan.selection.projectID) else { throw EngineeringIssue.denied }
        return try EngineeringJobCoordinator.restore(jobID: jobID, store: repository, budget: repository)
    }

    /// One explicit click may perform at most three synthetic metadata steps.
    /// No background work. Start/restart requires current project selection,
    /// explicit confirmation and a fresh ephemeral virtual grant.
    package func run(jobID: UUID, selectedProjects: Set<UUID>, ownerConfirmed: Bool,
                     all: Bool = false, now: Date = .now) throws -> EngineeringCheckpoint {
        guard ownerConfirmed else { throw EngineeringIssue.denied }
        let job = try open(jobID: jobID, selectedProjects: selectedProjects)
        guard job.checkpoint.status == .paused else { throw EngineeringIssue.wrongState }
        let plan = job.checkpoint.plan
        let grant = EngineeringWorkspaceGrant(jobID: plan.id, selection: plan.selection, expires: now.addingTimeInterval(60))
        try job.activate(grant: grant, now: now)
        let maximum = all ? 3 : 1
        for _ in 0..<maximum {
            guard job.checkpoint.status == .ready else { break }
            let permit = try job.prepareNext(now: now)
            try job.claim(permit, now: now)
            // Deterministic receipt of fictional fixture metadata only.
            let receipt = EngineeringReceipt(jobID: permit.jobID, stepID: permit.step.id,
                reservationID: permit.reservation.id,
                outcome: EngineeringDryRunCatalog.outcome(for: permit.step.operation), actualTokens: 0)
            try job.receive(receipt)
        }
        return job.checkpoint
    }

    package func cancel(jobID: UUID, selectedProjects: Set<UUID>, ownerConfirmed: Bool) throws -> EngineeringCheckpoint {
        guard ownerConfirmed else { throw EngineeringIssue.denied }
        let job = try open(jobID: jobID, selectedProjects: selectedProjects)
        try job.cancel()
        return job.checkpoint
    }

    /// Unknown receipt is not reconstructed. Dry-run has no real file or model
    /// side effects, but checkpoint semantics still preserve uncertainty.
    package func reconcileUnknown(jobID: UUID, selectedProjects: Set<UUID>,
                                  ownerConfirmed: Bool) throws -> EngineeringCheckpoint {
        guard ownerConfirmed else { throw EngineeringIssue.denied }
        let job = try open(jobID: jobID, selectedProjects: selectedProjects)
        try job.abandonUnknown(ownerConfirmed: true)
        return job.checkpoint
    }
    package func retryAccounting(jobID: UUID, selectedProjects: Set<UUID>,
                                 ownerConfirmed: Bool) throws -> EngineeringCheckpoint {
        guard ownerConfirmed else { throw EngineeringIssue.denied }
        let job = try open(jobID: jobID, selectedProjects: selectedProjects)
        try job.finishSettlement()
        return job.checkpoint
    }
}
