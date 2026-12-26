import Foundation
import MainDomain
import Testing
@testable import MainCore

struct AgentProjectReadIntentTests {
    @Test func onlyOneExactOwnerQuotedProject() {
        #expect(AgentProjectReadIntent.title("Покажи проект «Fixture Alpha»") == "Fixture Alpha")
        #expect(AgentProjectReadIntent.title("Разбери проект \"Fixture Alpha\".") == "Fixture Alpha")
        #expect(AgentProjectReadIntent.title("Покажи проект Alpha") == nil)
        #expect(AgentProjectReadIntent.title("Покажи проект «Alpha» и «Beta»") == nil)
        #expect(AgentProjectReadIntent.title("Обсуждаем проект «Alpha»") == nil)
        #expect(AgentProjectReadIntent.title("Покажи проект « Alpha »") == nil)
    }

    @Test func projectionIsBoundedAndDoesNotIncludeFilesDecisionsOrOtherProjects() throws {
        var board = ProjectBoard()
        let id = try board.create(title: "Fixture Alpha", goal: "Hidden goal")
        _ = try board.create(title: "Fixture Beta", goal: "Beta confidential")
        for index in 1...8 {
            let item = try #require(board.projects.first(where: { $0.id == id }))
            try board.change(id, revision: item.revision, edit: .addStep("Fixture step \(index)"))
        }
        let item = try #require(board.projects.first(where: { $0.id == id }))
        try board.change(id, revision: item.revision, edit: .addDecision("ADR fixture", "Hidden decision"))
        let lines = try #require(AgentProjectReadIntent.projection(title: "fixture alpha", projects: board.projects))
        #expect(lines.count == 8)
        #expect(lines.joined().contains("Fixture step 1"))
        #expect(!lines.joined().contains("Hidden") && !lines.joined().contains("Fixture Beta"))
        #expect(AgentProjectReadIntent.projection(title: "Fixture", projects: board.projects) == nil)
        #expect(AgentProjectReadIntent.projection(title: "Fixture Alpha", projects: board.projects + board.projects) == nil)
    }
}
