import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct LocalAutomationWorkspaceTests {
    @Test func encryptedRuleAndOneSlotPersistAcrossWorkspaceReopen() throws {
        let lab = Lab()
        defer { lab.clean() }
        let workspace = try lab.workspace(lab.server())
        let iso = ISO8601DateFormatter(), start = try #require(iso.date(from: "2026-12-26T03:00:00Z"))
        let wake = try #require(iso.date(from: "2026-12-26T09:00:00Z"))
        _ = try workspace.autoCreateSimpleTask("Добавь задачу проверить синтетический чертёж сегодня", confidential: false, now: start)
        #expect(workspace.automationRules.allSatisfy { !$0.settings.enabled })
        try workspace.configureAutomation(.dailyBrief, settings: .init(enabled: true, minute: 8 * 60), now: start)
        #expect(try workspace.runDueAutomations(confidential: true, now: wake) == 0)
        #expect(try workspace.runDueAutomations(confidential: false, now: wake) == 1)
        let report = try #require(workspace.automationRules.first { $0.kind == .dailyBrief }?.last)
        #expect(report.result.status == .completed)
        #expect(report.result.visibleText(grants: workspace.grants, confidential: false).contains("Открыто на сегодня: 1"))
        #expect(workspace.records.count == 1 && workspace.queue.isEmpty && workspace.cursor == 0)
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.automationRules.first { $0.kind == .dailyBrief }?.last == report)
        #expect(try reopened.runDueAutomations(confidential: false, now: wake) == 0)
        #expect(reopened.records.count == 1 && reopened.queue.isEmpty && reopened.cursor == 0)
        let bytes = try Data(contentsOf: lab.dir.appendingPathComponent("client/replica.sealed"))
        #expect(bytes.range(of: Data("Открыто на сегодня".utf8)) == nil)
        #expect(bytes.range(of: Data("dailyBrief".utf8)) == nil)
        let independent = try lab.workspace(lab.server(), client: "other")
        #expect(independent.automationRules.allSatisfy { !$0.settings.enabled && $0.last == nil })
    }

    @Test func grantsAreCheckedAtRunAndHistoricalReportIsHiddenAfterRevocation() throws {
        let lab = Lab()
        defer { lab.clean() }
        let workspace = try lab.workspace(lab.server())
        let start = Date(timeIntervalSince1970: 1_798_268_400)
        let wake = Schedule.day(start, plus: 1).addingTimeInterval(10*3600)
        try workspace.configureAutomation(.deadlines, settings: .init(enabled: true, minute: 9 * 60), now: start)
        // No connected data; this is unavailable, not a fictional empty list.
        #expect(try workspace.runDueAutomations(confidential: false, now: wake) == 1)
        #expect(workspace.automationRules.first { $0.kind == .deadlines }?.last?.result.status == .unavailable)
        var grants = workspace.grants; grants.tasks = false
        try workspace.allow(grants)
        #expect(try workspace.runDueAutomations(confidential: false, now: Schedule.day(wake, plus: 1).addingTimeInterval(10*3600)) == 1)
        #expect(workspace.automationRules.first { $0.kind == .deadlines }?.last?.result.status == .permissionDenied)
        #expect(workspace.records.isEmpty && workspace.queue.isEmpty)
    }
}
