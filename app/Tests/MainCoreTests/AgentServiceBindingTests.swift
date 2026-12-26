import Foundation
import Testing
@testable import MainCore

struct AgentServiceBindingTests {
    @Test func gmailAndTodoistGrantsBindToTheActualCredentialAndProfile() throws {
        let config = try GmailDesktopConfig(clientID: "12345-fixture.apps.googleusercontent.com",
                                            clientSecret: UUID().uuidString)
        let first = GmailCredential(config: config, refreshToken: UUID().uuidString)
        let second = GmailCredential(config: config, refreshToken: UUID().uuidString)
        let one = try #require(AgentServiceBinding.gmail(first, profile: "fixture-A"))
        #expect(one.utf8.count == 64)
        #expect(one == AgentServiceBinding.gmail(first, profile: "fixture-A"))
        #expect(one != AgentServiceBinding.gmail(first, profile: "fixture-B"))
        #expect(one != AgentServiceBinding.gmail(second, profile: "fixture-A"))
        #expect(!one.contains(first.refreshToken))
        let token = UUID().uuidString
        let todoist = try #require(AgentServiceBinding.todoist(token, profile: "fixture-A"))
        #expect(todoist != AgentServiceBinding.todoist(UUID().uuidString, profile: "fixture-A"))
        #expect(todoist != AgentServiceBinding.todoist(token, profile: "fixture-B"))
    }

    @Test func calendarBindingIgnoresOrderButNeverAddsCalendarsOrProfiles() throws {
        let values = ["fixture-one", "fixture-two"]
        let first = try #require(AgentServiceBinding.calendar(values, profile: "fixture-A"))
        #expect(first == AgentServiceBinding.calendar(Array(values.reversed()), profile: "fixture-A"))
        #expect(first != AgentServiceBinding.calendar(["fixture-one"], profile: "fixture-A"))
        #expect(first != AgentServiceBinding.calendar(values, profile: "fixture-B"))
        #expect(AgentServiceBinding.calendar(["same", "same"], profile: "fixture-A") == nil)
        #expect(AgentServiceBinding.calendar([], profile: "fixture-A") == nil)
    }
}
