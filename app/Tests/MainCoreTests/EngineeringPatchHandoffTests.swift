import Foundation
import Testing
@testable import MainCore

@MainActor struct EngineeringPatchHandoffTests {
    private func render(_ old: String, _ new: String, _ path: String = "Sample.swift") throws -> String {
        let binding = try EngineeringPatchBinding(scopeID: UUID(), projectID: UUID(), entryID: UUID(),
                                                   readRevision: UUID(), relativePath: path)
        let patch = try EngineeringPatchPolicy.prepare(binding: binding, base: Data(old.utf8), replacement: Data(new.utf8))
        return try EngineeringPatchPolicy.unifiedHandoff(patch)
    }

    @Test func exactUnifiedHandoffEmptyAndEOFAndCRLF() throws {
        #expect(try render("one\nold\n", "one\nnew\n") ==
            "--- a/Sample.swift\n+++ b/Sample.swift\n@@ -1,2 +1,2 @@\n one\n-old\n+new\n")
        #expect(try render("", "new") ==
            "--- a/Sample.swift\n+++ b/Sample.swift\n@@ -0,0 +1,1 @@\n+new\n\\ No newline at end of file\n")
        #expect(try render("old", "") ==
            "--- a/Sample.swift\n+++ b/Sample.swift\n@@ -1,1 +0,0 @@\n-old\n\\ No newline at end of file\n")
        #expect(try render("old\r\n", "new\r\n") ==
            "--- a/Sample.swift\n+++ b/Sample.swift\n@@ -1,1 +1,1 @@\n-old\r\n+new\r\n")
        // The existing relative-path policy rejects ambiguous names before
        // constructing the binding; handoff also retains the byte guard.
        #expect(throws: EngineeringReadIssue.unsafePath) {
            _ = try render("old\n", "new\n", "Space Name.swift")
        }
        let old = String(repeating: "old content\n", count: 512)
        let new = String(repeating: "new content replacement\n", count: 512)
        #expect(throws: EngineeringPatchIssue.tooComplex) { _ = try render(old, new) }
    }

    private func setup() throws -> (URL, URL, URL, EngineeringReadSession, EngineeringReadIndex, EngineeringReadPreview, EngineeringPatchPreview) {
        let (base, project) = try EngineeringInspectorFixture.make(prefix: "main-patch-handoff-")
        let file = project.appendingPathComponent("Sample.swift")
        try Data("let value = 1\n".utf8).write(to: file)
        let session = EngineeringReadSession(), projectID = UUID()
        try session.openSelected(project, projectID: projectID, ownerConfirmed: true)
        let index = try #require(session.index), row = try #require(index.entries.first)
        try session.readSelected(scopeID: index.scopeID, projectID: projectID, entryID: row.id, ownerConfirmed: true)
        let preview = try #require(session.preview)
        let patch = try session.preparePatch(scopeID: index.scopeID, projectID: projectID, entryID: row.id,
                                             readRevision: preview.revision, replacement: "let value = 2\n", ownerConfirmed: true)
        return (base, project, file, session, index, preview, patch)
    }

    @Test func onlyVerifiedHandoffCreatesExclusiveArtifactWithoutChangingSource() throws {
        let (base, project, file, session, index, preview, patch) = try setup()
        defer { try? FileManager.default.removeItem(at: base) }
        let owner = UUID()
        func prepare() throws -> EngineeringCreatePreview {
            try session.preparePatchHandoff(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
                entryID: preview.entry.id, readRevision: preview.revision, replacement: "let value = 2\n",
                profileID: owner, generation: 1, ownerConfirmed: true)
        }
        #expect(throws: EngineeringCreateIssue.denied) { _ = try prepare() }
        #expect(throws: EngineeringCreateIssue.invalidName) {
            _ = try EngineeringCreatePolicy.bytes(name: "manual.patch", text: "notes")
        }
        _ = try session.verifyPatch(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
            entryID: preview.entry.id, readRevision: preview.revision, replacement: "let value = 2\n", ownerConfirmed: true)
        let draft = try prepare()
        #expect(session.isPatchHandoffPrepared && session.patchHandoffMatchesReplacement("let value = 2\n"))
        #expect(!session.patchHandoffMatchesReplacement("let value = 3\n"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path) == ["Sample.swift"])
        let receipt = try session.commitCreate(previewID: draft.id, scopeID: draft.scopeID, projectID: draft.projectID,
            profileID: owner, generation: 1, name: draft.name, text: draft.text, ownerConfirmed: true)
        let output = project.appendingPathComponent(receipt.name)
        #expect(receipt.sha256 == EngineeringPatchHash.sha256(Data(draft.text.utf8)))
        #expect(try Data(contentsOf: output) == Data(draft.text.utf8))
        #expect(try Data(contentsOf: file) == Data("let value = 1\n".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? Int) == 0o600)
        #expect(session.createPreview == nil && !session.isOpen)
    }

    @Test func changedSourceAndRacedDestinationRejectBeforeCreation() throws {
        for race in [false, true] {
            let (base, project, file, session, index, preview, patch) = try setup()
            defer { try? FileManager.default.removeItem(at: base) }
            let owner = UUID()
            _ = try session.verifyPatch(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
                entryID: preview.entry.id, readRevision: preview.revision, replacement: "let value = 2\n", ownerConfirmed: true)
            let draft = try session.preparePatchHandoff(previewID: patch.id, scopeID: index.scopeID,
                projectID: index.projectID, entryID: preview.entry.id, readRevision: preview.revision,
                replacement: "let value = 2\n", profileID: owner, generation: 1, ownerConfirmed: true)
            let target = project.appendingPathComponent(draft.name)
            if race { try Data("existing".utf8).write(to: target) }
            else { try Data("let value = 4\n".utf8).write(to: file) }
            #expect(throws: (any Error).self) {
                _ = try session.commitCreate(previewID: draft.id, scopeID: draft.scopeID, projectID: draft.projectID,
                    profileID: owner, generation: 1, name: draft.name, text: draft.text, ownerConfirmed: true)
            }
            if race { #expect(try Data(contentsOf: target) == Data("existing".utf8)) }
            else { #expect(!FileManager.default.fileExists(atPath: target.path)) }
            #expect(session.createPreview == nil)
        }
    }

    @Test func textDraftInvalidationRevokesPreparedHandoff() throws {
        let (base, _, _, session, index, preview, patch) = try setup()
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try session.verifyPatch(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
            entryID: preview.entry.id, readRevision: preview.revision, replacement: "let value = 2\n", ownerConfirmed: true)
        _ = try session.preparePatchHandoff(previewID: patch.id, scopeID: index.scopeID, projectID: index.projectID,
            entryID: preview.entry.id, readRevision: preview.revision, replacement: "let value = 2\n",
            profileID: UUID(), generation: 1, ownerConfirmed: true)
        session.invalidatePatch()
        #expect(!session.isPatchHandoffPrepared && session.createPreview == nil)
    }
}
