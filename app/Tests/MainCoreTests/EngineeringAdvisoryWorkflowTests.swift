import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MainCore

@MainActor private final class AdvisoryTransport: Transport {
    var requests: [URLRequest] = []
    var replies: [Reply] = []
    var beforeReply: ((Int) throws -> Void)?
    var slowPost = false
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        if slowPost && request.httpMethod == "POST" { try await Task.sleep(for: .seconds(30)) }
        try beforeReply?(requests.count)
        guard !replies.isEmpty else { throw Failure.offline }
        return replies.removeFirst()
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws { throw Failure.denied }
    func enqueue(_ object: Any) throws {
        replies.append(.init(status: 200, body: try JSONSerialization.data(withJSONObject: object)))
    }
}

@MainActor struct EngineeringAdvisoryWorkflowTests {
    private let model = LocalProvider.Model.compact
    private func fixture() throws -> (URL, URL, EngineeringReadSession, EngineeringReadIndex) {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("main-advisory-" + UUID().uuidString)
        let project = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("unique synthetic alpha\nlet a = 1\n".utf8).write(to: project.appendingPathComponent("Alpha.swift"))
        try Data("unique synthetic beta\nlet b = 2\n".utf8).write(to: project.appendingPathComponent("Beta.swift"))
        let session = EngineeringReadSession()
        try session.openSelected(project, projectID: UUID(), ownerConfirmed: true)
        return (base, project, session, try #require(session.index))
    }
    private func add(_ workflow: EngineeringAdvisoryWorkflow, session: EngineeringReadSession,
                     index: EngineeringReadIndex, row: Int, line: Int = 1, kind: EngineeringAnalysisKind = .risks) throws -> EngineeringAnalysisDraft {
        let entry = index.entries[row]
        try session.readSelected(scopeID: index.scopeID, projectID: index.projectID, entryID: entry.id, ownerConfirmed: true)
        let preview = try #require(session.preview)
        let draft = try session.prepareAnalysis(scopeID: index.scopeID, projectID: index.projectID, entryID: entry.id,
            readRevision: preview.revision, firstLine: line, lastLine: line, kind: kind, modelID: model.rawValue, ownerConfirmed: true)
        try workflow.append(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
        return draft
    }
    private func respond(_ transport: AdvisoryTransport, pin: String? = nil, unknown: Bool = false) throws {
        try transport.enqueue(["models":[["name":model.rawValue,"digest":pin ?? model.digest]]])
        if pin != nil { return }
        var response: [String: Any] = ["model":model.rawValue,"done":true,"done_reason":"stop",
            "message":["role":"assistant","content":#"{"summary":"actual mock advice","risks":"no evidence","checks":"review bounds"}"#]]
        if !unknown { response["prompt_eval_count"] = 12; response["eval_count"] = 5 }
        try transport.enqueue(response)
    }
    private func call(_ reviewer: EngineeringLocalReviewer, _ workflow: EngineeringAdvisoryWorkflow,
                      _ session: EngineeringReadSession, _ run: EngineeringAnalysisRun) async throws -> EngineeringAnalysisResult {
        try await reviewer.review(run, model: model,
            valid: { workflow.current(session: session, run: run, modelID: model.rawValue) },
            authorizeDispatch: { workflow.claim(session: session, run: run, modelID: model.rawValue) })
    }

    @Test func threeExplicitReopenedStepsAndSummaryCountsActualMockResults() async throws {
        let (base, project, session, index) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let workflow = EngineeringAdvisoryWorkflow(), transport = AdvisoryTransport(), reviewer = EngineeringLocalReviewer(http: transport)
        let alpha = project.appendingPathComponent("Alpha.swift"), beta = project.appendingPathComponent("Beta.swift")
        let bytesA = try Data(contentsOf: alpha), bytesB = try Data(contentsOf: beta)
        let first = try add(workflow,session: session,index: index,row: 0)
        #expect(!String(describing: workflow.steps).contains("unique synthetic alpha"))
        #expect(throws: EngineeringAdvisoryIssue.duplicate) {
            try workflow.append(session: session, draftID: first.id, modelID: model.rawValue, ownerConfirmed: true)
        }
        _ = try add(workflow,session: session,index: index,row: 1)
        _ = try add(workflow,session: session,index: index,row: 0,line: 2,kind: .tests)
        #expect(workflow.steps.count == 3 && transport.requests.isEmpty)
        #expect(throws: EngineeringAdvisoryIssue.full) {
            try workflow.append(session: session, draftID: try #require(session.analysisDraft).id, modelID: model.rawValue, ownerConfirmed: true)
        }
        for number in 0..<3 {
            let draft = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
            #expect(workflow.steps[number].excerptSHA256 == draft.excerptSHA256)
            #expect(transport.requests.count == number * 2)
            #expect(throws: EngineeringAdvisoryIssue.denied) {
                _ = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: false)
            }
            let run = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
            try respond(transport, unknown: number == 1)
            let result = try await call(reviewer,workflow,session,run)
            let receipt = reviewer.takeReceipt(for: run.id)
            #expect(receipt?.completion == .completed)
            #expect(reviewer.takeReceipt(for: run.id) == nil)
            try workflow.complete(session: session, run: run, modelID: model.rawValue, result: result, receipt: receipt)
            #expect(workflow.steps[number].status == .completed && workflow.steps[number].result == result)
        }
        let summary = workflow.summary
        #expect(summary.terminal && summary.completed == 3 && summary.authorizedAttempts == 3 && summary.transportReceipts == 3)
        #expect(summary.reportedInputTokens == 24 && summary.reportedOutputTokens == 10)
        #expect(summary.unknownInputAttempts == 1 && summary.unknownOutputAttempts == 1)
        #expect(transport.requests.count == 6 && reviewer.totals.requests == 3)
        #expect(throws: EngineeringAdvisoryIssue.wrongState) {
            _ = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        }
        #expect(throws: EngineeringAdvisoryIssue.sealed) { try workflow.clearUnstarted(ownerConfirmed: true) }
        #expect(try Data(contentsOf: alpha) == bytesA)
        #expect(try Data(contentsOf: beta) == bytesB)
    }

    @Test func staleQueuedFileAndUnavailablePinNeverBecomeCompletedResults() async throws {
        let (base, project, session, index) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let workflow = EngineeringAdvisoryWorkflow(), transport = AdvisoryTransport(), reviewer = EngineeringLocalReviewer(http: transport)
        _ = try add(workflow,session: session,index: index,row: 0)
        _ = try add(workflow,session: session,index: index,row: 1)
        try Data("edited alpha".utf8).write(to: project.appendingPathComponent("Alpha.swift"))
        #expect(throws: EngineeringAdvisoryIssue.changedExcerpt) {
            _ = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        }
        #expect(workflow.steps.first?.status == .stale && transport.requests.isEmpty)
        let second = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        let run = try workflow.begin(session: session, draftID: second.id, modelID: model.rawValue, ownerConfirmed: true)
        try respond(transport, pin: "not-pinned")
        await #expect(throws: EngineeringAnalysisIssue.unavailable) { _ = try await call(reviewer,workflow,session,run) }
        workflow.fail(session: session, run: run, status: .failed, receipt: reviewer.takeReceipt(for:run.id))
        #expect(workflow.summary.terminal && workflow.summary.completed == 0 && workflow.summary.stale == 1 && workflow.summary.failed == 1)
        #expect(workflow.summary.authorizedAttempts == 0 && workflow.summary.transportReceipts == 0)
        #expect(workflow.steps.allSatisfy { $0.result == nil } && transport.requests.count == 1)
    }

    @Test func stopDuringGenerationRetainsOnlyLateAccountingAndCancelsPendingSteps() async throws {
        let (base, _, session, index) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let workflow = EngineeringAdvisoryWorkflow(), transport = AdvisoryTransport(), reviewer = EngineeringLocalReviewer(http: transport)
        _ = try add(workflow,session: session,index: index,row: 0)
        _ = try add(workflow,session: session,index: index,row: 1)
        let draft = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        let run = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
        try transport.enqueue(["models":[["name":model.rawValue,"digest":model.digest]]])
        transport.slowPost = true
        let task = Task { @MainActor in try await call(reviewer,workflow,session,run) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while transport.requests.count < 2 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(transport.requests.count == 2)
        workflow.stop(session: session)
        task.cancel()
        await #expect(throws: EngineeringAnalysisIssue.cancelled) { _ = try await task.value }
        workflow.fail(session: session, run: run, status: .cancelled, receipt: reviewer.takeReceipt(for:run.id))
        #expect(workflow.stopped && workflow.summary.terminal && workflow.summary.cancelled == 2)
        #expect(workflow.summary.completed == 0 && workflow.summary.authorizedAttempts == 1 && workflow.summary.transportReceipts == 1)
        #expect(workflow.summary.unknownInputAttempts == 1 && workflow.summary.unknownOutputAttempts == 1)
        #expect(workflow.steps.allSatisfy { $0.result == nil })
        #expect(throws: EngineeringAdvisoryIssue.wrongState) {
            _ = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        }
        #expect(transport.requests.count == 2)
    }

    @Test func sourceChangedBetweenTagsAndClaimIsStaleWithoutAttempt() async throws {
        let (base, project, session, index) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let workflow = EngineeringAdvisoryWorkflow(), mock = AdvisoryTransport(), reviewer = EngineeringLocalReviewer(http: mock)
        _ = try add(workflow,session: session,index: index,row: 0)
        let draft = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        let run = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
        try mock.enqueue(["models":[["name":model.rawValue,"digest":model.digest]]])
        mock.beforeReply = { _ in try Data("edited after tag check".utf8).write(to: project.appendingPathComponent("Alpha.swift")) }
        await #expect(throws: EngineeringAnalysisIssue.denied) { _ = try await call(reviewer,workflow,session,run) }
        workflow.fail(session: session, run: run, status: .failed, receipt: reviewer.takeReceipt(for:run.id))
        #expect(workflow.summary.terminal && workflow.summary.stale == 1 && workflow.summary.authorizedAttempts == 0)
        #expect(workflow.summary.transportReceipts == 0 && mock.requests.count == 1)
        #expect(workflow.steps.first?.result == nil)
    }

    @Test func sourceChangedAfterActualModelAttemptDiscardsResultButCountsReceipt() async throws {
        let (base, project, session, index) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let workflow = EngineeringAdvisoryWorkflow(), mock = AdvisoryTransport(), reviewer = EngineeringLocalReviewer(http: mock)
        _ = try add(workflow,session: session,index: index,row: 0)
        let draft = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        let run = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
        try respond(mock)
        mock.beforeReply = { count in
            if count == 2 { try Data("edited while model ran".utf8).write(to: project.appendingPathComponent("Alpha.swift")) }
        }
        let result = try await call(reviewer,workflow,session,run)
        let receipt = reviewer.takeReceipt(for: run.id)
        #expect(throws: EngineeringAnalysisIssue.changedSource) {
            try workflow.complete(session: session, run: run, modelID: model.rawValue, result: result, receipt: receipt)
        }
        #expect(workflow.summary.completed == 0 && workflow.summary.stale == 1 && workflow.summary.transportReceipts == 1)
        #expect(workflow.summary.reportedInputTokens == 12 && workflow.steps.first?.result == nil)
        #expect(mock.requests.count == 2)
    }

    @Test func modelScopeAndUnconfirmedActionsFailAndRevocationDropsVolatileResults() async throws {
        let (base, _, session, index) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let workflow = EngineeringAdvisoryWorkflow(), mock = AdvisoryTransport(), reviewer = EngineeringLocalReviewer(http: mock)
        _ = try add(workflow,session: session,index: index,row: 0)
        #expect(throws: EngineeringAdvisoryIssue.denied) {
            _ = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: false)
        }
        #expect(throws: EngineeringAdvisoryIssue.wrongModel) {
            _ = try workflow.prepareNext(session: session, modelID: LocalProvider.Model.balanced.rawValue, ownerConfirmed: true)
        }
        let draft = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        let run = try workflow.begin(session: session, draftID: draft.id, modelID: model.rawValue, ownerConfirmed: true)
        try respond(mock)
        let result = try await call(reviewer,workflow,session,run)
        try workflow.complete(session: session, run: run, modelID: model.rawValue, result: result, receipt: reviewer.takeReceipt(for:run.id))
        #expect(workflow.steps.first?.result == result)
        session.revoke()
        #expect(throws: EngineeringAdvisoryIssue.wrongScope) {
            _ = try workflow.prepareNext(session: session, modelID: model.rawValue, ownerConfirmed: true)
        }
        #expect(workflow.steps.isEmpty && workflow.scopeID == nil && workflow.summary.completed == 0)
    }
}
