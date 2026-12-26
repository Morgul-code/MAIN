import Foundation
import Testing
@testable import MainApp
@testable import MainCore

@MainActor struct GmailSessionTests {
    @Test func cachedHeadersRemainLocalUntilStaleAndClearPreservesOnlyExplicitCredential() throws {
        let session = GmailSession()
        let config = try GmailDesktopConfig(clientID: "fixture-client.apps.googleusercontent.com",
                                            clientSecret: "synthetic-client-secret")
        let credential = GmailCredential(config: config, refreshToken: "fixture-refresh-token")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        session.credential = credential
        session.saved = true
        session.inbox = GmailInbox(messages: [], hasMore: false, fetched: now)
        let first = session.reader
        #expect(session.hasFreshInbox(now: now.addingTimeInterval(299)))
        #expect(!session.hasFreshInbox(now: now.addingTimeInterval(300)))
        #expect(!session.hasFreshInbox(now: now.addingTimeInterval(-1)))
        session.clearInbox()
        #expect(session.inbox == nil && session.credential == credential && session.saved)
        #expect(session.reader !== first)
        session.needsReauth = true
        session.clear()
        #expect(session.credential == nil && session.inbox == nil && !session.saved && !session.needsReauth)
    }
}
