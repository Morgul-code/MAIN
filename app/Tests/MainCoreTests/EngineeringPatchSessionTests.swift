import Foundation
import Testing
@testable import MainCore

@MainActor struct EngineeringPatchSessionTests {
    private func fixture() throws -> (URL, URL, URL) {
        // A unique synthetic directory under the test process home avoids
        // Darwin's symlinked per-user temporary ancestors. Production root
        // and nofollow policies remain unchanged.
        #if os(macOS)
        let fixtureRoot = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        #else
        let fixtureRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        #endif
        let base = fixtureRoot
            .appendingPathComponent("main-patch-" + UUID().uuidString)
        let project = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let file = project.appendingPathComponent("Example.swift")
        try Data("let answer = 1\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        return (base, project, file)
    }
    private func open(_ project: URL) throws -> (EngineeringReadSession, EngineeringReadIndex, EngineeringReadPreview) {
        let session = EngineeringReadSession(), id = UUID()
        try session.openSelected(project, projectID: id, ownerConfirmed: true)
        let index = try #require(session.index)
        let entry = try #require(index.entries.first)
        try session.readSelected(scopeID: index.scopeID, projectID: id, entryID: entry.id, ownerConfirmed: true)
        return (session, index, try #require(session.preview))
    }
    private func prepare(_ session: EngineeringReadSession, _ index: EngineeringReadIndex, _ preview: EngineeringReadPreview,
                         replacement: String = "let answer = 2\n") throws -> EngineeringPatchPreview {
        try session.preparePatch(scopeID: index.scopeID, projectID: index.projectID, entryID: preview.entry.id,
            readRevision: preview.revision, replacement: replacement, ownerConfirmed: true)
    }
    private func verify(_ session: EngineeringReadSession, _ index: EngineeringReadIndex, _ preview: EngineeringReadPreview,
                        _ patch: EngineeringPatchPreview, replacement: String = "let answer = 2\n") throws -> EngineeringPatchVerification {
        try session.verifyPatch(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
            entryID: preview.entry.id, readRevision: preview.revision, replacement: replacement, ownerConfirmed: true)
    }

    @Test func previewAndExplicitVerificationNeverChangeBytesModeOrDirectory() throws {
        let (base, project, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let before = try Data(contentsOf: file)
        let (session, index, read) = try open(project)
        let patch = try prepare(session, index, read)
        #expect(patch.binding.readRevision == read.revision && patch.binding.scopeID == index.scopeID)
        #expect(patch.baseSHA256 == EngineeringPatchHash.sha256(before))
        #expect(session.verification == nil)
        #expect(throws: EngineeringPatchIssue.denied) {
            _ = try session.verifyPatch(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
                entryID: read.entry.id, readRevision: read.revision, replacement: "let answer = 2\n", ownerConfirmed: false)
        }
        let result = try verify(session, index, read, patch)
        #expect(result.previewID == patch.id && session.verification == result)
        #expect(try Data(contentsOf: file) == before)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o640)
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path) == ["Example.swift"])
        session.revoke()
        #expect(session.patch == nil && session.verification == nil && session.preview == nil)
    }

    @Test func wrongScopeProjectRevisionOrReplacementNeverRetainsOldConfirmation() throws {
        let (base, project, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let before = try Data(contentsOf: file)
        let (session, index, read) = try open(project)
        for (scope, projectID, revision) in [
            (UUID(), index.projectID, read.revision),
            (index.scopeID, UUID(), read.revision),
            (index.scopeID, index.projectID, UUID())
        ] {
            #expect(throws: EngineeringPatchIssue.stalePreview) {
                _ = try session.preparePatch(scopeID: scope, projectID: projectID, entryID: read.entry.id,
                    readRevision: revision, replacement: "let answer = 2\n", ownerConfirmed: true)
            }
        }
        #expect(throws: EngineeringPatchIssue.denied) {
            _ = try session.preparePatch(scopeID: index.scopeID, projectID: index.projectID, entryID: read.entry.id,
                readRevision: read.revision, replacement: "let answer = 2\n", ownerConfirmed: false)
        }
        let patch = try prepare(session, index, read)
        #expect(throws: EngineeringPatchIssue.changedReplacement) {
            _ = try verify(session, index, read, patch, replacement: "let answer = 3\n")
        }
        #expect(session.patch == nil && session.verification == nil)
        let next = try prepare(session, index, read, replacement: "// é")
        #expect(throws: EngineeringPatchIssue.changedReplacement) {
            _ = try verify(session, index, read, next, replacement: "// e\u{301}")
        }
        #expect(session.patch == nil)
        let last = try prepare(session, index, read)
        try session.refresh(projectID: index.projectID, ownerConfirmed: true)
        #expect(throws: EngineeringPatchIssue.stalePreview) { _ = try verify(session, index, read, last) }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func changedOrSymlinkedBaseIsRejectedBeforeAndAfterPreview() throws {
        let (base, project, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let (session, index, read) = try open(project)
        let patch = try prepare(session, index, read)
        let externalChange = Data("let answer = 3\n".utf8)
        try externalChange.write(to: file)
        #expect(throws: EngineeringPatchIssue.changedBase) { _ = try verify(session, index, read, patch) }
        #expect(session.patch == nil && session.preview == nil)
        #expect(try Data(contentsOf: file) == externalChange)
        try session.refresh(projectID: index.projectID, ownerConfirmed: true)
        let nextIndex = try #require(session.index), row = try #require(nextIndex.entries.first)
        try session.readSelected(scopeID: nextIndex.scopeID, projectID: nextIndex.projectID, entryID: row.id, ownerConfirmed: true)
        let nextRead = try #require(session.preview)
        let outside = base.appendingPathComponent("Outside.swift")
        let sentinel = Data("sentinel fixture".utf8)
        try sentinel.write(to: outside)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(throws: EngineeringPatchIssue.changedBase) { _ = try prepare(session, nextIndex, nextRead) }
        #expect(try Data(contentsOf: outside) == sentinel)
        #expect(session.patch == nil && session.preview == nil)
    }

    @Test func executableAndHardlinkedBaseRejectedAndSensitiveReplacementBlocked() throws {
        let (base, project, file) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o740], ofItemAtPath: file.path)
        let (session, index, read) = try open(project)
        #expect(throws: EngineeringPatchIssue.executable) { _ = try prepare(session, index, read) }
        #expect(session.patch == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        try session.refresh(projectID: index.projectID, ownerConfirmed: true)
        let fresh = try #require(session.index), entry = try #require(fresh.entries.first)
        try session.readSelected(scopeID: fresh.scopeID, projectID: fresh.projectID, entryID: entry.id, ownerConfirmed: true)
        let readAgain = try #require(session.preview)
        let syntheticSecret = "api_" + "key = " + "\"fictional-not-real-credential\""
        #expect(throws: EngineeringReadIssue.sensitiveText) {
            _ = try prepare(session, fresh, readAgain, replacement: syntheticSecret)
        }
        let linked = base.appendingPathComponent("linked.swift")
        try FileManager.default.linkItem(at: file, to: linked)
        #expect(throws: EngineeringPatchIssue.changedBase) { _ = try prepare(session, fresh, readAgain) }
        #expect(session.patch == nil)
        #expect(try Data(contentsOf: linked) == before)
        #expect(try Data(contentsOf: file) == before)
    }
}
