import CryptoKit
import Darwin
import Foundation
import MainCore
import Observation

/// Trusted UI-only host. It cannot run commands other than the fixed M8 API,
/// cannot write to the selected repository, and never receives chat memory.
@Observable @MainActor final class EngineeringAgentCoordinator {
    struct FileRow: Equatable, Identifiable {
        let path: String
        let byteCount: Int
        var id: String { path }
    }
    struct Manifest: Equatable {
        let scopeID: UUID
        let projectID: UUID
        let files: [FileRow]
        let omitted: Int
        let excludedOther: Int
        let truncated: Bool

        init(_ index: EngineeringReadIndex) {
            scopeID = index.scopeID; projectID = index.projectID
            let rows = index.entries.filter { $0.relativePath.hasSuffix(".py") }
            files = rows.map { .init(path: $0.relativePath, byteCount: $0.byteCount) }
            omitted = index.omitted; excludedOther = index.entries.count - rows.count
            truncated = index.truncated
        }
        var totalBytes: Int { files.reduce(0) { $0 + $1.byteCount } }
        var admissible: Bool {
            !truncated && (2...32).contains(files.count) && totalBytes <= 96 * 1024 &&
            files.allSatisfy { $0.byteCount <= 12 * 1024 }
        }
        func sameEntries(_ other: Self) -> Bool {
            files == other.files && omitted == other.omitted && excludedOther == other.excludedOther && truncated == other.truncated
        }
    }
    struct CommandRow: Identifiable, Equatable {
        let revision: Int
        let command: EngineeringCommand
        let directory: String
        let argv: [String]
        var id: String { "\(revision)/\(command.rawValue)" }
        var exactJSON: String {
            String(decoding: (try? JSONEncoder().encode(argv)) ?? Data(), as: UTF8.self)
        }
    }
    struct RunApproval: Equatable {
        let id = UUID()
        let jobID: UUID
        let scopeID: UUID
        let commands: Int
        let attempts: Int
        let edits: Int
        let next: EngineeringTaskState.Step
        let expires: Date
    }
    struct PatchReview: Equatable {
        let jobID: UUID
        let files: [String]
        let patch: String
        let sha256: String
        let manifest: String
    }

    private(set) var manifest: Manifest?
    private(set) var selectedFolderName: String?
    private(set) var state: EngineeringTaskState?
    private(set) var analysis: EngineeringAnalysis?
    private(set) var commandRows: [CommandRow] = []
    private(set) var patchReview: PatchReview?
    private(set) var output: [String] = []
    private(set) var journalDirectory: URL?
    private(set) var exportedFile: URL?
    private(set) var running = false
    private(set) var stopping = false
    private(set) var revoked = false
    private(set) var notice: String?
    @ObservationIgnored private let session = EngineeringReadSession()
    @ObservationIgnored private var selectedFolder: URL?
    @ObservationIgnored private var agent: EngineeringAgent?
    @ObservationIgnored private var runApproval: RunApproval?

    var canRun: Bool { !revoked && !running && state?.status == .paused }
    var canClose: Bool { !running && agent?.active != true }
    var isUnknown: Bool { state?.status == .uncertain }

    /// The file picker grants metadata inspection, not file contents.
    func selectFolder(_ url: URL, ownerSelected: Bool, valid: @MainActor () -> Bool) throws {
        guard ownerSelected, valid(), !revoked, !running, agent == nil else { throw EngineeringIssue.denied }
        runApproval = nil; manifest = nil; selectedFolder = nil; selectedFolderName = nil; notice = nil
        try session.openSelected(url, projectID: UUID(), ownerConfirmed: true)
        guard valid(), let index = session.index else { session.revoke(); throw EngineeringIssue.denied }
        manifest = Manifest(index)
        selectedFolder = url
        selectedFolderName = url.lastPathComponent
    }

    private func provider(_ name: String, reviewer: EngineeringLocalReviewer) throws -> any EngineeringModelProvider {
        if name == EngineeringModelID.synthetic.name { return EngineeringSyntheticModel() }
        guard let model = LocalProvider.Model(rawValue: name) else { throw EngineeringIssue.denied }
        return EngineeringLocalModel(reviewer: reviewer, model: model)
    }
    private func key(_ secret: String, jobID: UUID) throws -> Data {
        var bytes = Array(secret.utf8)
        defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        return try bytes.withUnsafeBytes { try EngineeringJournalKey.derive($0, jobID: jobID) }
    }
    private func current(_ displayed: Manifest, valid: @MainActor () -> Bool) -> Bool {
        !revoked && valid() && manifest == displayed && session.index?.scopeID == displayed.scopeID &&
            session.index?.projectID == displayed.projectID && session.isOpen
    }

    /// Separate READ action. The verified source snapshot and private copies
    /// are created here, not when the file chooser returns. No model or process.
    func prepareNew(displayed: Manifest, goal: String, intent: EngineeringTaskState.Intent,
                    modelName: String, limits: EngineeringLimits, passphrase: String,
                    reviewer: EngineeringLocalReviewer, ownerConfirmed: Bool, valid: @MainActor () -> Bool) throws {
        guard ownerConfirmed, displayed.admissible, current(displayed, valid: valid),
              !running, agent == nil else { throw EngineeringIssue.denied }
        let model = try provider(modelName, reviewer: reviewer)
        let id = UUID()
        var secret = try key(passphrase, jobID: id)
        defer { secret.resetBytes(in: 0..<secret.count) }
        guard current(displayed, valid: valid) else { throw EngineeringIssue.denied }
        let journal = try EngineeringJournal(id: id, key: secret, create: true)
        journalDirectory = journal.directory
        let next = try EngineeringAgent(session: session, scope: displayed.scopeID, project: displayed.projectID,
            goal: goal, intent: intent, limits: limits, journal: journal, provider: model, ownerConfirmed: true)
        guard current(displayed, valid: valid) else { next.close(); throw EngineeringIssue.denied }
        install(next)
    }

    /// Fresh folder selection + explicit READ + independent journal phrase.
    /// No bookmark or previous permission is restored. The core compares the
    /// original manifest digest and marks unknown in-flight calls uncertain.
    func prepareResume(displayed: Manifest, jobID: UUID, passphrase: String,
                       reviewer: EngineeringLocalReviewer, ownerConfirmed: Bool, valid: @MainActor () -> Bool) throws {
        guard ownerConfirmed, displayed.admissible, current(displayed, valid: valid),
              !running, agent == nil, let folder = selectedFolder else { throw EngineeringIssue.denied }
        var secret = try key(passphrase, jobID: jobID)
        defer { secret.resetBytes(in: 0..<secret.count) }
        let journal = try EngineeringJournal(id: jobID, key: secret, create: false)
        let saved = try journal.load()
        let model = try provider(saved.model, reviewer: reviewer)
        guard current(displayed, valid: valid) else { throw EngineeringIssue.denied }
        try session.openSelected(folder, projectID: saved.project, ownerConfirmed: true)
        guard let index = session.index else { session.revoke(); throw EngineeringIssue.denied }
        let fresh = Manifest(index)
        guard valid(), fresh.admissible, displayed.sameEntries(fresh) else {
            session.revoke(); manifest = nil; selectedFolder = nil; selectedFolderName = nil
            throw EngineeringIssue.staleCheckpoint
        }
        manifest = fresh
        journalDirectory = journal.directory
        let next = try EngineeringAgent(session: session, scope: fresh.scopeID, project: saved.project,
            goal: saved.goal, intent: saved.intent, limits: saved.limits, journal: journal,
            provider: model, resume: true, ownerConfirmed: true)
        guard current(fresh, valid: valid) else { next.close(); throw EngineeringIssue.denied }
        install(next)
    }

    private func install(_ next: EngineeringAgent) {
        agent = next
        notice = nil; output = next.state.events
        commandRows = next.workingDirectories.enumerated().flatMap { revision, directory in
            EngineeringCommand.allCases.map { command in
                CommandRow(revision: revision, command: command, directory: directory.path, argv: command.argv(in: directory))
            }
        }
        refresh()
    }

    private func refresh() {
        guard !revoked, let agent else { return }
        state = agent.state
        analysis = agent.analysis
        patchReview = nil
        if [.verified, .accepted].contains(agent.state.status),
           let receipt = agent.state.runs.last, receipt.command == .test, receipt.successful,
           let result = try? agent.result, !result.patch.isEmpty {
            patchReview = .init(jobID: agent.state.id, files: result.files, patch: result.patch,
                sha256: SHA256.hash(data: Data(result.patch.utf8)).map { String(format: "%02x", $0) }.joined(),
                manifest: receipt.manifest)
        }
    }

    /// A RUN review is one-use and bound to the exact prepared job, remaining
    /// budget, pinned folder selection and current command/attempt counters.
    func approveRun(ownerConfirmed: Bool, valid: @MainActor () -> Bool) throws -> RunApproval {
        guard ownerConfirmed, canRun, runApproval == nil, let agent, let manifest,
              current(manifest, valid: valid), !agent.active else { throw EngineeringIssue.denied }
        let token = RunApproval(jobID: agent.state.id, scopeID: manifest.scopeID,
            commands: agent.state.commands, attempts: agent.state.attempts, edits: agent.state.edits.count,
            next: agent.state.next, expires: Date().addingTimeInterval(899))
        runApproval = token
        return token
    }

    func run(_ approval: RunApproval, valid: @escaping @MainActor () -> Bool) async throws {
        guard runApproval == approval else { throw EngineeringIssue.denied }
        runApproval = nil
        guard canRun, let agent, let manifest, current(manifest, valid: valid),
              !agent.active, approval.jobID == agent.state.id, approval.scopeID == manifest.scopeID,
              approval.commands == agent.state.commands, approval.attempts == agent.state.attempts,
              approval.edits == agent.state.edits.count, approval.next == agent.state.next,
              approval.expires > Date() else { throw EngineeringIssue.denied }
        running = true; stopping = false; notice = nil; patchReview = nil
        defer {
            running = false; stopping = false
            if revoked { agent.close(); self.agent = nil }
            else { refresh() }
        }
        try await agent.run(commands: [.build,.test], ownerConfirmed: true, expires: approval.expires,
            // The core monitor may finish cancelling just after run returns.
            // Do not retain its agent/journal lock through this validity closure.
            valid: { [weak self, weak agent] in
                guard let self, let agent else { return false }
                return self.current(manifest, valid: valid) && self.agent === agent
            }, progress: { [weak self] text in
                guard let self, !self.revoked else { return }
                self.output.append(text)
                if self.output.count > 80 { self.output.removeFirst(self.output.count - 80) }
                self.refresh()
            })
    }

    func pause() {
        guard running, !stopping, let agent else { return }
        stopping = true; runApproval = nil
        agent.pause()
    }
    func cancel(ownerConfirmed: Bool) throws {
        guard ownerConfirmed, let agent, !revoked else { throw EngineeringIssue.denied }
        runApproval = nil
        try agent.cancel()
        stopping = running
        refresh()
    }
    func reply(_ text: String, valid: @MainActor () -> Bool) throws {
        guard !running, let agent, let manifest, current(manifest, valid: valid) else { throw EngineeringIssue.denied }
        runApproval = nil
        try agent.reply(text)
        refresh()
    }
    func decide(_ review: PatchReview, accept: Bool, ownerConfirmed: Bool, valid: @MainActor () -> Bool) throws {
        guard ownerConfirmed, !running, patchReview == review, let agent, let manifest,
              current(manifest, valid: valid), agent.state.id == review.jobID else { throw EngineeringIssue.denied }
        _ = try agent.decide(accept: accept, reviewedSHA256: review.sha256, ownerConfirmed: true)
        refresh()
    }
    func export(_ review: PatchReview, ownerConfirmed: Bool, valid: @MainActor () -> Bool) throws {
        guard ownerConfirmed, !running, patchReview == review, exportedFile == nil,
              let agent, let manifest, current(manifest, valid: valid), agent.state.id == review.jobID
        else { throw EngineeringIssue.denied }
        exportedFile = try agent.exportAcceptedPatch(reviewedSHA256: review.sha256, ownerConfirmed: true)
    }

    /// Profile change or disappearing sheet invalidates the run immediately.
    /// While a child/model is in flight, request cancellation first; only
    /// close copies after the host task returns. No new RUN can be issued.
    func revoke() {
        guard !revoked else { return }
        revoked = true; runApproval = nil
        output = []; commandRows = []; patchReview = nil; analysis = nil; state = nil
        manifest = nil; selectedFolder = nil; selectedFolderName = nil; exportedFile = nil; journalDirectory = nil
        if let agent, running || agent.active {
            try? agent.cancel()
            session.revoke()
        } else {
            agent?.close(); agent = nil; session.revoke()
        }
        notice = "Доступ отозван. Новые команды не разрешены."
    }
    func close() throws {
        guard canClose else { throw EngineeringIssue.denied }
        revoke()
    }

    func record(_ error: Error) {
        if revoked { return }
        if let issue = error as? EngineeringReadIssue {
            switch issue {
            case .changed, .staleSelection: notice = "Папка или список файлов изменились. Выбери папку заново."
            case .sensitiveText: notice = "Найден потенциально чувствительный текст; операция заблокирована."
            default: notice = "Не удалось безопасно прочитать выбранный набор файлов."
            }
        } else if let issue = error as? EngineeringIssue {
            notice = "Операция не подтверждена · " + String(describing: issue)
        } else { notice = "Операция не подтверждена. Проверь фразу журнала, доступ и локальную среду." }
    }
}
