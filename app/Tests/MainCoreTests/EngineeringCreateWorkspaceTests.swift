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
}
