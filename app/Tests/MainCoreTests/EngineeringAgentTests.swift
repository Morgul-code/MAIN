import Darwin
import Foundation
import Testing
@testable import MainCore

@MainActor private final class Repo {
    let directory = URL(fileURLWithPath: "/private/tmp/main-m8-test-" + UUID().uuidString, isDirectory: true)
    let id = UUID(), project = UUID()
    let key = Data(repeating: 72, count: 32)
    let session = EngineeringReadSession()
    var checkpoint: URL?
    let source = "maths/units.py", tests = "tests/test_values.py"
    let goal = "Исправь расчёт units по тестам"

    init(_ body: String = "def scale(a,b):\n    return a + b\n",
         _ checks: String = "from maths.units import scale\n\ndef test_values():\n    assert scale(7,4) == 28\n    assert scale(2,2) == 4\n",
         extra: [String:String] = [:]) throws {
        guard mkdir(directory.path, 0o700) == 0 else { throw EngineeringIssue.denied }
        for (path,text) in extra.merging([source:body,tests:checks], uniquingKeysWith: { $1 }) {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    func close() {
        session.revoke()
        try? FileManager.default.removeItem(at: directory)
        if let checkpoint { try? FileManager.default.removeItem(at: checkpoint) }
    }
    func read(_ path: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(path)) }
    func agent(limits: EngineeringLimits? = nil, provider: (any EngineeringModelProvider)? = nil,
               resume: Bool = false, change: String? = nil) throws -> EngineeringAgent {
        try session.openSelected(directory, projectID: project, ownerConfirmed: true)
        let journal = try EngineeringJournal(id: id, key: key, create: !resume)
        checkpoint = journal.directory
        return try EngineeringAgent(session: session, scope: #require(session.index).scopeID, project: project,
            goal: change ?? goal, intent: change == nil ? .repair : .change, limits: limits ?? EngineeringLimits(), journal: journal,
            provider: provider ?? EngineeringSyntheticModel(), resume: resume, ownerConfirmed: true)
    }
}

@MainActor private func runAgent(_ agent: EngineeringAgent,
                                 progress: @escaping EngineeringAgent.Progress = { _ in }) async throws {
    try await agent.run(commands: [.build,.test], ownerConfirmed: true,
                        expires: Date().addingTimeInterval(60), valid: { true }, progress: progress)
}

@MainActor struct EngineeringAgentTests {
    @Test func realRedGreenAndExplicitHandoff() async throws {
        let repo = try Repo(extra: ["other.py":"def unrelated(flag):\n    return flag\n", ".env":"excluded"])
        defer { repo.close() }
        let source = try repo.read(repo.source), tests = try repo.read(repo.tests)
        let agent = try repo.agent()
        #expect(agent.analysis.dependencies[repo.tests] == [repo.source])
        #expect(agent.analysis.relevant.first == repo.source)
        #expect(!agent.analysis.relevant.contains(".env"))
        var log = [String]()
        try await runAgent(agent) { log.append($0) }
        #expect(agent.state.status == .verified)
        #expect(agent.state.runs.map(\.exitCode) == [0,1,0,0])
        #expect(agent.state.runs.map(\.command) == [.build,.test,.build,.test])
        #expect(agent.state.runs.last?.cases.count == 2)
        #expect(agent.state.runs.last?.successful == true)
        #expect(agent.state.runs.first?.manifest != agent.state.runs.last?.manifest)
        #expect(log.contains(where: { $0.contains("+    return a * b") }))
        #expect(try repo.read(repo.source) == source && repo.read(repo.tests) == tests)
        let result = try agent.result
        #expect(result.files == [repo.source])
        #expect(try Data(contentsOf: agent.currentDirectory.appendingPathComponent(repo.source)) != source)
        #expect(try Data(contentsOf: agent.currentDirectory.appendingPathComponent(repo.tests)) == tests)
        #expect(throws: EngineeringIssue.denied) {
            _ = try agent.decide(accept: true, reviewedSHA256: "wrong", ownerConfirmed: true)
        }
        let bytes = Data(result.patch.utf8)
        let accepted = try agent.decide(accept: true, reviewedSHA256: EngineeringPatchHash.sha256(bytes), ownerConfirmed: true)
        #expect(accepted == bytes && agent.state.status == .accepted)
        let digest = EngineeringPatchHash.sha256(bytes)
        let file = try agent.exportAcceptedPatch(reviewedSHA256: digest, ownerConfirmed: true)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(file.deletingLastPathComponent().path == repo.checkpoint?.path)
        #expect(throws: EngineeringIssue.denied) {
            _ = try agent.exportAcceptedPatch(reviewedSHA256: digest, ownerConfirmed: true)
        }
        #expect(try repo.read(repo.source) == source && repo.read(repo.tests) == tests)
    }

    @Test func passingSuiteDoesNotInventAChange() async throws {
        let repo = try Repo("def scale(a,b):\n    return a*b\n")
        defer { repo.close() }
        let agent = try repo.agent()
        try await runAgent(agent)
        #expect(agent.state.status == .verified && agent.state.attempts == 0)
        #expect(try agent.result.patch.isEmpty)
    }

    @Test func syntaxThenTwoIndependentFailures() async throws {
        let repo = try Repo("def shift(v)\n    return v - 4\n", """
            import unittest
            from maths.units import shift
            from price import cost
            class Values(unittest.TestCase):
                def test_shift(self):
                    self.assertEqual(shift(9), 12)
                    self.assertEqual(shift(-1), 2)
                def test_cost(self):
                    self.assertEqual(cost(7, 3), 4)
                    self.assertEqual(cost(2, 6), -4)
            """, extra: ["price.py":"def cost(x,y):\n    return x * y\n"])
        defer { repo.close() }
        let agent = try repo.agent()
        try await runAgent(agent)
        #expect(agent.state.status == .verified)
        #expect(agent.state.runs.map(\.exitCode) == [2,0,1,0,1,0,0])
        #expect(agent.state.edits.count == 3)
        #expect(try agent.result.files == [repo.source,"price.py"])
        #expect(agent.state.runs.last?.cases.count == 4)
    }
}

extension EngineeringAgentTests {
    @Test func noExecutionWithoutExactConsent() async throws {
        let repo = try Repo()
        defer { repo.close() }
        let agent = try repo.agent()
        for bad in ["sh", "test; echo", "/usr/bin/python3", "build --help", "../test", ""] {
            #expect(EngineeringCommand(rawValue: bad) == nil)
        }
        for (consent,operations,ttl) in [(false,EngineeringCommand.allCases,60.0),
                                         (true,[.build],60.0), (true,[.build,.test],-1.0)] {
            await #expect(throws: EngineeringIssue.denied) {
                try await agent.run(commands: Set(operations), ownerConfirmed: consent,
                                    expires: Date().addingTimeInterval(ttl), valid: { true })
            }
        }
        #expect(agent.state.commands == 0)
    }

    @Test func timeoutKillsRealLoop() async throws {
        let repo = try Repo("def scale(a,b):\n    while True:\n        pass\n")
        defer { repo.close() }
        let agent = try repo.agent(limits: EngineeringLimits(timeoutMS: 800))
        try await runAgent(agent)
        #expect(agent.state.status == .failed)
        #expect(agent.state.runs.last?.command == .test)
        #expect(agent.state.runs.last?.outcome == .timeout)
        #expect(agent.state.runs.last?.signal == SIGKILL)
        #expect(agent.state.runs.last?.successful == false)
    }

    @Test func cancelDuringTestIsTerminal() async throws {
        let repo = try Repo("def scale(a,b):\n    while True:\n        pass\n")
        defer { repo.close() }
        let agent = try repo.agent()
        try await runAgent(agent) { event in
            if event.hasPrefix("test ·") {
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    try? agent.cancel()
                }
            }
        }
        #expect(agent.state.status == .cancelled && agent.state.attempts == 0)
        #expect(agent.state.runs.last?.outcome == .cancelled)
        #expect(agent.state.runs.last?.signal == SIGKILL)
        await #expect(throws: EngineeringIssue.denied) { try await runAgent(agent) }
    }

    @Test func pauseAndRecoverWithFreshGrantAndNoRepeat() async throws {
        let repo = try Repo()
        defer { repo.close() }
        var agent: EngineeringAgent? = try repo.agent()
        try await runAgent(agent!) { line in
            if line.hasPrefix("build ·"), agent?.state.edits.count == 1 { agent?.pause() }
        }
        #expect(agent?.state.status == .paused && agent?.state.runs.count == 2)
        let oldCopy = try #require(agent?.currentDirectory)
        let journal = try #require(repo.checkpoint)
        let bytes = try Data(contentsOf: journal.appendingPathComponent("state.sealed"))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("scale"))
        #expect(throws: EngineeringIssue.staleCheckpoint) {
            _ = try EngineeringJournal(id: repo.id, key: repo.key, create: false)
        }
        agent = nil
        repo.session.revoke()
        #expect(!FileManager.default.fileExists(atPath: oldCopy.path))
        let restored = try repo.agent(resume: true)
        #expect(restored.state.status == .paused)
        #expect(restored.state.attempts == 1)
        #expect(try restored.result.files == [repo.source])
        try await runAgent(restored)
        #expect(restored.state.runs.map(\.exitCode) == [0,1,0,0])
        let digest = EngineeringPatchHash.sha256(Data(try restored.result.patch.utf8))
        #expect(try restored.decide(accept: false, reviewedSHA256: digest, ownerConfirmed: true) == nil)
        #expect(restored.state.status == .rejected)
    }

    @Test func ambiguityUsesOwnerReplyAndConservesBudget() async throws {
        let repo = try Repo("def scale(a,b):\n    return a - b\n", "from maths.units import scale\nassert scale(2,2) == 4\n")
        defer { repo.close() }
        let agent = try repo.agent()
        try await runAgent(agent)
        #expect(agent.state.status == .question && agent.state.edits.isEmpty)
        try agent.reply("a * b")
        try await runAgent(agent)
        #expect(agent.state.status == .verified && agent.state.attempts == 2)
        #expect(try agent.result.patch.contains("return a * b"))
    }

    @Test func multipleResourceLimitsAreIndependent() async throws {
        for limits in [try EngineeringLimits(iterations: 1), try EngineeringLimits(commands: 3)] {
            let repo = try Repo("def scale(a,b)\n    return a+b\n")
            defer { repo.close() }
            let agent = try repo.agent(limits: limits)
            try await runAgent(agent)
            #expect(agent.state.status == .exhausted)
            #expect(agent.state.commands == 3 && agent.state.attempts == 1)
            #expect(agent.state.reservedTokens == 0)
            #expect(throws: EngineeringIssue.wrongState) {
                _ = try agent.decide(accept: true, reviewedSHA256: "", ownerConfirmed: true)
            }
        }
    }

    @Test func rejectsUntrustedSourceAndShellOrEscape() async throws {
        for program in ["import os\nos.system('id')\n", "def scale(a,b):\n    return open('../escape')\n",
                        "def scale(a,b):\n    return a.__class__\n", "import socket\n"] {
            let repo = try Repo(program)
            defer { repo.close() }
            let agent = try repo.agent()
            try await runAgent(agent)
            #expect(agent.state.status == .failed && agent.state.attempts == 0)
            #expect(agent.state.runs.map(\.exitCode) == [3])
            #expect(agent.state.runs.first?.stderr == "unsupported\n")
            #expect(agent.state.runs.first?.stdout.contains("escape") == false)
        }
    }

    @Test func deniedPathsSecretsAndLinksNeverReachChild() throws {
        let repo = try Repo(extra: ["safe.py":"password = 'sample'\n"])
        defer { repo.close() }
        #expect(throws: EngineeringReadIssue.sensitiveText) { _ = try repo.agent() }
        let safe = repo.directory.appendingPathComponent("safe.py")
        try FileManager.default.removeItem(at: safe)
        try FileManager.default.createSymbolicLink(at: safe, withDestinationURL: repo.directory.appendingPathComponent(repo.source))
        try repo.session.openSelected(repo.directory, projectID: repo.project, ownerConfirmed: true)
        #expect(repo.session.index?.entries.contains(where: { $0.relativePath == "safe.py" }) == false)
        let tree = try EngineeringTree(files: ["a.py":"def f(x):\n    return x", "test_a.py":"assert f(0) == 0"])
        for path in ["../a.py","/a.py","a.py/../a.py","test_a.py","A.py"] {
            #expect(throws: EngineeringIssue.denied) {
                _ = try tree.editing(.init(path: path, digest: EngineeringPatchHash.sha256(Data((tree.files[path] ?? "").utf8)),
                                          before: "0", after: "1", reason: "change"))
            }
        }
    }

    @Test func copyStaleOriginalAndStaleHandoff() async throws {
        for original in [false,true] {
            let repo = try Repo()
            defer { repo.close() }
            let agent = try repo.agent()
            let folder = original ? repo.directory : agent.currentDirectory
            try Data("changed".utf8).write(to: folder.appendingPathComponent(repo.source))
            await #expect(throws: (any Error).self) { try await runAgent(agent) }
            #expect(agent.state.commands == 0)
        }
        let repo = try Repo()
        defer { repo.close() }
        let agent = try repo.agent()
        try await runAgent(agent)
        let digest = EngineeringPatchHash.sha256(Data(try agent.result.patch.utf8))
        try Data("changed".utf8).write(to: repo.directory.appendingPathComponent(repo.tests))
        #expect(throws: EngineeringReadIssue.changed) {
            _ = try agent.decide(accept: true, reviewedSHA256: digest, ownerConfirmed: true)
        }
    }

    @Test func authenticatedJournalAndUnknownOutcomeDoNotReplay() async throws {
        let repo = try Repo()
        defer { repo.close() }
        var agent: EngineeringAgent? = try repo.agent()
        let initial = try #require(agent?.state)
        agent = nil
        do {
            let wrong = try EngineeringJournal(id: repo.id, key: Data(repeating: 3,count: 32), create: false)
            #expect(throws: EngineeringIssue.corruptCheckpoint) { _ = try wrong.load() }
        }
        do {
            let file = try EngineeringJournal(id: repo.id, key: repo.key, create: false)
            var interrupted = initial
            interrupted.status = .running
            interrupted.commands = 1
            interrupted.pending = true
            try file.save(interrupted, prior: initial)
            #expect(throws: EngineeringIssue.staleCheckpoint) { try file.save(initial, prior: initial) }
        }
        let restored = try repo.agent(resume: true)
        #expect(restored.state.status == .uncertain && restored.state.runs.isEmpty)
        await #expect(throws: EngineeringIssue.denied) { try await runAgent(restored) }
    }
}

@MainActor private final class LocalEngineeringTransport: Transport {
    var requests: [URLRequest] = []
    var outputs: [String] = []
    var cancelPost = false
    var digest = LocalProvider.Model.compact.digest
    func fetch(_ request: URLRequest) async throws -> Reply {
        requests.append(request)
        let object: [String:Any]
        if request.httpMethod == "GET" {
            object = ["models":[["name": LocalProvider.Model.compact.rawValue, "digest":digest]]]
        } else {
            if cancelPost { throw URLError(.cancelled) }
            guard !outputs.isEmpty else { throw Failure.denied }
            object = ["model":LocalProvider.Model.compact.rawValue, "done":true, "done_reason":"stop",
                      "message":["role":"assistant", "content":outputs.removeFirst()],
                      "prompt_eval_count":200, "eval_count":70]
        }
        return try Reply(status: 200, body: JSONSerialization.data(withJSONObject: object))
    }
    func lines(_ request: URLRequest, read: @escaping @MainActor (String) throws -> Bool) async throws {
        throw Failure.denied
    }
}

extension EngineeringAgentTests {
    @Test func pinnedLocalAdapterRetriesFromNewEvidenceOnly() async throws {
        let repo = try Repo(extra: ["other.py":"def unrelated(flag):\n    return flag\n"])
        defer { repo.close() }
        let http = LocalEngineeringTransport()
        http.outputs = [
            #"{"before":"a + b","after":"a - b","reason":"first hypothesis"}"#,
            #"{"before":"a - b","after":"a * b","reason":"corrected from observed output"}"#
        ]
        let reviewer = EngineeringLocalReviewer(http: http)
        let agent = try repo.agent(provider: EngineeringLocalModel(reviewer: reviewer, model: .compact))
        try await runAgent(agent)
        #expect(agent.state.status == .verified && agent.state.attempts == 2)
        #expect(agent.state.reservedTokens == 16384 && reviewer.totals.requests == 2)
        #expect(agent.state.runs.map(\.exitCode) == [0,1,0,1,0,0])
        #expect(http.requests.map(\.url?.path) == ["/api/tags","/api/chat","/api/tags","/api/chat"])
        #expect(http.requests.allSatisfy { $0.url?.host == "127.0.0.1" && $0.url?.port == 11438 })
        let last = String(decoding: try #require(http.requests.last?.httpBody), as: UTF8.self)
        #expect(last.contains("a - b") && last.contains("actual") && !last.contains("unrelated"))
        #expect(!last.contains(repo.directory.path))
    }

    @Test func modelDeniedByBudgetPinOrMalformedToolOutput() async throws {
        for failure in ["budget","digest","extra","duplicate"] {
            let repo = try Repo()
            defer { repo.close() }
            let http = LocalEngineeringTransport()
            if failure == "digest" { http.digest = "wrong" }
            http.outputs = [failure == "extra"
                ? #"{"before":"a + b","after":"a * b","reason":"test","command":"sh"}"#
                : #"{"before":"a + b","after":"a * b","after":"a / b","reason":"test"}"#]
            let model = EngineeringLocalModel(reviewer: EngineeringLocalReviewer(http: http), model: .compact)
            let agent = try repo.agent(limits: EngineeringLimits(modelTokens: failure == "budget" ? 8191 : 8192),
                                       provider: model)
            if failure == "budget" {
                try await runAgent(agent)
                #expect(agent.state.status == .exhausted && http.requests.isEmpty)
            } else {
                await #expect(throws: (any Error).self) { try await runAgent(agent) }
                #expect(agent.state.status == .failed && agent.state.reservedTokens == 8192)
                if failure == "digest" { #expect(http.requests.count == 1) }
            }
            #expect(agent.state.edits.isEmpty)
        }
    }

    @Test func oversizedOutputNeverBecomesSuccessfulReceipt() async throws {
        let name = String(repeating: "abc", count: 260)
        let checks = (0..<96).map { "assert \(name)(\($0)) == \($0)" }.joined(separator:"\n")
        // Split the 96 assertions across files to stay below each file cap.
        let lines = checks.components(separatedBy: "\n")
        var extra = [String:String]()
        for n in 1..<8 {
            extra["test_part\(n).py"] = "from maths.units import \(name)\n" + lines[(12*n)..<(12*n + 12)].joined(separator:"\n")
        }
        let repo = try Repo("def \(name)(v):\n    return v\n",
            "from maths.units import \(name)\n" + lines.prefix(12).joined(separator:"\n"), extra: extra)
        defer { repo.close() }
        let agent = try repo.agent()
        try await runAgent(agent)
        #expect(agent.state.status == .failed)
        #expect(agent.state.runs.last?.outcome == .overflow)
        #expect(agent.state.runs.last?.successful == false)
    }

    @Test func revokedSessionKillsInFlightChildAndDropsAuthority() async throws {
        let repo = try Repo("def scale(a,b):\n    while True:\n        pass\n")
        defer { repo.close() }
        let agent = try repo.agent()
        await #expect(throws: (any Error).self) {
            try await runAgent(agent) { line in
                if line.hasPrefix("test ·") {
                    Task {
                        try? await Task.sleep(for: .milliseconds(150))
                        repo.session.revoke()
                    }
                }
            }
        }
        #expect(agent.state.status == .failed && agent.state.attempts == 0)
        #expect(agent.state.runs.last?.outcome == .cancelled)
    }
}

extension EngineeringAgentTests {
    @Test func explicitFeatureRequestWithGreenBaseline() async throws {
        let repo = try Repo("def score(a,b):\n    return a + b\n", "from maths.units import score\nassert score(2,2) == 4\n")
        defer { repo.close() }
        let agent = try repo.agent(change: "Измени формулу score на return a * b")
        try await runAgent(agent)
        #expect(agent.state.status == .verified && agent.state.edits.count == 1)
        #expect(agent.state.runs.map(\.exitCode) == [0,0,0,0])
        #expect(try agent.result.patch.contains("+    return a * b"))
    }
}

extension EngineeringAgentTests {
    @Test func failedPatchStageCannotPublishPartialOrReplaceExistingReview() throws {
        let journal = try EngineeringJournal(id: UUID(), key: Data(repeating: 81, count: 32), create: true)
        defer { try? FileManager.default.removeItem(at: journal.directory) }
        var state = EngineeringTaskState(id: journal.id, project: UUID(), base: "synthetic",
            model: EngineeringModelID.synthetic.name, goal: "Synthetic fixture", intent: .repair, limits: try EngineeringLimits())
        state.status = .accepted
        try journal.save(state, prior: nil)
        let patch = Data("synthetic reviewed patch".utf8)
        let output = journal.directory.appendingPathComponent("review.patch")
        #expect(throws: EngineeringIssue.invalidReceipt) {
            _ = try journal.export(patch, write: { file, data in
                try file.write(contentsOf: data.prefix(4))
                throw EngineeringIssue.invalidReceipt
            })
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: journal.directory.path) == ["state.sealed"])
        // Simulate a short successful write; readback/size guard fails closed.
        #expect(throws: EngineeringIssue.invalidReceipt) {
            _ = try journal.export(patch, write: { file, data in try file.write(contentsOf: data.prefix(4)) })
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: journal.directory.path) == ["state.sealed"])
        #expect(try journal.export(patch) == output)
        #expect(try Data(contentsOf: output) == patch)
        #expect(throws: EngineeringIssue.denied) { _ = try journal.export(Data("different".utf8)) }
        #expect(try Data(contentsOf: output) == patch)
    }

    @Test func unknownChildSettlementStaysPendingAndCannotResume() async throws {
        let repo = try Repo()
        defer { repo.close() }
        var agent: EngineeringAgent? = try repo.agent()
        let initial = try #require(agent?.state)
        agent = nil
        var unsettled = initial
        unsettled.status = .running
        unsettled.commands = 1
        unsettled.pending = true
        unsettled.next = .test
        let ordinaryFailure = unsettled.markUnsettledChild(EngineeringIssue.denied)
        #expect(!ordinaryFailure)
        let uncertainChild = unsettled.markUnsettledChild(EngineeringIssue.settlementPending)
        #expect(uncertainChild)
        #expect(unsettled.status == .uncertain && unsettled.pending && unsettled.runs.isEmpty)
        do {
            let journal = try EngineeringJournal(id: repo.id, key: repo.key, create: false)
            try journal.save(unsettled, prior: initial)
            #expect(try journal.load().pending)
        }
        let restored = try repo.agent(resume: true)
        #expect(restored.state.status == .uncertain && restored.state.pending)
        await #expect(throws: EngineeringIssue.denied) { try await runAgent(restored) }
        #expect(restored.state.commands == 1 && restored.state.runs.isEmpty)
    }

    @Test func cancelledEngineeringProviderAttemptCountsAsCancellation() async throws {
        let http = LocalEngineeringTransport()
        http.cancelPost = true
        let reviewer = EngineeringLocalReviewer(http: http)
        let model = EngineeringLocalModel(reviewer: reviewer, model: .compact)
        let source = "def scale(a,b):\n    return a + b\n"
        let request = EngineeringRequest(goal: "Synthetic numeric edit", dialogue: [], path: "units.py",
            digest: EngineeringPatchHash.sha256(Data(source.utf8)), source: source,
            diagnostic: "tested", line: 0, examples: [], previous: [])
        await #expect(throws: (any Error).self) { _ = try await model.propose(request, authorize: { true }) }
        #expect(http.requests.map(\.url?.path) == ["/api/tags","/api/chat"])
        #expect(reviewer.totals.requests == 1 && reviewer.totals.cancelled == 1 && reviewer.totals.failed == 0)
        #expect(reviewer.totals.unknownInput == 1 && reviewer.totals.unknownOutput == 1)
    }
}
