import Foundation
import MainDomain
import Testing
@testable import MainCore

struct ProjectBoardTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func project(_ board: ProjectBoard, id: UUID) throws -> ProjectItem {
        try #require(board.projects.first { $0.id == id })
    }

    @Test func projectsKeepIndependentSectionsAndSurviveSerialization() throws {
        var board = ProjectBoard()
        let a = try board.create(title: "  Synthetic Alpha  ", goal: "Prototype", now: now)
        let b = try board.create(title: "Synthetic Beta", goal: "", now: now)
        let item = try project(board, id: a)
        try board.change(a, revision: item.revision, edit: .addStep("Write test"), now: now)
        let step = try #require(try project(board, id: a).steps.first)
        try board.change(a, revision: try project(board, id: a).revision, edit: .stepDone(step.id, true), now: now)
        try board.change(a, revision: try project(board, id: a).revision, edit: .addDecision("ADR-1", "Use local fixtures"), now: now)
        let file = try ProjectTextCopy(name: "README.md", text: "# Synthetic document", now: now)
        try board.change(a, revision: try project(board, id: a).revision, edit: .addFile(file), now: now)
        try board.change(a, revision: try project(board, id: a).revision, edit: .status(.paused), now: now)
        #expect(try project(board, id: a).title == "Synthetic Alpha")
        let encoded = try JSONEncoder().encode(board)
        let reopened = try JSONDecoder().decode(ProjectBoard.self, from: encoded)
        try reopened.validate()
        #expect(reopened == board)
        let alpha = try project(reopened, id: a)
        #expect(alpha.steps.first?.done == true && alpha.decisions.first?.title == "ADR-1" && alpha.files.first == file && alpha.status == .paused)
        let beta = try project(reopened, id: b)
        #expect(beta.steps.isEmpty && beta.decisions.isEmpty && beta.files.isEmpty && beta.status == .active)
    }

    @Test func staleRevisionAndInvalidChangesDoNotMutate() throws {
        var board = ProjectBoard()
        let a = try board.create(title: "Alpha", goal: "", now: now)
        let b = try board.create(title: "Beta", goal: "", now: now)
        let revision = try project(board, id: a).revision
        try board.change(a, revision: revision, edit: .addStep("Step"), now: now)
        let snapshot = board
        #expect(throws: DomainError.conflict) { try board.change(a, revision: revision, edit: .status(.completed), now: now) }
        #expect(throws: DomainError.conflict) { try board.remove(a, revision: revision) }
        #expect(throws: DomainError.duplicate) {
            try board.change(b, revision: try project(board, id: b).revision, edit: .details("alpha", ""), now: now)
        }
        #expect(throws: DomainError.invalid) {
            try board.change(a, revision: try project(board, id: a).revision, edit: .addDecision("", "Missing title"), now: now)
        }
        #expect(board == snapshot)
    }

    @Test func linksRequireExplicitAuthorizationAndNeverStoreRecordOrChatText() throws {
        var board = ProjectBoard()
        let id = try board.create(title: "Project", goal: "", now: now)
        let record = UUID(), chat = UUID(), foreign = UUID()
        #expect(throws: DomainError.forbidden) {
            try board.change(id, revision: 1, edit: .linkRecord(foreign), allowedRecords: [record], now: now)
        }
        try board.change(id, revision: 1, edit: .linkRecord(record), allowedRecords: [record], now: now)
        #expect(throws: DomainError.duplicate) {
            try board.change(id, revision: 2, edit: .linkRecord(record), allowedRecords: [record], now: now)
        }
        #expect(throws: DomainError.forbidden) {
            try board.change(id, revision: 2, edit: .linkChat(foreign), allowedChats: [chat], now: now)
        }
        try board.change(id, revision: 2, edit: .linkChat(chat), allowedChats: [chat], now: now)
        let item = try project(board, id: id)
        #expect(item.recordIDs == [record] && item.chatIDs == [chat])
        #expect(item.steps.isEmpty && item.files.isEmpty && item.decisions.isEmpty)
        let serialized = String(decoding: try JSONEncoder().encode(board), as: UTF8.self)
        #expect(serialized.contains(record.uuidString) && serialized.contains(chat.uuidString))
        #expect(!serialized.contains(foreign.uuidString))
        // Revoke visibility; no access is needed to unlink a stale reference.
        try board.change(id, revision: item.revision, edit: .unlinkRecord(record), now: now)
        #expect(try project(board, id: id).recordIDs.isEmpty)
        #expect(try project(board, id: id).chatIDs == [chat])
    }

    @Test func progressUsesLiveVisibleTaskStatusAndExcludesUnavailableLinks() throws {
        let f = Examples()
        var completed = Draft("Synthetic done", kind: .task); completed.done = true
        let rows = try f.snapshot([Draft("Synthetic pending", kind: .task), completed, Draft("Synthetic note")]).records
        var board = ProjectBoard()
        let id = try board.create(title: "Progress", goal: "", now: now)
        let missing = UUID()
        let allowed = Set(rows.map(\.id)).union([missing])
        for record in rows.map(\.id) + [missing] {
            try board.change(id, revision: try project(board, id: id).revision, edit: .linkRecord(record), allowedRecords: allowed, now: now)
        }
        try board.change(id, revision: try project(board, id: id).revision, edit: .addStep("Milestone"), now: now)
        let step = try #require(try project(board, id: id).steps.first)
        try board.change(id, revision: try project(board, id: id).revision, edit: .stepDone(step.id, true), now: now)
        let item = try project(board, id: id)
        let status = item.progress(visible: rows)
        #expect(status.done == 2 && status.total == 3 && status.unavailableLinks == 1)
        let revoked = item.progress(visible: [])
        #expect(revoked.done == 1 && revoked.total == 1 && revoked.unavailableLinks == 4)
    }

    @Test func fileCopiesRejectSecretsPathsBinaryOversizeAndDuplicateNames() throws {
        #expect(throws: DomainError.invalid) { try ProjectTextCopy(name: "../README.md", text: "draft", now: now) }
        #expect(throws: DomainError.invalid) { try ProjectTextCopy(name: "credentials.json", text: "draft", now: now) }
        #expect(throws: DomainError.invalid) { try ProjectTextCopy(name: "blob.zip", text: "draft", now: now) }
        #expect(throws: DomainError.invalid) { try ProjectTextCopy(name: "README.md", text: "bad\u{0}binary", now: now) }
        let secret = ["api", "key"].joined(separator: "_") + ": " + UUID().uuidString
        #expect(throws: DomainError.invalid) { try ProjectTextCopy(name: "README.md", text: secret, now: now) }
        #expect(throws: DomainError.invalid) { try ProjectTextCopy(name: "README.md", text: String(repeating: "x", count: 65_537), now: now) }
        let file = try ProjectTextCopy(name: "README.md", text: "# Fixture", now: now)
        var board = ProjectBoard()
        let id = try board.create(title: "Files", goal: "", now: now)
        try board.change(id, revision: 1, edit: .addFile(file), now: now)
        let duplicate = try ProjectTextCopy(name: "readme.md", text: "Different text", now: now)
        #expect(throws: DomainError.duplicate) { try board.change(id, revision: 2, edit: .addFile(duplicate), now: now) }
        #expect(try project(board, id: id).files == [file])
    }

    @Test func projectAndBoardSizeBudgetsAreAtomic() throws {
        var board = ProjectBoard()
        let first = try board.create(title: "Budget A", goal: "", now: now)
        let second = try board.create(title: "Budget B", goal: "", now: now)
        let payload = String(repeating: "x", count: ProjectTextCopy.maxBytes)
        for i in 0..<12 {
            let copy = try ProjectTextCopy(name: "file-\(i).txt", text: payload, now: now)
            try board.change(first, revision: try project(board, id: first).revision, edit: .addFile(copy), now: now)
        }
        let extra = try ProjectTextCopy(name: "extra.txt", text: payload, now: now)
        #expect(throws: DomainError.limit) {
            try board.change(first, revision: try project(board, id: first).revision, edit: .addFile(extra), now: now)
        }
        for i in 0..<3 {
            let copy = try ProjectTextCopy(name: "file-\(i).txt", text: payload, now: now)
            try board.change(second, revision: try project(board, id: second).revision, edit: .addFile(copy), now: now)
        }
        let unchanged = board
        #expect(throws: DomainError.limit) {
            try board.change(second, revision: try project(board, id: second).revision, edit: .addFile(extra), now: now)
        }
        #expect(board == unchanged)
    }
}
