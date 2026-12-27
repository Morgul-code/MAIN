import Foundation
import MainDomain
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Production storage exclusively for MAIN's synthetic engineering dashboard.
/// AES-GCM profile/domain binding, bounded metadata, revision CAS, and one
/// locked durable file for checkpoint and dry-run reservation bookkeeping.
/// Deliberately rejects arbitrary generic engineering plans: a future real
/// host needs a separate reviewed scope and schema.
@MainActor package final class EncryptedEngineeringStorage: EngineeringJobRepository {
    private struct Entry: Codable {
        let jobID: UUID
        var checkpoint: Data
    }
    private struct BudgetEntry: Codable {
        let reservation: EngineeringBudgetReservation
        var settlement: EngineeringBudgetSettlement?
    }
    private struct State: Codable {
        let version: Int
        let owner: UUID
        var jobs: [Entry] = []
        var budget: [BudgetEntry] = []
    }

    private static let name = "engineering-v1.bin"
    private static let byteLimit = 6_000_000
    private static let jobLimit = 32
    private static let reservationLimit = 256
    private let directory: URL
    private let owner: UUID
    private let cipher: Cipher
    private let context: String

    package init(directory: URL, keys: ProfileKeys) {
        self.directory = directory
        owner = keys.owner
        cipher = Cipher(keys.scoped("engineering.dry-run.v1"), label: "engineering.checkpoint.v1")
        context = "MAIN/engineering/dry-run/v1/" + keys.owner.uuidString
    }

    private func locked<T>(_ work: (Int32) throws -> T) throws -> T {
        do { try ProtectedFiles.prepare(directory) }
        catch { throw EngineeringIssue.corruptCheckpoint }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw EngineeringIssue.corruptCheckpoint }
        defer { _ = close(fd) }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFDIR,
              attrs.st_uid == getuid(), attrs.st_mode & 0o7777 == 0o700 else { throw EngineeringIssue.corruptCheckpoint }
        // Stable directory inode lock coordinates cooperating processes, not
        // just MainActor within one process. Do not block the UI indefinitely.
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw EngineeringIssue.staleCheckpoint }
        defer { _ = flock(fd, LOCK_UN) }
        return try work(fd)
    }

    private func read(_ dir: Int32) throws -> State {
        let fd = openat(dir, Self.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return State(version: 1, owner: owner) }
        guard fd >= 0 else { throw EngineeringIssue.corruptCheckpoint }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
              attrs.st_uid == getuid(), attrs.st_mode & 0o7777 == 0o600, attrs.st_nlink == 1,
              attrs.st_size > 0, attrs.st_size <= Self.byteLimit,
              let data = try? stream.read(upToCount: Self.byteLimit + 1), data.count == attrs.st_size,
              let state = try? cipher.open(State.self, data, context: context) else { throw EngineeringIssue.corruptCheckpoint }
        try validate(state)
        return state
    }

    private func write(_ state: State, dir: Int32) throws {
        try validate(state)
        let bytes = try cipher.seal(state, context: context)
        guard bytes.count <= Self.byteLimit else { throw EngineeringIssue.corruptCheckpoint }
        let temporary = ".engineering-" + UUID().uuidString
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw EngineeringIssue.corruptCheckpoint }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? stream.close()
            _ = unlinkat(dir, temporary, 0)
        }
        guard fchmod(fd, 0o600) == 0 else { throw EngineeringIssue.corruptCheckpoint }
        try stream.write(contentsOf: bytes)
        try stream.synchronize()
        try stream.close()
        guard renameat(dir, temporary, dir, Self.name) == 0 else { throw EngineeringIssue.corruptCheckpoint }
        // No success acknowledgement until the directory entry is durable.
        // If a failure happens after rename, recovery trusts only observed
        // committed state and never automatically repeats an in-flight step.
        guard fsync(dir) == 0 else { throw EngineeringIssue.corruptCheckpoint }
    }

    private func decoded(_ entry: Entry) throws -> EngineeringCheckpoint {
        let checkpoint = try EngineeringCheckpointCodec.decode(entry.checkpoint)
        guard checkpoint.plan.id == entry.jobID else { throw EngineeringIssue.corruptCheckpoint }
        try EngineeringDryRunCatalog.validate(checkpoint)
        return checkpoint
    }

    private func safeSettlement(_ settlement: EngineeringBudgetSettlement) -> Bool {
        switch settlement {
        case .completed(let tokens): tokens == 0
        case .failed(let tokens): tokens == nil || tokens == 0
        case .unknown, .notDispatched: true
        }
    }

    private func validate(_ state: State) throws {
        guard state.version == 1, state.owner == owner, state.jobs.count <= Self.jobLimit,
              state.budget.count <= Self.reservationLimit,
              Set(state.jobs.map(\.jobID)).count == state.jobs.count,
              Set(state.budget.map(\.reservation.id)).count == state.budget.count else { throw EngineeringIssue.corruptCheckpoint }
        let jobs = try Dictionary(uniqueKeysWithValues: state.jobs.map { ($0.jobID, try decoded($0)) })
        let budget = Dictionary(uniqueKeysWithValues: state.budget.map { ($0.reservation.id, $0) })
        var openSteps = Set<UUID>()
        for item in state.budget {
            let request = item.reservation.request
            guard request.contour == .engineering,
                  let job = jobs[request.jobID], let step = job.plan.steps.first(where: { $0.id == request.stepID }),
                  step.tokenCeiling == request.tokenCeiling,
                  item.settlement.map(safeSettlement) ?? true else { throw EngineeringIssue.corruptCheckpoint }
            if let settlement = item.settlement {
                if settlement == .notDispatched {
                    guard !job.records.contains(where: { $0.reservation.id == item.reservation.id }),
                          job.active?.reservation.id != item.reservation.id else { throw EngineeringIssue.corruptCheckpoint }
                } else {
                    let receipt = job.records.first(where: { $0.reservation.id == item.reservation.id })?.receipt ??
                        (job.active?.reservation.id == item.reservation.id ? job.active?.receipt : nil)
                    guard let receipt, settlement == EngineeringDryRunCatalog.settlement(for: receipt)
                    else { throw EngineeringIssue.corruptCheckpoint }
                }
            } else {
                guard openSteps.insert(step.id).inserted else { throw EngineeringIssue.corruptCheckpoint }
                if let active = job.active, active.reservation.id == item.reservation.id { continue }
                // Crash between reservation and checkpoint can leave one
                // orphan hold for the exact next step; it grants no access.
                guard job.active == nil, job.records.count < job.plan.steps.count,
                      [.paused, .ready].contains(job.status), job.plan.steps[job.records.count].id == step.id
                else { throw EngineeringIssue.corruptCheckpoint }
            }
        }
        for job in jobs.values {
            for record in job.records {
                guard let entry = budget[record.reservation.id], entry.reservation == record.reservation,
                      entry.settlement == EngineeringDryRunCatalog.settlement(for: record.receipt)
                else { throw EngineeringIssue.corruptCheckpoint }
            }
            if let active = job.active {
                guard let entry = budget[active.reservation.id], entry.reservation == active.reservation else { throw EngineeringIssue.corruptCheckpoint }
                if let settlement = entry.settlement {
                    guard let receipt = active.receipt, settlement == EngineeringDryRunCatalog.settlement(for: receipt)
                    else { throw EngineeringIssue.corruptCheckpoint }
                }
            }
        }
    }

    private func validTransition(from prior: EngineeringCheckpoint, to next: EngineeringCheckpoint) -> Bool {
        guard prior.plan == next.plan, next.revision == prior.revision + 1,
              !prior.cancellationRequested || next.cancellationRequested,
              next.records.count >= prior.records.count && next.records.count <= prior.records.count + 1,
              Array(next.records.prefix(prior.records.count)) == prior.records else { return false }
        let target: Set<EngineeringJobStatus>
        switch prior.status {
        case .paused: target = [.ready, .cancelled]
        case .ready: target = [.ready, .paused, .awaitingReceipt, .cancelled]
        case .awaitingReceipt: target = [.needsReconciliation, .pendingSettlement]
        case .needsReconciliation: target = [.needsReconciliation, .pendingSettlement]
        case .pendingSettlement: target = [.pendingSettlement, .paused, .ready, .complete, .failed, .cancelled, .uncertain]
        case .complete, .failed, .cancelled, .uncertain: return false
        }
        guard target.contains(next.status) else { return false }
        if let priorActive = prior.active {
            if let nextActive = next.active {
                guard priorActive.index == nextActive.index, priorActive.reservation == nextActive.reservation,
                      priorActive.receipt == nil || priorActive.receipt == nextActive.receipt,
                      next.records.count == prior.records.count else { return false }
            } else {
                guard next.records.count == prior.records.count + 1,
                      let receipt = priorActive.receipt, next.records.last?.receipt == receipt,
                      next.records.last?.reservation == priorActive.reservation else { return false }
            }
        } else {
            guard next.records.count == prior.records.count else { return false }
        }
        return true
    }

    package func checkpoints() throws -> [EngineeringCheckpoint] {
        try locked { dir in try read(dir).jobs.map(decoded) }
    }
    package func load(jobID: UUID) throws -> Data? {
        try locked { dir in try read(dir).jobs.first { $0.jobID == jobID }?.checkpoint }
    }
    package func save(jobID: UUID, expectedRevision: Int?, checkpoint: Data) throws {
        let candidate = try EngineeringCheckpointCodec.decode(checkpoint)
        guard candidate.plan.id == jobID else { throw EngineeringIssue.corruptCheckpoint }
        try EngineeringDryRunCatalog.validate(candidate)
        // Re-encode validated typed fields. Never retain unknown JSON keys or
        // arbitrary bytes that a decoder happened to ignore.
        let canonical = try EngineeringCheckpointCodec.encode(candidate)
        try locked { dir in
            var state = try read(dir)
            if let index = state.jobs.firstIndex(where: { $0.jobID == jobID }) {
                let prior = try decoded(state.jobs[index])
                guard expectedRevision == prior.revision, validTransition(from: prior, to: candidate) else {
                    throw EngineeringIssue.staleCheckpoint
                }
                state.jobs[index].checkpoint = canonical
                if candidate.status == .cancelled, candidate.active == nil {
                    // A known pre-checkpoint orphan hold has no issued permit
                    // and cancellation safely settles it without dispatch.
                    for i in state.budget.indices where state.budget[i].reservation.request.jobID == jobID &&
                        state.budget[i].settlement == nil {
                        guard prior.active == nil else { throw EngineeringIssue.corruptCheckpoint }
                        state.budget[i].settlement = .notDispatched
                    }
                }
            } else {
                guard expectedRevision == nil, candidate.revision == 0, candidate.status == .paused,
                      state.jobs.count < Self.jobLimit else { throw EngineeringIssue.staleCheckpoint }
                state.jobs.append(Entry(jobID: jobID, checkpoint: canonical))
            }
            try write(state, dir: dir)
        }
    }

    /// This ledger is for fictional dry-run envelopes, not real provider
    /// usage. It cannot consume personal/cloud budgets or authorize payment.
    /// Each operation settles at zero actual tokens or explicit unknown.
    package func reserve(_ request: EngineeringBudgetRequest) throws -> EngineeringBudgetReservation {
        try locked { dir in
            var state = try read(dir)
            guard request.contour == .engineering, let entry = state.jobs.first(where: { $0.jobID == request.jobID }) else {
                throw EngineeringIssue.budgetDenied
            }
            let job = try decoded(entry)
            guard job.status == .ready, job.active == nil, job.records.count < job.plan.steps.count else {
                throw EngineeringIssue.budgetDenied
            }
            let next = job.plan.steps[job.records.count]
            guard request.stepID == next.id, request.tokenCeiling == next.tokenCeiling else { throw EngineeringIssue.budgetDenied }
            let existing = state.budget.filter { $0.reservation.request == request }
            if let open = existing.first(where: { $0.settlement == nil }) { return open.reservation }
            guard existing.allSatisfy({ $0.settlement == .notDispatched }),
                  existing.count < 4, state.budget.count < Self.reservationLimit else { throw EngineeringIssue.budgetDenied }
            let reservation = EngineeringBudgetReservation(request: request)
            state.budget.append(BudgetEntry(reservation: reservation, settlement: nil))
            try write(state, dir: dir)
            return reservation
        }
    }

    package func settle(_ reservation: EngineeringBudgetReservation, outcome: EngineeringBudgetSettlement) throws {
        guard safeSettlement(outcome) else { throw EngineeringIssue.budgetDenied }
        try locked { dir in
            var state = try read(dir)
            guard let index = state.budget.firstIndex(where: { $0.reservation == reservation }) else { throw EngineeringIssue.budgetDenied }
            if let existing = state.budget[index].settlement {
                guard existing == outcome else { throw EngineeringIssue.budgetDenied }
                return
            }
            guard let entry = state.jobs.first(where: { $0.jobID == reservation.request.jobID }) else { throw EngineeringIssue.budgetDenied }
            let job = try decoded(entry)
            if outcome == .notDispatched {
                guard job.active?.reservation.id != reservation.id,
                      !job.records.contains(where: { $0.reservation.id == reservation.id }),
                      [.ready, .paused].contains(job.status) else { throw EngineeringIssue.budgetDenied }
            } else {
                guard job.status == .pendingSettlement, let active = job.active,
                      active.reservation == reservation, let receipt = active.receipt,
                      EngineeringDryRunCatalog.settlement(for: receipt) == outcome else { throw EngineeringIssue.budgetDenied }
            }
            state.budget[index].settlement = outcome
            try write(state, dir: dir)
        }
    }
}
