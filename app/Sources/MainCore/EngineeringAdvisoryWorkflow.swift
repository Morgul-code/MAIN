import Foundation
import Observation

package enum EngineeringAdvisoryIssue: Error, Equatable, Sendable {
    case denied, wrongScope, wrongModel, duplicate, full, sealed, wrongState, changedExcerpt, missingReceipt
}
package enum EngineeringAdvisoryStepStatus: String, Sendable {
    case pending, awaitingApproval, running, completed, failed, stale, cancelled
    package var terminal: Bool { [.completed, .failed, .stale, .cancelled].contains(self) }
}

/// Volatile plan metadata. No Codable and no raw source, prompt or
/// replacement bytes. Relative path is a display label only; row ID and
/// scope are the authority. Queued work must be reconstructed from current
/// source and separately reviewed before each single local call.
package struct EngineeringAdvisoryStep: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let rowID: UUID
    package let relativePath: String
    package let firstLine: Int
    package let lastLine: Int
    package let kind: EngineeringAnalysisKind
    package let sourceSHA256: String
    package let excerptSHA256: String
    package let byteCount: Int
    package fileprivate(set) var status: EngineeringAdvisoryStepStatus = .pending
    package fileprivate(set) var authorizedAttempt = false
    package fileprivate(set) var runID: UUID?
    package fileprivate(set) var receipt: EngineeringLocalReviewReceipt?
    package fileprivate(set) var result: EngineeringAnalysisResult?

    fileprivate init(draft: EngineeringAnalysisDraft) {
        id = UUID(); rowID = draft.binding.entryID; relativePath = draft.binding.relativePath
        firstLine = draft.firstLine; lastLine = draft.lastLine; kind = draft.kind
        sourceSHA256 = draft.sourceSHA256; excerptSHA256 = draft.excerptSHA256; byteCount = draft.byteCount
    }
    fileprivate func matches(_ draft: EngineeringAnalysisDraft) -> Bool {
        rowID == draft.binding.entryID && relativePath == draft.binding.relativePath &&
            firstLine == draft.firstLine && lastLine == draft.lastLine && kind == draft.kind &&
            sourceSHA256 == draft.sourceSHA256 && excerptSHA256 == draft.excerptSHA256 && byteCount == draft.byteCount
    }
}
package struct EngineeringAdvisorySummary: Equatable, Sendable {
    package let planned: Int
    package let completed: Int
    package let failed: Int
    package let stale: Int
    package let cancelled: Int
    package let authorizedAttempts: Int
    package let transportReceipts: Int
    package let reportedInputTokens: Int64
    package let reportedOutputTokens: Int64
    package let unknownInputAttempts: Int
    package let unknownOutputAttempts: Int
    package var terminal: Bool { completed + failed + stale + cancelled == planned && planned > 0 }
}

/// One bounded plan per volatile directory scope. This class contains no
/// transport or model invocation. It gates exact existing session APIs for
/// each explicitly selected advisory step, and records only verified
/// completed results and metadata of actually attempted generations.
@Observable @MainActor package final class EngineeringAdvisoryWorkflow {
    package static let maxSteps = 3
    package private(set) var scopeID: UUID?
    package private(set) var projectID: UUID?
    package private(set) var modelID: String?
    package private(set) var steps: [EngineeringAdvisoryStep] = []
    package private(set) var sealed = false
    package private(set) var stopped = false
    package private(set) var currentStepID: UUID?
    package private(set) var preparedDraftID: UUID?
    private var currentRunID: UUID?
    package init() {}

    package var summary: EngineeringAdvisorySummary {
        let authorized = steps.filter(\.authorizedAttempt)
        return .init(planned: steps.count,
            completed: steps.filter { $0.status == .completed }.count,
            failed: steps.filter { $0.status == .failed }.count,
            stale: steps.filter { $0.status == .stale }.count,
            cancelled: steps.filter { $0.status == .cancelled }.count,
            authorizedAttempts: authorized.count,
            transportReceipts: authorized.filter { $0.receipt != nil }.count,
            reportedInputTokens: authorized.compactMap { $0.receipt?.sample.inputTokens }.reduce(0,+),
            reportedOutputTokens: authorized.compactMap { $0.receipt?.sample.outputTokens }.reduce(0,+),
            unknownInputAttempts: authorized.filter { $0.receipt?.sample.inputTokens == nil }.count,
            unknownOutputAttempts: authorized.filter { $0.receipt?.sample.outputTokens == nil }.count)
    }
    package var canPrepareNext: Bool { !stopped && currentStepID == nil && steps.contains { $0.status == .pending } }
    package func ownsDraft(_ draftID: UUID) -> Bool {
        preparedDraftID == draftID && currentStepID != nil
    }
    package func canAppend(_ draft: EngineeringAnalysisDraft, modelID: String) -> Bool {
        !sealed && !stopped && steps.count < Self.maxSteps && draft.modelID == modelID &&
            (scopeID == nil || (scopeID == draft.binding.scopeID && projectID == draft.binding.projectID && self.modelID == modelID)) &&
            !steps.contains { $0.matches(draft) }
    }
    private func checkScope(_ session: EngineeringReadSession) throws {
        guard let scopeID, let projectID, session.index?.scopeID == scopeID, session.index?.projectID == projectID else {
            revoke(); throw EngineeringAdvisoryIssue.wrongScope
        }
    }

    /// Called only from explicit Add-to-plan after the ordinary read excerpt
    /// preview. No generation or background scheduling.
    package func append(session: EngineeringReadSession, draftID: UUID, modelID: String, ownerConfirmed: Bool) throws {
        guard ownerConfirmed else { throw EngineeringAdvisoryIssue.denied }
        guard !sealed && !stopped else { throw EngineeringAdvisoryIssue.sealed }
        guard steps.count < Self.maxSteps else { throw EngineeringAdvisoryIssue.full }
        guard !session.analysisRunning, session.analysisResult == nil,
              let draft = session.analysisDraft, draft.id == draftID,
              session.index?.scopeID == draft.binding.scopeID, session.index?.projectID == draft.binding.projectID,
              session.preview?.revision == draft.binding.readRevision else { throw EngineeringAdvisoryIssue.wrongScope }
        guard draft.modelID == modelID else { throw EngineeringAdvisoryIssue.wrongModel }
        try EngineeringAnalysisPolicy.validate(draft)
        if scopeID != nil {
            try checkScope(session)
            guard self.modelID == modelID else { throw EngineeringAdvisoryIssue.wrongModel }
        }
        guard !steps.contains(where: { $0.matches(draft) }) else { throw EngineeringAdvisoryIssue.duplicate }
        scopeID = draft.binding.scopeID; projectID = draft.binding.projectID; self.modelID = modelID
        steps.append(EngineeringAdvisoryStep(draft: draft))
    }

    /// Reopen the next explicitly queued listed row, rebuild exact excerpt,
    /// compare the original approved hashes, then show a fresh payload.
    /// No inference until a separate begin() + single claim().
    package func prepareNext(session: EngineeringReadSession, modelID: String,
                             ownerConfirmed: Bool) throws -> EngineeringAnalysisDraft {
        guard ownerConfirmed else { throw EngineeringAdvisoryIssue.denied }
        try checkScope(session)
        guard self.modelID == modelID else { throw EngineeringAdvisoryIssue.wrongModel }
        guard canPrepareNext, !session.analysisRunning,
              let index = steps.firstIndex(where: { $0.status == .pending }),
              let scopeID, let projectID else { throw EngineeringAdvisoryIssue.wrongState }
        sealed = true
        let expected = steps[index]
        do {
            try session.readSelected(scopeID: scopeID, projectID: projectID, entryID: expected.rowID, ownerConfirmed: true)
            guard let preview = session.preview else { throw EngineeringAdvisoryIssue.changedExcerpt }
            let draft = try session.prepareAnalysis(scopeID: scopeID, projectID: projectID, entryID: expected.rowID,
                readRevision: preview.revision, firstLine: expected.firstLine, lastLine: expected.lastLine,
                kind: expected.kind, modelID: modelID, ownerConfirmed: true)
            guard expected.matches(draft), draft.binding.scopeID == scopeID, draft.binding.projectID == projectID else {
                session.clearAnalysis(); throw EngineeringAdvisoryIssue.changedExcerpt
            }
            steps[index].status = .awaitingApproval
            currentStepID = expected.id
            preparedDraftID = draft.id
            return draft
        } catch {
            session.clearAnalysis()
            steps[index].status = .stale
            clearCurrent()
            throw EngineeringAdvisoryIssue.changedExcerpt
        }
    }

    package func begin(session: EngineeringReadSession, draftID: UUID, modelID: String,
                       ownerConfirmed: Bool) throws -> EngineeringAnalysisRun {
        guard ownerConfirmed else { throw EngineeringAdvisoryIssue.denied }
        try checkScope(session)
        guard self.modelID == modelID else { throw EngineeringAdvisoryIssue.wrongModel }
        guard !stopped, ownsDraft(draftID), let index = currentIndex(),
              steps[index].status == .awaitingApproval,
              let draft = session.analysisDraft, draft.id == draftID, steps[index].matches(draft) else {
            throw EngineeringAdvisoryIssue.wrongState
        }
        do {
            let run = try session.beginAnalysis(draftID: draftID, modelID: modelID, ownerConfirmed: true)
            steps[index].status = .running
            steps[index].runID = run.id
            currentRunID = run.id
            return run
        } catch {
            steps[index].status = .stale
            clearCurrent()
            throw error
        }
    }

    package func current(session: EngineeringReadSession, run: EngineeringAnalysisRun, modelID: String) -> Bool {
        if scopeID != nil && (scopeID != session.index?.scopeID || projectID != session.index?.projectID) {
            revoke(); return false
        }
        guard !stopped, scopeID == session.index?.scopeID, projectID == session.index?.projectID,
              self.modelID == modelID, currentRunID == run.id, preparedDraftID == run.draft.id,
              let index = currentIndex(), steps[index].status == .running,
              steps[index].matches(run.draft) else { return false }
        return session.analysisCurrent(run, modelID: modelID)
    }

    /// Called exactly before existing reviewer POST. The existing session
    /// performs the byte recheck and consumes its one-shot token.
    package func claim(session: EngineeringReadSession, run: EngineeringAnalysisRun, modelID: String) -> Bool {
        guard current(session: session, run: run, modelID: modelID), let index = currentIndex(),
              !steps[index].authorizedAttempt, summary.authorizedAttempts < Self.maxSteps else { return false }
        guard session.claimAnalysis(run, modelID: modelID) else {
            // Existing session cleared a changed source before dispatch.
            // Preserve a terminal stale status, not a fictional attempt.
            if !session.analysisCurrent(run, modelID: modelID) {
                steps[index].status = .stale
                steps[index].result = nil
                clearCurrent()
            }
            return false
        }
        steps[index].authorizedAttempt = true
        return true
    }

    /// A step is completed only after the actual local reviewer receipt and
    /// successful existing session post-response source recheck. Otherwise
    /// never retain the model's advisory text as a completed result.
    package func complete(session: EngineeringReadSession, run: EngineeringAnalysisRun, modelID: String,
                          result: EngineeringAnalysisResult, receipt: EngineeringLocalReviewReceipt?) throws {
        try checkScope(session)
        guard current(session: session, run: run, modelID: modelID), let index = currentIndex(),
              steps[index].authorizedAttempt else { throw EngineeringAdvisoryIssue.wrongState }
        guard let receipt, receipt.runID == run.id, receipt.completion == .completed else {
            fail(session: session, run: run, status: .failed, receipt: receipt)
            throw EngineeringAdvisoryIssue.missingReceipt
        }
        do {
            try session.completeAnalysis(run, modelID: modelID, result: result)
            steps[index].receipt = receipt
            steps[index].result = result
            steps[index].status = .completed
            clearCurrent()
        } catch {
            steps[index].receipt = receipt
            steps[index].result = nil
            steps[index].status = .stale
            clearCurrent()
            throw error
        }
    }

    /// Handles both normal failed completion and a late metadata-only
    /// receipt after explicit cancellation. Never restore cancelled output,
    /// touch another scope, or allow a retry of the failed step.
    package func fail(session: EngineeringReadSession, run: EngineeringAnalysisRun,
                      status: EngineeringAdvisoryStepStatus, receipt: EngineeringLocalReviewReceipt?) {
        guard [.failed,.stale,.cancelled].contains(status),
              scopeID == session.index?.scopeID, projectID == session.index?.projectID,
              let index = steps.firstIndex(where: { $0.runID == run.id }),
              steps[index].matches(run.draft) else { return }
        guard steps[index].status == .running || steps[index].status == .cancelled else { return }
        if steps[index].authorizedAttempt, let receipt, receipt.runID == run.id { steps[index].receipt = receipt }
        if steps[index].status == .running { steps[index].status = status }
        steps[index].result = nil
        session.failAnalysis(run)
        if currentRunID == run.id { clearCurrent() }
    }

    /// Cancel only the currently previewed or running step. A later pending
    /// step still needs explicit Show next and Run actions.
    package func cancelCurrent(session: EngineeringReadSession) {
        guard scopeID == session.index?.scopeID, projectID == session.index?.projectID,
              let index = currentIndex() else { return }
        if steps[index].status == .awaitingApproval || steps[index].status == .running {
            steps[index].status = .cancelled
            steps[index].result = nil
            if session.analysisDraft?.id == preparedDraftID { session.clearAnalysis() }
        }
        clearCurrent()
    }

    /// Stop is terminal for this plan; no enqueue/resume after stop.
    package func stop(session: EngineeringReadSession) {
        guard scopeID == session.index?.scopeID, projectID == session.index?.projectID else { revoke(); return }
        cancelCurrent(session: session)
        sealed = true; stopped = true
        for index in steps.indices where !steps[index].status.terminal {
            steps[index].status = .cancelled
            steps[index].result = nil
        }
    }

    package func clearUnstarted(ownerConfirmed: Bool) throws {
        guard ownerConfirmed else { throw EngineeringAdvisoryIssue.denied }
        guard !sealed, !stopped, summary.authorizedAttempts == 0 else { throw EngineeringAdvisoryIssue.sealed }
        revoke()
    }

    /// Scope change, directory close, project/profile switch or view close:
    /// drop all metadata, advisory results and run references. No persistence.
    package func revoke() {
        scopeID = nil; projectID = nil; modelID = nil; steps = []
        sealed = false; stopped = false
        clearCurrent()
    }

    private func currentIndex() -> Int? {
        guard let currentStepID else { return nil }
        return steps.firstIndex { $0.id == currentStepID }
    }
    private func clearCurrent() {
        currentStepID = nil; preparedDraftID = nil; currentRunID = nil
    }
}
