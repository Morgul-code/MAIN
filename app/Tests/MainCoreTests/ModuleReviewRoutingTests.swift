import Testing
@testable import MainCore

struct ModuleReviewRoutingTests {
    @Test func explicitModuleCommandsNeverReachProvider() {
        #expect(Conversation.blocksRemote("/карьера"))
        #expect(Conversation.blocksRemote("/тренировки"))
    }
}
