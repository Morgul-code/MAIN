import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct ProjectWorkspaceTests {
    @Test func sealedProjectBoardPersistsOnlyOnApparentExplicitChangeAndKeepsOriginals() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let chat = Dialogue(LocalProvider())
        let projectID = try ws.createProject(title: "Synthetic private project", goal: "Fixture objective", confidential: false)
        let first = try #require(ws.projects(confidential: false).first)
        #expect(first.id == projectID && ws.projects(confidential: true).isEmpty)
        try ws.editProject(first.id, revision: first.revision, edit: .linkChat(chat.conversationID), chat: chat, confidential: false)
        let memory = try MemoryImport.curated("Я учусь на инженерном факультете")
        _ = try ws.importMemory(memory.candidates, confidential: false)
        let record = try #require(ws.records.first)
        let next = try #require(ws.projects(confidential: false).first)
        try ws.editProject(next.id, revision: next.revision, edit: .linkRecord(record.id), chat: chat, confidential: false)
        let third = try #require(ws.projects(confidential: false).first)
        let file = try ProjectTextCopy(name: "README.md", text: "Synthetic private project file")
        try ws.editProject(third.id, revision: third.revision, edit: .addFile(file), chat: chat, confidential: false)
        #expect(ws.records.count == 1 && ws.queue.isEmpty && ws.cursor == 0)
        let path = lab.dir.appendingPathComponent("client/replica.sealed")
        let bytes = try Data(contentsOf: path)
        #expect(bytes.range(of: Data("Synthetic private project file".utf8)) == nil)
        #expect(bytes.range(of: Data("Synthetic private project".utf8)) == nil)
        let reopened = try lab.workspace(lab.server())
        let restored = try #require(reopened.projects(confidential: false).first)
        #expect(restored.chatIDs == [chat.conversationID] && restored.recordIDs == [record.id] && restored.files == [file])
        #expect(try lab.workspace(lab.server(), client: "other-profile").projects(confidential: false).isEmpty)
        try reopened.removeProject(restored.id, revision: restored.revision, confidential: false)
        #expect(reopened.projects(confidential: false).isEmpty)
        #expect(reopened.records == ws.records)
        #expect(reopened.queue.isEmpty && reopened.cursor == 0)
    }

    @Test func rejectsUnrelatedLinksPrivateWritesAndRevocation() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let chat = Dialogue(LocalProvider())
        #expect(throws: DomainError.forbidden) {
            try ws.createProject(title: "Private", goal: "", confidential: true)
        }
        let id = try ws.createProject(title: "Project", goal: "", confidential: false)
        #expect(throws: DomainError.forbidden) {
            try ws.editProject(id, revision: 1, edit: .linkChat(UUID()), chat: chat, confidential: false)
        }
        #expect(throws: DomainError.forbidden) {
            try ws.editProject(id, revision: 1, edit: .linkRecord(UUID()), chat: chat, confidential: false)
        }
        #expect(throws: DomainError.forbidden) {
            try ws.editProject(id, revision: 1, edit: .addStep("Private"), chat: chat, confidential: true)
        }
        let memory = try MemoryImport.curated("Я учусь на инженерном факультете")
        _ = try ws.importMemory(memory.candidates, confidential: false)
        let row = try #require(ws.records.first)
        var grants = ws.grants; grants.memory = false
        try ws.allow(grants)
        #expect(throws: DomainError.forbidden) {
            try ws.editProject(id, revision: 1, edit: .linkRecord(row.id), chat: chat, confidential: false)
        }
        #expect(ws.projects(confidential: false).first?.revision == 1)
    }

    @Test func selectedFileReadingNeverFollowsSymlinkAndBoundsBytes() throws {
        let lab = Lab()
        defer { lab.clean() }
        try FileManager.default.createDirectory(at: lab.dir, withIntermediateDirectories: true)
        let text = lab.dir.appendingPathComponent("fixture.md")
        try Data("Synthetic text".utf8).write(to: text)
        let copy = try ProjectTextCopy.readSelected(text)
        #expect(copy.name == "fixture.md" && copy.text == "Synthetic text")
        let alias = lab.dir.appendingPathComponent("alias.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: text)
        #expect(throws: DomainError.storage) { try ProjectTextCopy.readSelected(alias) }
        let huge = lab.dir.appendingPathComponent("huge.md")
        try Data(repeating: 65, count: ProjectTextCopy.maxBytes + 1).write(to: huge)
        #expect(throws: DomainError.limit) { try ProjectTextCopy.readSelected(huge) }
    }
}
