import Foundation

/// A purely local engineering-planning contract. No shell, filesystem reader,
/// network, model invocation, executable command, or external operation exists here.
package enum EngineeringIssue: Error, Equatable, Sendable {
    case unsafePath, invalidPlan, denied, expired, wrongState, invalidReceipt
    case corruptCheckpoint, staleCheckpoint, budgetDenied, settlementPending
}

/// ASCII relative project paths only. These are names, not filesystem URLs.
/// A future trusted host must independently enforce its actual workspace root,
/// no symlink traversal, file-size limits and TOCTOU-safe opening.
package struct EngineeringRelativePath: Hashable, Codable, Sendable {
    package let value: String
    package init(_ value: String) throws {
        guard Self.valid(value) else { throw EngineeringIssue.unsafePath }
        self.value = value
    }
    private static func valid(_ value: String) -> Bool {
        guard (1...240).contains(value.utf8.count),
              value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || [45, 46, 95, 47].contains($0) }) else { return false }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...12).contains(components.count) else { return false }
        return components.allSatisfy { part in
            let name = String(part).lowercased()
            // Hidden/dot segments, VCS internals, local keys and configuration
            // are not admissible in a generic engineering grant.
            let blocked = ["credentials", "secrets", "keychain", "private_key", "id_rsa", "id_ed25519",
                           "node_modules", "vendor", "build", "dist", "target", "package-lock.json"]
            return !part.isEmpty && part.utf8.count <= 80 && !part.hasPrefix(".") &&
                !blocked.contains(name) && !name.hasSuffix(".pem") && !name.hasSuffix(".key") &&
                !name.hasSuffix(".p12") && !name.hasSuffix(".pfx") && !name.hasSuffix(".keystore")
        }
    }
    package init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }
    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

package enum EngineeringOperationKind: String, Codable, Hashable, Sendable {
    case readSource, proposeEdit, proposeTests
}
package enum EngineeringTestKind: String, Codable, Sendable, CaseIterable {
    case unit, integration, regression, staticAnalysis
}

/// Project IDs and workspace IDs are opaque stable identifiers from explicit
/// owner selection. No host paths or capability tokens are serialized.
package struct EngineeringPermission: Codable, Hashable, Sendable {
    package let path: EngineeringRelativePath
    package let kind: EngineeringOperationKind
    package init(path: EngineeringRelativePath, kind: EngineeringOperationKind) {
        self.path = path; self.kind = kind
    }
}
package struct EngineeringSelection: Codable, Equatable, Sendable {
    package let projectID: UUID
    package let workspaceID: UUID
    package let permissions: Set<EngineeringPermission>
    package init(projectID: UUID, workspaceID: UUID, permissions: Set<EngineeringPermission>) throws {
        guard (1...128).contains(permissions.count) else { throw EngineeringIssue.invalidPlan }
        self.projectID = projectID; self.workspaceID = workspaceID; self.permissions = permissions
    }
    fileprivate var valid: Bool { (1...128).contains(permissions.count) }
}

/// Exactly one of three bounded operation proposals. Neither edit nor test
/// means run: both return metadata for later owner review, not side effects.
package enum EngineeringOperation: Codable, Equatable, Sendable {
    case readSource(path: EngineeringRelativePath)
    case proposeEdit(path: EngineeringRelativePath, objective: String)
    case proposeTests(paths: [EngineeringRelativePath], kind: EngineeringTestKind, objective: String)

    fileprivate var permissions: Set<EngineeringPermission> {
        switch self {
        case .readSource(let path): [.init(path: path, kind: .readSource)]
        case .proposeEdit(let path, _): [.init(path: path, kind: .proposeEdit)]
        case .proposeTests(let paths, _, _): Set(paths.map { .init(path: $0, kind: .proposeTests) })
        }
    }
    fileprivate var valid: Bool {
        switch self {
        case .readSource: true
        case .proposeEdit(_, let objective): EngineeringPlan.validText(objective)
        case .proposeTests(let paths, _, let objective):
            (1...8).contains(paths.count) && Set(paths).count == paths.count && EngineeringPlan.validText(objective)
        }
    }
}

package struct EngineeringStep: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let operation: EngineeringOperation
    /// Conservative engineering budget envelope; not an actual charge.
    package let tokenCeiling: Int
    package init(id: UUID = UUID(), operation: EngineeringOperation, tokenCeiling: Int) throws {
        guard operation.valid, (1...8_192).contains(tokenCeiling) else { throw EngineeringIssue.invalidPlan }
        self.id = id; self.operation = operation; self.tokenCeiling = tokenCeiling
    }
    fileprivate var valid: Bool { operation.valid && (1...8_192).contains(tokenCeiling) }
}
package struct EngineeringPlan: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let selection: EngineeringSelection
    package let objective: String
    package let steps: [EngineeringStep]
    package init(id: UUID = UUID(), selection: EngineeringSelection, objective: String, steps: [EngineeringStep]) throws {
        self.id = id; self.selection = selection; self.objective = objective; self.steps = steps
        guard valid else { throw EngineeringIssue.invalidPlan }
    }
    fileprivate static func validText(_ value: String) -> Bool {
        (1...512).contains(value.utf8.count) && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
    fileprivate var valid: Bool {
        selection.valid && Self.validText(objective) && (1...16).contains(steps.count) &&
            Set(steps.map(\.id)).count == steps.count &&
            steps.allSatisfy { $0.valid && $0.operation.permissions.isSubset(of: selection.permissions) } &&
            steps.reduce(0, { $0 + $1.tokenCeiling }) <= 40_960
    }
}

/// Ephemeral authorization issued only by an explicitly reviewing trusted
/// host. It is not Codable and never recovered from checkpoint bytes.
package struct EngineeringWorkspaceGrant: Equatable, Sendable {
    package let id: UUID
    package let jobID: UUID
    package let selection: EngineeringSelection
    package let expires: Date
    package init(id: UUID = UUID(), jobID: UUID, selection: EngineeringSelection, expires: Date) {
        self.id = id; self.jobID = jobID; self.selection = selection; self.expires = expires
    }
    fileprivate func matches(_ plan: EngineeringPlan, now: Date) -> Bool {
        jobID == plan.id && selection == plan.selection && expires > now &&
            expires.timeIntervalSince(now) <= 24 * 60 * 60
    }
}

/// Independent resource pool. The conforming host must enforce a separate
/// engineering budget, idempotent OPEN reservation per job+step, and idempotent
/// settlement per reservation. A settled reservation may never be returned as
/// open. Unknown usage must conservatively consume or hold the entire ceiling;
/// abandoned pre-checkpoint holds must be recovered by the budget adapter.
/// No personal-assistant credential or budget.
package enum EngineeringBudgetContour: String, Codable, Sendable { case engineering }
package struct EngineeringBudgetRequest: Codable, Equatable, Sendable {
    package let contour: EngineeringBudgetContour
    package let jobID: UUID
    package let stepID: UUID
    package let tokenCeiling: Int
}
package struct EngineeringBudgetReservation: Codable, Equatable, Sendable {
    package let id: UUID
    package let request: EngineeringBudgetRequest
    package init(id: UUID = UUID(), request: EngineeringBudgetRequest) { self.id = id; self.request = request }
}
package enum EngineeringBudgetSettlement: Codable, Equatable, Sendable {
    case completed(actualTokens: Int)
    case failed(actualTokens: Int?)
    case unknown
    case notDispatched
}
@MainActor package protocol EngineeringBudgetHooks: AnyObject {
    /// Reserve exactly the envelope or throw; no automatic paid route. Returning
    /// a previously settled reservation is a contract violation. Known-not-dispatched
    /// holds may be reopened only as a distinct reservation after explicit admission.
    func reserve(_ request: EngineeringBudgetRequest) throws -> EngineeringBudgetReservation
    /// Idempotent. Return only after durable acknowledgement; throwing keeps
    /// an unresolved reservation visible and blocks additional dispatches.
    func settle(_ reservation: EngineeringBudgetReservation, outcome: EngineeringBudgetSettlement) throws
}

package enum EngineeringReceiptIssue: String, Codable, Sendable {
    case unavailable, rejected, invalidInput, cancelledByHost, incompletePreview
}
package enum EngineeringReceiptOutcome: Codable, Equatable, Sendable {
    case sourceMetadata(digest: String, byteCount: Int)
    case editPreview(baseDigest: String, previewDigest: String)
    case testPlanPreview(digest: String, caseCount: Int)
    case failed(EngineeringReceiptIssue)
    case unknown
}
/// Receipts contain evidence metadata and bounded usage only, never source
/// contents, diff contents, shell output, credentials or provider error text.
package struct EngineeringReceipt: Codable, Equatable, Sendable {
    package let jobID: UUID
    package let stepID: UUID
    package let reservationID: UUID
    package let outcome: EngineeringReceiptOutcome
    package let actualTokens: Int?
    package init(jobID: UUID, stepID: UUID, reservationID: UUID,
                 outcome: EngineeringReceiptOutcome, actualTokens: Int?) {
        self.jobID = jobID; self.stepID = stepID; self.reservationID = reservationID
        self.outcome = outcome; self.actualTokens = actualTokens
    }
    private static func digest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    fileprivate func valid(plan: EngineeringPlan, step: EngineeringStep, reservation: EngineeringBudgetReservation) -> Bool {
        guard jobID == plan.id && stepID == step.id && reservationID == reservation.id,
              actualTokens.map({ (0...step.tokenCeiling).contains($0) }) ?? true else { return false }
        switch (step.operation, outcome) {
        case (_, .unknown): return actualTokens == nil
        case (_, .failed): return true
        case (.readSource, .sourceMetadata(let digest, let count)):
            return Self.digest(digest) && (0...262_144).contains(count)
        case (.proposeEdit, .editPreview(let base, let preview)):
            return Self.digest(base) && Self.digest(preview)
        case (.proposeTests, .testPlanPreview(let digest, let count)):
            return Self.digest(digest) && (1...100).contains(count)
        default: return false
        }
    }
    fileprivate var settlement: EngineeringBudgetSettlement {
        switch outcome {
        case .unknown: .unknown
        case .failed: .failed(actualTokens: actualTokens)
        default:
            if let actualTokens { .completed(actualTokens: actualTokens) }
            else { .unknown }
        }
    }
    fileprivate var successful: Bool {
        switch outcome { case .sourceMetadata, .editPreview, .testPlanPreview: true; default: false }
    }
}
package enum EngineeringJobStatus: String, Codable, Sendable {
    case paused, ready, awaitingReceipt, needsReconciliation, pendingSettlement, complete, failed, cancelled, uncertain
    package var terminal: Bool {
        [.complete, .failed, .cancelled, .uncertain].contains(self)
    }
}
package struct EngineeringStepRecord: Codable, Equatable, Sendable {
    package let reservation: EngineeringBudgetReservation
    package let receipt: EngineeringReceipt
}
package struct EngineeringActiveStep: Codable, Equatable, Sendable {
    package let index: Int
    package let reservation: EngineeringBudgetReservation
    package fileprivate(set) var receipt: EngineeringReceipt?
}

/// Versioned checkpoint: logically durable and CAS-updated by the adapter.
/// Grants and dispatch permits are never serialized. Store must be private
/// and authenticated/encrypted by host; codec itself is not encryption.
package struct EngineeringCheckpoint: Codable, Equatable, Sendable {
    package let version: Int
    package fileprivate(set) var revision: Int
    package let plan: EngineeringPlan
    package fileprivate(set) var status: EngineeringJobStatus
    package fileprivate(set) var cancellationRequested: Bool
    package fileprivate(set) var records: [EngineeringStepRecord]
    package fileprivate(set) var active: EngineeringActiveStep?

    fileprivate init(plan: EngineeringPlan) {
        version = 1; revision = 0; self.plan = plan
        status = .paused; cancellationRequested = false; records = []; active = nil
    }
    fileprivate func budgetRequest(for step: EngineeringStep) -> EngineeringBudgetRequest {
        .init(contour: .engineering, jobID: plan.id, stepID: step.id, tokenCeiling: step.tokenCeiling)
    }
    fileprivate var valid: Bool {
        guard version == 1, (0...1_000_000).contains(revision), plan.valid,
              records.count <= plan.steps.count else { return false }
        var reservations = Set<UUID>()
        for (index, record) in records.enumerated() {
            let step = plan.steps[index]
            guard reservations.insert(record.reservation.id).inserted,
                  record.reservation.request == budgetRequest(for: step),
                  record.receipt.valid(plan: plan, step: step, reservation: record.reservation),
                  index == records.count - 1 || record.receipt.successful else { return false }
        }
        let allSuccessful = records.allSatisfy(\.receipt.successful)
        if let active {
            guard allSuccessful, active.index == records.count, active.index < plan.steps.count,
                  reservations.insert(active.reservation.id).inserted,
                  active.reservation.request == budgetRequest(for: plan.steps[active.index]) else { return false }
            if let receipt = active.receipt {
                guard status == .pendingSettlement,
                      receipt.valid(plan: plan, step: plan.steps[active.index], reservation: active.reservation) else { return false }
            } else {
                guard status == .awaitingReceipt || status == .needsReconciliation else { return false }
            }
        } else {
            guard status != .awaitingReceipt, status != .needsReconciliation, status != .pendingSettlement else { return false }
        }
        switch status {
        case .paused, .ready:
            return allSuccessful && records.count < plan.steps.count && !cancellationRequested
        case .awaitingReceipt:
            return !cancellationRequested
        case .needsReconciliation, .pendingSettlement:
            return true
        case .complete:
            return allSuccessful && records.count == plan.steps.count && !cancellationRequested
        case .failed:
            if case .failed? = records.last?.receipt.outcome { return !cancellationRequested }
            return false
        case .cancelled:
            return cancellationRequested && (allSuccessful || {
                if case .failed? = records.last?.receipt.outcome { return true }
                return false
            }())
        case .uncertain:
            if case .unknown? = records.last?.receipt.outcome { return true }
            return false
        }
    }
}
package enum EngineeringCheckpointCodec {
    package static func encode(_ checkpoint: EngineeringCheckpoint) throws -> Data {
        guard checkpoint.valid else { throw EngineeringIssue.corruptCheckpoint }
        let result = try JSONEncoder().encode(checkpoint)
        guard result.count <= 128_000 else { throw EngineeringIssue.corruptCheckpoint }
        return result
    }
    package static func decode(_ data: Data) throws -> EngineeringCheckpoint {
        guard data.count <= 128_000,
              let value = try? JSONDecoder().decode(EngineeringCheckpoint.self, from: data),
              value.valid else { throw EngineeringIssue.corruptCheckpoint }
        return value
    }
}

/// Durable revision CAS contract. Implement using a private encrypted
/// authenticated store and transaction; never accept arbitrary external bytes
/// as authority. A successful save means the revision survives restart.
@MainActor package protocol EngineeringCheckpointStore: AnyObject {
    func load(jobID: UUID) throws -> Data?
    func save(jobID: UUID, expectedRevision: Int?, checkpoint: Data) throws
}

/// A one-shot, in-process dry-run dispatch permit. No executable commands.
/// Trusted host must claim just before opening a scoped path / preparing a
/// preview. It must not dispatch if claim fails or authority is revoked.
package struct EngineeringDispatchPermit: Equatable, Sendable {
    package let id: UUID
    package let jobID: UUID
    package let step: EngineeringStep
    package let selection: EngineeringSelection
    package let reservation: EngineeringBudgetReservation
    fileprivate let grantID: UUID
}

/// MainActor serialization keeps admission, checkpoint and budget changes
/// ordered. The host can run work separately after claiming one permit; no
/// operation occurs inside this coordinator. Every receipt is independently
/// persisted before budget settlement and before another permit can issue.
@MainActor package final class EngineeringJobCoordinator {
    private let store: any EngineeringCheckpointStore
    private let budget: any EngineeringBudgetHooks
    private var grant: EngineeringWorkspaceGrant?
    private var outstandingPermit: UUID?
    package private(set) var checkpoint: EngineeringCheckpoint

    package init(plan: EngineeringPlan, store: any EngineeringCheckpointStore,
                 budget: any EngineeringBudgetHooks) throws {
        self.store = store; self.budget = budget
        let first = EngineeringCheckpoint(plan: plan)
        try store.save(jobID: plan.id, expectedRevision: nil, checkpoint: EngineeringCheckpointCodec.encode(first))
        checkpoint = first
    }
    private init(checkpoint: EngineeringCheckpoint, store: any EngineeringCheckpointStore,
                 budget: any EngineeringBudgetHooks) {
        self.store = store; self.budget = budget; self.checkpoint = checkpoint
    }
    /// In-flight work may or may not have occurred before a crash. Never
    /// replay it; require explicit reconciliation. Even a ready checkpoint
    /// has lost its ephemeral authority and must be explicitly reapproved.
    package static func restore(jobID: UUID, store: any EngineeringCheckpointStore,
                                budget: any EngineeringBudgetHooks) throws -> EngineeringJobCoordinator {
        guard let data = try store.load(jobID: jobID) else { throw EngineeringIssue.corruptCheckpoint }
        let value = try EngineeringCheckpointCodec.decode(data)
        guard value.plan.id == jobID else { throw EngineeringIssue.corruptCheckpoint }
        let job = EngineeringJobCoordinator(checkpoint: value, store: store, budget: budget)
        if value.status == .awaitingReceipt {
            try job.update { $0.status = .needsReconciliation }
        } else if value.status == .ready {
            try job.update { $0.status = .paused }
        }
        // pendingSettlement is deliberately not auto-settled until caller
        // reconciles durable state. Resume is a separate explicit operation.
        return job
    }
    private func update(_ change: (inout EngineeringCheckpoint) -> Void) throws {
        var candidate = checkpoint
        change(&candidate)
        candidate.revision += 1
        let data = try EngineeringCheckpointCodec.encode(candidate)
        try store.save(jobID: candidate.plan.id, expectedRevision: checkpoint.revision, checkpoint: data)
        checkpoint = candidate
    }
    package func activate(grant: EngineeringWorkspaceGrant, now: Date = .now) throws {
        guard checkpoint.status == .paused || checkpoint.status == .ready else { throw EngineeringIssue.wrongState }
        guard grant.matches(checkpoint.plan, now: now) else { throw EngineeringIssue.denied }
        try update { $0.status = .ready }
        self.grant = grant
    }
    package func prepareNext(now: Date = .now) throws -> EngineeringDispatchPermit {
        guard checkpoint.status == .ready, checkpoint.active == nil else { throw EngineeringIssue.wrongState }
        guard let grant, grant.matches(checkpoint.plan, now: now) else { throw EngineeringIssue.expired }
        let index = checkpoint.records.count, step = checkpoint.plan.steps[index]
        let request = checkpoint.budgetRequest(for: step)
        let reservation = try budget.reserve(request)
        guard reservation.request == request,
              !checkpoint.records.contains(where: { $0.reservation.id == reservation.id }) else {
            // Mismatched reservations have no authority over this job. Never settle an unrelated reservation.
            throw EngineeringIssue.budgetDenied
        }
        do {
            try update {
                $0.active = EngineeringActiveStep(index: index, reservation: reservation, receipt: nil)
                $0.status = .awaitingReceipt
            }
        } catch {
            // No permit escaped: known-not-dispatched only when the old
            // revision is still current. A failed CAS may indicate another
            // coordinator admitted this exact idempotent reservation.
            if let bytes = try? store.load(jobID: checkpoint.plan.id),
               let current = try? EngineeringCheckpointCodec.decode(bytes),
               current == checkpoint {
                try? budget.settle(reservation, outcome: .notDispatched)
            }
            throw error
        }
        let permit = EngineeringDispatchPermit(id: UUID(), jobID: checkpoint.plan.id, step: step,
            selection: checkpoint.plan.selection, reservation: reservation, grantID: grant.id)
        outstandingPermit = permit.id
        return permit
    }

    /// Consume the one-shot permit only while the durable revision and live
    /// selected workspace still match. No external operation is performed.
    package func claim(_ permit: EngineeringDispatchPermit, now: Date = .now) throws {
        guard checkpoint.status == .awaitingReceipt, let active = checkpoint.active,
              let grant, grant.matches(checkpoint.plan, now: now), grant.id == permit.grantID,
              outstandingPermit == permit.id, permit.jobID == checkpoint.plan.id,
              permit.step == checkpoint.plan.steps[active.index], permit.selection == checkpoint.plan.selection,
              permit.reservation == active.reservation else { throw EngineeringIssue.denied }
        guard let data = try store.load(jobID: checkpoint.plan.id),
              try EngineeringCheckpointCodec.decode(data) == checkpoint else { throw EngineeringIssue.staleCheckpoint }
        outstandingPermit = nil
    }
    package func receive(_ receipt: EngineeringReceipt) throws {
        guard checkpoint.status == .awaitingReceipt, outstandingPermit == nil else { throw EngineeringIssue.wrongState }
        try persistReceipt(receipt)
        try finishSettlement()
    }
    package func reconcile(_ receipt: EngineeringReceipt, ownerConfirmed: Bool) throws {
        guard ownerConfirmed else { throw EngineeringIssue.denied }
        guard checkpoint.status == .needsReconciliation else { throw EngineeringIssue.wrongState }
        try persistReceipt(receipt)
        try finishSettlement()
    }
    package func abandonUnknown(ownerConfirmed: Bool) throws {
        guard ownerConfirmed else { throw EngineeringIssue.denied }
        guard checkpoint.status == .needsReconciliation, let active = checkpoint.active else { throw EngineeringIssue.wrongState }
        let receipt = EngineeringReceipt(jobID: checkpoint.plan.id, stepID: checkpoint.plan.steps[active.index].id,
            reservationID: active.reservation.id, outcome: .unknown, actualTokens: nil)
        try reconcile(receipt, ownerConfirmed: true)
    }
    private func persistReceipt(_ receipt: EngineeringReceipt) throws {
        guard let active = checkpoint.active,
              receipt.valid(plan: checkpoint.plan, step: checkpoint.plan.steps[active.index], reservation: active.reservation)
        else { throw EngineeringIssue.invalidReceipt }
        try update { $0.active?.receipt = receipt; $0.status = .pendingSettlement }
    }

    /// Retry only the idempotent accounting settlement. Unknown token usage must
    /// consume or retain the reserved ceiling in the engineering pool. Never repeats a
    /// language-model or host executor operation, nor recovers an old grant.
    package func finishSettlement() throws {
        guard checkpoint.status == .pendingSettlement, let active = checkpoint.active,
              let receipt = active.receipt else { throw EngineeringIssue.wrongState }
        do { try budget.settle(active.reservation, outcome: receipt.settlement) }
        catch { throw EngineeringIssue.settlementPending }
        try update {
            $0.records.append(.init(reservation: active.reservation, receipt: receipt))
            $0.active = nil
            if case .unknown = receipt.outcome { $0.status = .uncertain }
            else if $0.cancellationRequested { $0.status = .cancelled }
            else if !receipt.successful { $0.status = .failed }
            else if $0.records.count == $0.plan.steps.count { $0.status = .complete }
            else { $0.status = grant == nil ? .paused : .ready }
        }
    }

    /// Cooperative cancellation: a permit is invalidated and no new work
    /// admitted. Already claimed work is not equated with no side effect.
    /// The future host is responsible for stopping its worker, then owner
    /// reconciles an actual receipt or marks outcome unknown.
    package func cancel() throws {
        guard !checkpoint.status.terminal else { throw EngineeringIssue.wrongState }
        try update {
            $0.cancellationRequested = true
            switch $0.status {
            case .paused, .ready: $0.status = .cancelled
            case .awaitingReceipt, .needsReconciliation: $0.status = .needsReconciliation
            case .pendingSettlement: break
            default: break
            }
        }
        outstandingPermit = nil
        grant = nil
    }
}
