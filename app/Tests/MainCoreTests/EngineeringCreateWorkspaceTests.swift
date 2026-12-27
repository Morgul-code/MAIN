import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor CreateOfflineServer: ServerConnection {
    nonisolated var networked: Bool { false }
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct EngineeringCreateWorkspaceTests {
    @Test func crossInstanceProjectDeletionDeniesBeforeCreatingFile() throws {
        let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-create-")
        defer { try? FileManager.default.removeItem(at: base) }
        let profileDir = base.appendingPathComponent("profile-data")
        let keys = ProfileKeys(), server = CreateOfflineServer()
        let space = try Workspace(directory: profileDir, keys: keys, server: server)
        let project = try space.createProject(title: "Synthetic project", goal: "Review documentation", confidential: false)
        let item = try #require(space.projects(confidential: false).first)
        let session = EngineeringReadSession()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        let scope = try #require(session.index?.scopeID)
        let epoch = space.dialogueObservationEpoch
        let draft = try session.prepareCreate(scopeID: scope, projectID: project, profileID: space.navigationIdentity,
            generation: space.generation, name: "Notes.md", text: "Synthetic notes", ownerConfirmed: true)
        let other = try Workspace(directory: profileDir, keys: keys, server: server)
        try other.removeProject(project, revision: item.revision, confidential: false)
        #expect(throws: EngineeringCreateIssue.stale) {
            _ = try space.commitEngineeringCreate(session: session, preview: draft, expectedEpoch: epoch,
                expectedProjectRevision: item.revision, name: draft.name, text: draft.text,
                confidential: false, ownerConfirmed: true)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("Notes.md").path))
        #expect(session.createPreview == nil)
    }

    @Test func currentProfileCreatesThroughWorkspaceWithoutPersistingTextOrChangingProject() throws {
        let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-create-")
        defer { try? FileManager.default.removeItem(at: base) }
        let profileDir = base.appendingPathComponent("profile-data")
        let space = try Workspace(directory: profileDir, keys: ProfileKeys(), server: CreateOfflineServer())
        let project = try space.createProject(title: "Synthetic project", goal: "Review documentation", confidential: false)
        let item = try #require(space.projects(confidential: false).first)
        let session = EngineeringReadSession()
        try session.openSelected(folder, projectID: project, ownerConfirmed: true)
        let scope = try #require(session.index?.scopeID)
        let sealed = profileDir.appendingPathComponent("replica.sealed")
        let oldBytes = try Data(contentsOf: sealed)
        let epoch = space.dialogueObservationEpoch
        let draft = try session.prepareCreate(scopeID: scope, projectID: project, profileID: space.navigationIdentity,
            generation: space.generation, name: "Notes.md", text: "Synthetic notes", ownerConfirmed: true)
        let receipt = try space.commitEngineeringCreate(session: session, preview: draft, expectedEpoch: epoch,
            expectedProjectRevision: item.revision, name: draft.name, text: draft.text,
            confidential: false, ownerConfirmed: true)
        #expect(receipt.sha256 == draft.sha256)
        #expect(try Data(contentsOf: sealed) == oldBytes)
        #expect(space.projects(confidential: false).first == item)
        #expect(try Data(contentsOf: folder.appendingPathComponent("Notes.md")) == Data(draft.text.utf8))
    }
    @Test func reviewedPatchHandoffUsesExactWorkspaceGateAndLeavesOriginalUnchanged() throws {
        for deleted in [false, true] {
            let (base, folder) = try EngineeringInspectorFixture.make(prefix: "main-patch-workspace-")
            defer { try? FileManager.default.removeItem(at: base) }
            let profileDir = base.appendingPathComponent("profile-data")
            let keys = ProfileKeys(), server = CreateOfflineServer()
            let space = try Workspace(directory: profileDir, keys: keys, server: server)
            let project = try space.createProject(title: "Synthetic project", goal: "Review sample", confidential: false)
            let item = try #require(space.projects(confidential: false).first)
            let source = folder.appendingPathComponent("Sample.swift")
            let original = Data("let value = 1\n".utf8), replacement = "let value = 2\n"
            try original.write(to: source)
            let session = EngineeringReadSession()
            try session.openSelected(folder, projectID: project, ownerConfirmed: true)
            let index = try #require(session.index), row = try #require(index.entries.first)
            try session.readSelected(scopeID: index.scopeID, projectID: project, entryID: row.id, ownerConfirmed: true)
            let read = try #require(session.preview)
            let patch = try session.preparePatch(scopeID: index.scopeID, projectID: project, entryID: row.id,
                readRevision: read.revision, replacement: replacement, ownerConfirmed: true)
            _ = try session.verifyPatch(previewID: patch.id, scopeID: index.scopeID, projectID: project,
                entryID: row.id, readRevision: read.revision, replacement: replacement, ownerConfirmed: true)
            let draft = try session.preparePatchHandoff(previewID: patch.id, scopeID: index.scopeID, projectID: project,
                entryID: row.id, readRevision: read.revision, replacement: replacement, profileID: space.navigationIdentity,
                generation: space.generation, ownerConfirmed: true)
            let epoch = space.dialogueObservationEpoch
            let target = folder.appendingPathComponent(draft.name)
            let sealed = profileDir.appendingPathComponent("replica.sealed")
            let oldReplica = try Data(contentsOf: sealed)
            if deleted {
                let other = try Workspace(directory: profileDir, keys: keys, server: server)
                try other.removeProject(project, revision: item.revision, confidential: false)
                #expect(throws: EngineeringCreateIssue.stale) {
                    _ = try space.commitEngineeringCreate(session: session, preview: draft, expectedEpoch: epoch,
                        expectedProjectRevision: item.revision, name: draft.name, text: draft.text,
                        confidential: false, ownerConfirmed: true)
                }
                #expect(!FileManager.default.fileExists(atPath: target.path))
            } else {
                let result = try space.commitEngineeringCreate(session: session, preview: draft, expectedEpoch: epoch,
                    expectedProjectRevision: item.revision, name: draft.name, text: draft.text,
                    confidential: false, ownerConfirmed: true)
                #expect(result.sha256 == draft.sha256)
                #expect(try Data(contentsOf: target) == Data(draft.text.utf8))
                #expect(try Data(contentsOf: sealed) == oldReplica)
                #expect(space.projects(confidential: false).first == item)
            }
            #expect(try Data(contentsOf: source) == original)
            #expect(session.createPreview == nil)
        }
    }
}
