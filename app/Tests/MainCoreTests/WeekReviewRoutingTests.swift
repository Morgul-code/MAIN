import Testing
@testable import MainCore

struct WeekReviewRoutingTests {
    @Test func weeklyLocalRequestsCannotEnterDirectRemoteDialogue() {
        for query in ["/неделя", "итоги недели", "сводка недели", "Покажи сводку недели?"] {
            #expect(Conversation.blocksRemote(query))
        }
    }
}
