import Foundation
import Testing
@testable import MainCore

@MainActor struct LocalActionTests {
    private let root = URL.temporaryDirectory.appendingPathComponent("main-tests-" + UUID().uuidString)

    @Test func schemaPolicyAndDeniedApproval() throws {
        let actions = LocalAction(directory: root)
        #expect(throws: LocalAction.Issue.invalid) {
            try actions.propose(.init(kind: "send", title: LocalAction.sample.title), permitted: true)
        }
        #expect(throws: LocalAction.Issue.denied) { try actions.propose(LocalAction.sample, permitted: false) }
        let denied = try actions.propose(LocalAction.sample, permitted: true)
        actions.deny()
        #expect(throws: LocalAction.Issue.denied) { try actions.confirm(denied, permitted: true) }
        let changedPolicy = try actions.propose(LocalAction.sample, permitted: true)
        #expect(throws: LocalAction.Issue.denied) { try actions.confirm(changedPolicy, permitted: false) }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func modifiedOrExpired() throws {
        let actions = LocalAction(directory: root)
        let token = try actions.propose(LocalAction.sample, permitted: true)
        let modified = LocalAction.Approval(id: token.id, payload: .init(kind: "create_test_task", title: "Подмена"),
                                            expires: token.expires)
        #expect(throws: LocalAction.Issue.denied) { try actions.confirm(modified, permitted: true) }
        let timed = try actions.propose(LocalAction.sample, permitted: true)
        #expect(throws: LocalAction.Issue.expired) {
            try actions.confirm(timed, permitted: true, now: timed.expires.addingTimeInterval(1))
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func oneTimeAndReopen() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let actions = LocalAction(directory: root)
        let token = try actions.propose(LocalAction.sample, permitted: true)
        #expect(try actions.confirm(token, permitted: true) == .created)
        #expect(throws: LocalAction.Issue.denied) { try actions.confirm(token, permitted: true) }
        let reopened = LocalAction(directory: root)
        #expect(try reopened.exists())
        let fresh = try reopened.propose(LocalAction.sample, permitted: true)
        #expect(try reopened.confirm(fresh, permitted: true) == .exists)
        let paths = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        #expect(paths.count == 1)
        let attrs = try FileManager.default.attributesOfItem(atPath: paths[0].path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
    }
}
