import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct TodoistWorkspaceTests {
    @Test func localCopyDoesNotWriteToServerAndDeduplicates() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let task = TodoistTask(id: "synthetic-1", title: "Синтетический макет", due: nil, deadline: nil, recurring: false,
                               overdue: false, priority: 4, dueAt: nil, deadlineAt: nil)
        #expect(try ws.copyTodoistTasks([task]).saved == 1)
        #expect(try ws.copyTodoistTasks([task]).duplicates == 1)
        let record = try #require(ws.records.first)
        #expect(record.current?.sensitivity == .device && record.current?.source == "Todoist · synthetic-1")
        #expect(record.current?.priority == .high && record.current?.isTask == true)
        #expect(ws.queue.isEmpty && ws.cursor == 0)
        #expect(try lab.workspace(lab.server()).records.count == 1)
    }

    @Test func badRowRollsBackBeforePersisting() throws {
        let lab = Lab()
        defer { lab.clean() }
        let ws = try lab.workspace(lab.server())
        let good = TodoistTask(id: "synthetic-a", title: "Синтетическая задача", due: nil, deadline: nil,
                               recurring: false, overdue: false, priority: 1, dueAt: nil, deadlineAt: nil)
        let bad = TodoistTask(id: "synthetic-b", title: "Синтетический повтор", due: nil, deadline: nil,
                              recurring: true, overdue: false, priority: 1, dueAt: nil, deadlineAt: nil)
        #expect(throws: DomainError.invalid) { try ws.copyTodoistTasks([good, bad]) }
        #expect(ws.records.isEmpty)
    }
}
