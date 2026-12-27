import Foundation
@testable import MainApp
@testable import MainCore
import Testing

@MainActor private final class M81Fixture {
    let root = URL(fileURLWithPath: "/private/tmp/main-m81-fixture-" + UUID().uuidString, isDirectory: true)
    let secret = "synthetic-only phrase 81"
    let source = "units.py", suite = "test_units.py"
    let originals: [String:Data]
    var journalDirectory: URL?
    init(body: String = "def scale(a,b):\n    return a + b\n",
         tests: String = "from units import scale\nassert scale(7,4) == 28\nassert scale(2,2) == 4\n") throws {
        originals = [source: Data(body.utf8), suite: Data(tests.utf8)]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        for (name, bytes) in originals { try bytes.write(to: root.appendingPathComponent(name)) }
    }
    func clean() {
        try? FileManager.default.removeItem(at: root)
        if let journalDirectory { try? FileManager.default.removeItem(at: journalDirectory) }
    }
    func originalMatches() throws -> Bool {
        try originals.allSatisfy { name, bytes in try Data(contentsOf: root.appendingPathComponent(name)) == bytes }
    }
    func prepare(_ host: EngineeringAgentCoordinator, valid: @escaping @MainActor () -> Bool = { true }) throws {
        try host.selectFolder(root, ownerSelected: true, valid: valid)
        let manifest = try #require(host.manifest)
        try host.prepareNew(displayed: manifest, goal: "Исправь scale по тестам", intent: .repair,
            modelName: EngineeringModelID.synthetic.name, limits: EngineeringLimits(modelTokens: 0),
            passphrase: secret, reviewer: EngineeringLocalReviewer(), ownerConfirmed: true, valid: valid)
        journalDirectory = host.journalDirectory
    }
    func run(_ host: EngineeringAgentCoordinator, valid: @escaping @MainActor () -> Bool = { true }) async throws {
        let approval = try host.approveRun(ownerConfirmed: true, valid: valid)
        try await host.run(approval, valid: valid)
    }
}

@MainActor struct EngineeringAgentCoordinatorTests {
    @Test func explicitReadRunAndDigestBoundHandoff() async throws {
        let fixture = try M81Fixture(), host = EngineeringAgentCoordinator(), reviewer = EngineeringLocalReviewer()
        defer { host.revoke(); fixture.clean() }
        var allowed = true
        let valid: @MainActor () -> Bool = { allowed }
        #expect(throws: EngineeringIssue.denied) { try host.selectFolder(fixture.root, ownerSelected: false, valid: valid) }
        #expect(host.manifest == nil && host.state == nil)
        try host.selectFolder(fixture.root, ownerSelected: true, valid: valid)
        let manifest = try #require(host.manifest)
        #expect(Set(manifest.files.map(\.path)) == Set(fixture.originals.keys))
        #expect(host.journalDirectory == nil && host.state == nil && host.commandRows.isEmpty)
        #expect(throws: EngineeringIssue.denied) {
            try host.prepareNew(displayed: manifest, goal: "Исправь scale", intent: .repair,
                modelName: EngineeringModelID.synthetic.name, limits: EngineeringLimits(modelTokens: 0),
                passphrase: fixture.secret, reviewer: reviewer, ownerConfirmed: false, valid: valid)
        }
        try host.prepareNew(displayed: manifest, goal: "Исправь scale по тестам", intent: .repair,
            modelName: EngineeringModelID.synthetic.name, limits: EngineeringLimits(modelTokens: 0),
            passphrase: fixture.secret, reviewer: reviewer, ownerConfirmed: true, valid: valid)
        fixture.journalDirectory = host.journalDirectory
        #expect(host.state?.commands == 0 && host.state?.attempts == 0 && host.state?.runs.isEmpty == true)
        #expect(reviewer.totals.requests == 0 && host.commandRows.count == 8)
        #expect(host.commandRows.allSatisfy { $0.argv.first == "/usr/bin/sandbox-exec" })
        #expect(throws: EngineeringIssue.denied) { _ = try host.approveRun(ownerConfirmed: false, valid: valid) }
        let stale = try host.approveRun(ownerConfirmed: true, valid: valid)
        allowed = false
        await #expect(throws: EngineeringIssue.denied) { try await host.run(stale, valid: valid) }
        #expect(host.state?.commands == 0)
        allowed = true
        await #expect(throws: EngineeringIssue.denied) { try await host.run(stale, valid: valid) }
        try await fixture.run(host, valid: valid)
        #expect(host.state?.status == .verified && host.state?.runs.map(\.exitCode) == [0,1,0,0])
        let originalUnchanged = try fixture.originalMatches()
        #expect(originalUnchanged && reviewer.totals.requests == 0)
        let review = try #require(host.patchReview)
        #expect(review.files == [fixture.source] && review.patch.contains("return a * b"))
        let bad = EngineeringAgentCoordinator.PatchReview(jobID: review.jobID, files: review.files,
            patch: review.patch, sha256: "wrong", manifest: review.manifest)
        #expect(throws: EngineeringIssue.denied) { try host.decide(bad, accept: true, ownerConfirmed: true, valid: valid) }
        #expect(throws: EngineeringIssue.denied) { try host.decide(review, accept: true, ownerConfirmed: false, valid: valid) }
        try host.decide(review, accept: true, ownerConfirmed: true, valid: valid)
        let output = try #require(host.journalDirectory).appendingPathComponent("review.patch")
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(throws: EngineeringIssue.denied) { try host.export(review, ownerConfirmed: false, valid: valid) }
        try host.export(review, ownerConfirmed: true, valid: valid)
        let publishedBytes = try Data(contentsOf: output)
        #expect(host.exportedFile == output && publishedBytes == Data(review.patch.utf8))
        #expect(throws: EngineeringIssue.denied) { try host.export(review, ownerConfirmed: true, valid: valid) }
        #expect(try fixture.originalMatches())
    }

    @Test func journalResumeRequiresFreshManifestAndRetainsVerifiedDiff() async throws {
        let fixture = try M81Fixture(), host = EngineeringAgentCoordinator()
        defer { host.revoke(); fixture.clean() }
        try fixture.prepare(host)
        // Derive the probe key before RUN so no expensive operation masks
        // a still-retained monitor/journal immediately after RUN completes.
        let id = try #require(host.state?.id)
        var phraseBytes = Array(fixture.secret.utf8)
        defer { phraseBytes.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let reopenKey = try phraseBytes.withUnsafeBytes { try EngineeringJournalKey.derive($0, jobID: id) }
        try await fixture.run(host)
        let review = try #require(host.patchReview)
        let originalSelection = try #require(host.manifest)
        try host.close()
        // Check real journal flock release immediately, before the next host
        // selects the folder. No sleep/poll/retry hides an overlapping lock.
        do {
            let reopenedJournal = try EngineeringJournal(id: id, key: reopenKey, create: false)
            let savedState = try reopenedJournal.load()
            #expect(savedState.status == .verified && savedState.runs.count == 4)
        }
        let resumed = EngineeringAgentCoordinator()
        defer { resumed.revoke() }
        try resumed.selectFolder(fixture.root, ownerSelected: true, valid: { true })
        let manifest = try #require(resumed.manifest)
        #expect(originalSelection.sameEntries(manifest))
        #expect(throws: EngineeringIssue.denied) {
            try resumed.prepareResume(displayed: manifest, jobID: id, passphrase: fixture.secret,
                reviewer: EngineeringLocalReviewer(), ownerConfirmed: false, valid: { true })
        }
        try resumed.prepareResume(displayed: manifest, jobID: id, passphrase: fixture.secret,
            reviewer: EngineeringLocalReviewer(), ownerConfirmed: true, valid: { true })
        #expect(resumed.state?.status == .verified)
        #expect(resumed.patchReview == review && resumed.state?.runs.count == 4)
        #expect(throws: EngineeringIssue.denied) { _ = try resumed.approveRun(ownerConfirmed: true, valid: { true }) }
        try resumed.decide(review, accept: true, ownerConfirmed: true, valid: { true })
        try resumed.export(review, ownerConfirmed: true, valid: { true })
        #expect(try fixture.originalMatches())
    }

    @Test func unknownCheckpointCannotRunOrPublishPatch() async throws {
        let fixture = try M81Fixture(), host = EngineeringAgentCoordinator()
        defer { host.revoke(); fixture.clean() }
        try fixture.prepare(host)
        let original = try #require(host.state)
        try host.close()
        var bytes = Array(fixture.secret.utf8)
        defer { bytes.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let key = try bytes.withUnsafeBytes { try EngineeringJournalKey.derive($0, jobID: original.id) }
        do {
            let journal = try EngineeringJournal(id: original.id, key: key, create: false)
            var pending = original
            pending.pending = true; pending.status = .running; pending.commands = 1
            try journal.save(pending, prior: original)
        }
        let resumed = EngineeringAgentCoordinator()
        defer { resumed.revoke() }
        try resumed.selectFolder(fixture.root, ownerSelected: true, valid: { true })
        let displayed = try #require(resumed.manifest)
        try resumed.prepareResume(displayed: displayed, jobID: original.id, passphrase: fixture.secret,
            reviewer: EngineeringLocalReviewer(), ownerConfirmed: true, valid: { true })
        #expect(resumed.isUnknown && resumed.patchReview == nil && !resumed.canRun)
        #expect(throws: EngineeringIssue.denied) { _ = try resumed.approveRun(ownerConfirmed: true, valid: { true }) }
        #expect(resumed.state?.commands == 1 && resumed.state?.runs.isEmpty == true)
        #expect(try fixture.originalMatches())
    }

    @Test func questionRequiresOwnerReplyAndNewApproval() async throws {
        let fixture = try M81Fixture(body: "def scale(a,b):\n    return a - b\n",
                                     tests: "from units import scale\nassert scale(2,2) == 4\n")
        let host = EngineeringAgentCoordinator()
        defer { host.revoke(); fixture.clean() }
        try fixture.prepare(host)
        try await fixture.run(host)
        #expect(host.state?.status == .question && host.state?.attempts == 1)
        #expect(throws: EngineeringIssue.denied) { _ = try host.approveRun(ownerConfirmed: true, valid: { true }) }
        try host.reply("a * b", valid: { true })
        #expect(host.state?.status == .paused && host.state?.attempts == 1)
        try await fixture.run(host)
        #expect(host.state?.status == .verified && host.state?.attempts == 2)
        #expect(try fixture.originalMatches())
    }

    @Test func inFlightCancelWaitsForTerminalReceiptAndRevocationCannotRerun() async throws {
        let fixture = try M81Fixture(body: "def scale(a,b):\n    while True:\n        pass\n")
        let host = EngineeringAgentCoordinator()
        defer { host.revoke(); fixture.clean() }
        try fixture.prepare(host)
        let approval = try host.approveRun(ownerConfirmed: true, valid: { true })
        let task = Task { @MainActor in try await host.run(approval, valid: { true }) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while host.state?.runs.isEmpty != false && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(host.running)
        #expect(!host.canClose)
        #expect(throws: EngineeringIssue.denied) { try host.close() }
        try await Task.sleep(for: .milliseconds(150))
        try host.cancel(ownerConfirmed: true)
        try await task.value
        #expect(host.state?.status == .cancelled && host.state?.runs.last?.outcome == .cancelled)
        #expect(host.canClose && !host.canRun)
        #expect(try fixture.originalMatches())
        host.revoke()
        #expect(host.revoked && host.state == nil && host.patchReview == nil && host.manifest == nil)
    }
}
