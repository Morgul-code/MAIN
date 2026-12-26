import Foundation
import MainDomain
@testable import MainCore
@testable import MainApp
import Testing

private actor ThoughtInboxOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

@MainActor struct ThoughtInboxReviewTests {
    @Test func captureThenCancelDoesNotCreateRecordAndReviewCommitsLocally() async throws {
        let main = Client()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-thought-inbox-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: ThoughtInboxOfflineServer())
        main.workspace = space
        main.chat.reset(to: main.local)
        let request = try #require(ThoughtCaptureCommand.request("/мысль Синтетическая идея для макета"))
        var form = ThoughtInboxForm(request)
        form.choose(.note)
        let note = try form.makeDraft(grants: space.grants)
        #expect(space.records.isEmpty && space.approval == nil && main.chat.exchanges.isEmpty)
        try main.presentThoughtReview(note, workspace: space)
        #expect(space.approval?.operation.data == note && space.records.isEmpty && main.libraryOpen && main.panel.editing)
        #expect(main.pendingPrompt == nil && main.panel.section == .memories && main.chat.exchanges.isEmpty)
        main.cancelProposal()
        #expect(space.records.isEmpty && space.approval == nil && main.chat.exchanges.isEmpty)
        main.panel.select(nil)
        try main.presentThoughtReview(note, workspace: space)
        let approval = try #require(space.approval)
        await main.commit(approval)
        let record = try #require(space.records.first)
        #expect(record.current == note && space.receipt?.delivery == .device && space.queue.isEmpty)
        #expect(main.chat.exchanges.isEmpty && space.approval == nil)
    }

    @Test func eventReviewAndPermissionRevocationUseExistingWorkspacePolicy() throws {
        let main = Client()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("main-thought-event-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = try Workspace(directory: root, keys: ProfileKeys(), server: ThoughtInboxOfflineServer())
        main.workspace = space
        main.chat.reset(to: main.local)
        var form = ThoughtInboxForm(.init(text: "Синтетическая встреча завтра в 15:00"))
        form.choose(.event); form.duration = "45"
        let event = try form.makeDraft(grants: space.grants)
        var grants = space.grants; grants.tasks = false
        try space.allow(grants)
        #expect(throws: ThoughtInboxIssue.grants) { try main.presentThoughtReview(event, workspace: space) }
        #expect(space.records.isEmpty && space.approval == nil)
        grants.tasks = true; try space.allow(grants)
        try main.presentThoughtReview(event, workspace: space)
        #expect(space.approval?.operation.data?.booking?.fixed == true && space.records.isEmpty)
        #expect(main.panel.section == .tasks && main.chat.exchanges.isEmpty)
        main.cancelProposal()
        #expect(space.records.isEmpty && space.approval == nil)
    }
}
