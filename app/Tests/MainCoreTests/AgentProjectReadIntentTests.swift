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
    @Test func explicitImportedFilePagesStayBoundedAndExact() throws {
        var board = ProjectBoard()
        let id = try board.create(title: "Fixture Alpha", goal: "")
        let second = try board.create(title: "Fixture Beta", goal: "")
        let a = try #require(board.projects.first(where: { $0.id == id }))
        let b = try #require(board.projects.first(where: { $0.id == second }))
        let text = (1...14).map { "fixture line \($0)" }.joined(separator: "\n")
        try board.change(id, revision: a.revision, edit: .addFile(try ProjectTextCopy(name: "README.md", text: text)))
        try board.change(second, revision: b.revision, edit: .addFile(try ProjectTextCopy(name: "README.md", text: "Other project hidden content")))
        let selected = try #require(AgentProjectReadIntent.file("Прочитай файл «README.md» проекта «Fixture Alpha» страница 2"))
        #expect(selected.page == 2)
        let page = try #require(AgentProjectReadIntent.fileProjection(selected, projects: board.projects))
        #expect(page.count == 8)
        #expect(page.joined().contains("fixture line 7"))
        #expect(!page.joined().contains("L1.1:") && !page.joined().contains("Other project"))
        #expect(AgentProjectReadIntent.file("Прочитай файл «../README.md» проекта «Fixture Alpha»") == nil)
        #expect(AgentProjectReadIntent.file("Покажи файл «.env» проекта «Fixture Alpha»") == nil)
        let missing = try #require(AgentProjectReadIntent.file("Покажи файл «README.md» проекта «Fixture Alpha» страница 8"))
        #expect(AgentProjectReadIntent.fileProjection(missing, projects: board.projects) == nil)
    }

}
