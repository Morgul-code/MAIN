import Foundation
import Testing
@testable import MainCore

@MainActor struct EngineeringCreateTests {
    @Test func exclusiveReviewedRootDocumentAndReplayDenied() throws {
        let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-create-")
        defer { try? FileManager.default.removeItem(at: base) }
        let session = EngineeringReadSession(), project = UUID(), profile = UUID()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        let scope = try #require(session.index?.scopeID)
        let name = "Notes.md", text = "# Синтетический отчёт\n"
        let url = folder.appendingPathComponent(name)
        let preview = try session.prepareCreate(scopeID: scope, projectID: project, profileID: profile,
            generation: 1, name: name, text: text, ownerConfirmed: true)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(preview.text == text && preview.byteCount == text.utf8.count)
        let receipt = try session.commitCreate(previewID: preview.id, scopeID: scope, projectID: project,
            profileID: profile, generation: 1, name: name, text: text, ownerConfirmed: true)
        #expect(receipt.sha256 == preview.sha256)
        #expect(try Data(contentsOf: url) == Data(text.utf8))
        #expect(!session.isOpen && session.createPreview == nil)
        #expect(throws: EngineeringCreateIssue.stale) {
            _ = try session.commitCreate(previewID: preview.id, scopeID: scope, projectID: project,
                profileID: profile, generation: 1, name: name, text: text, ownerConfirmed: true)
        }
    }
    @Test func deniesNamesSecretsAndStaleOrUnapprovedPreview() throws {
        for name in [".env", "folder/X.md", "../X.md", "X.sh", "X.sh.txt", "keys.txt", "X.swift", "X.txt "] {
            #expect(throws: EngineeringCreateIssue.invalidName) { _ = try EngineeringCreatePolicy.bytes(name: name, text: "example") }
        }
        for text in ["", "  ", "#!/bin/sh", "pass" + "word = synthetic", String(repeating: "x", count: 16_385)] {
            #expect(throws: EngineeringCreateIssue.invalidText) { _ = try EngineeringCreatePolicy.bytes(name: "Notes.txt", text: text) }
        }
        let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-create-")
        defer { try? FileManager.default.removeItem(at: base) }
        let session = EngineeringReadSession(), project = UUID(), profile = UUID()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        let scope = try #require(session.index?.scopeID)
        #expect(throws: EngineeringCreateIssue.denied) {
            _ = try session.prepareCreate(scopeID: scope, projectID: project, profileID: profile,
                generation: 1, name: "Notes.txt", text: "example", ownerConfirmed: false)
        }
        for mismatch in ["generation", "profile", "text", "permission", "refresh"] {
            let current = try #require(session.index?.scopeID)
            let draft = try session.prepareCreate(scopeID: current, projectID: project, profileID: profile,
                generation: 1, name: "Notes.txt", text: "example", ownerConfirmed: true)
            if mismatch == "refresh" { try session.refresh(projectID: project, ownerConfirmed: true) }
            #expect(throws: mismatch == "permission" ? EngineeringCreateIssue.denied : EngineeringCreateIssue.stale) {
                _ = try session.commitCreate(previewID: draft.id, scopeID: current, projectID: project,
                    profileID: mismatch == "profile" ? UUID() : profile, generation: mismatch == "generation" ? 2 : 1,
                    name: "Notes.txt", text: mismatch == "text" ? "changed" : "example", ownerConfirmed: mismatch != "permission")
            }
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Notes.txt").path))
        }
    }
    @Test func neverOverwritesExistingSymlinkHardlinkOrRacedName() throws {
        let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-create-")
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("Original.txt")
        try Data("untouched".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Link.txt"), withDestinationURL: file)
        try FileManager.default.linkItem(at: file, to: folder.appendingPathComponent("Hard.txt"))
        let session = EngineeringReadSession(), project = UUID(), profile = UUID()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        let scope = try #require(session.index?.scopeID)
        for name in ["Link.txt", "Hard.txt"] {
            #expect(throws: EngineeringCreateIssue.exists) {
                _ = try session.prepareCreate(scopeID: scope, projectID: project, profileID: profile,
                    generation: 1, name: name, text: "replace", ownerConfirmed: true)
            }
        }
        let draft = try session.prepareCreate(scopeID: scope, projectID: project, profileID: profile,
            generation: 1, name: "Race.txt", text: "new", ownerConfirmed: true)
        let raced = folder.appendingPathComponent("Race.txt")
        try Data("winner".utf8).write(to: raced)
        #expect(throws: EngineeringCreateIssue.exists) {
            _ = try session.commitCreate(previewID: draft.id, scopeID: scope, projectID: project,
                profileID: profile, generation: 1, name: "Race.txt", text: "new", ownerConfirmed: true)
        }
        #expect(try Data(contentsOf: raced) == Data("winner".utf8))
        #expect(try Data(contentsOf: file) == Data("untouched".utf8))
    }
    @Test func renamedRootOrUnrelatedDirectoryChangeFailsClosed() throws {
        let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-create-")
        defer { try? FileManager.default.removeItem(at: base) }
        let session = EngineeringReadSession(), project = UUID(), profile = UUID()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        let scope = try #require(session.index?.scopeID)
        let draft = try session.prepareCreate(scopeID: scope, projectID: project, profileID: profile,
            generation: 1, name: "Fresh.md", text: "new", ownerConfirmed: true)
        try Data("other".utf8).write(to: folder.appendingPathComponent("Other.txt"))
        #expect(throws: EngineeringCreateIssue.changed) {
            _ = try session.commitCreate(previewID: draft.id, scopeID: scope, projectID: project,
                profileID: profile, generation: 1, name: "Fresh.md", text: "new", ownerConfirmed: true)
        }
        let moved = base.appendingPathComponent("moved")
        let second = try session.prepareCreate(scopeID: scope, projectID: project, profileID: profile,
            generation: 1, name: "Fresh.md", text: "new", ownerConfirmed: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(throws: EngineeringCreateIssue.changed) {
            _ = try session.commitCreate(previewID: second.id, scopeID: scope, projectID: project,
                profileID: profile, generation: 1, name: "Fresh.md", text: "new", ownerConfirmed: true)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Fresh.md").path))
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent("Fresh.md").path))
    }
}
