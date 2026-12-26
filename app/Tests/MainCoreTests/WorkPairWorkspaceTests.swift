import Foundation
import MainDomain
import Testing
@testable import MainCore

@MainActor struct WorkPairWorkspaceTests {
    @Test func explicitOptInEncryptedStoreReopenAndDisableAreBoundToThisProfile() throws {
        let lab = Lab()
        defer { lab.clean() }
        let space = try lab.workspace(lab.server())
        let pair = DualChatPair()
        try pair.bindProfile(space.navigationIdentity, archive: nil)
        pair.left.dialogue.draft = "Синтетический локальный черновик"
        #expect(pair.right.choose(.compact))
        pair.right.dialogue.draft = "Синтетический отдельный черновик"
        let checkpoint = try pair.checkpoint(profile: space.navigationIdentity)
        #expect(!space.workPairPersistenceEnabled && space.savedWorkPair(confidential: false) == nil)
        #expect(throws: DomainError.forbidden) {
            try space.saveWorkPair(checkpoint.archive, profile: space.navigationIdentity, confidential: false)
        }
        try space.setWorkPairPersistence(true, confidential: false)
        #expect(throws: DomainError.forbidden) {
            try space.saveWorkPair(checkpoint.archive, profile: UUID(), confidential: false)
        }
        #expect(throws: DomainError.forbidden) {
            try space.saveWorkPair(checkpoint.archive, profile: space.navigationIdentity, confidential: true)
        }
        try space.saveWorkPair(checkpoint.archive, profile: space.navigationIdentity, confidential: false)
        #expect(space.savedWorkPair(confidential: true) == nil)
        let sealed = try Data(contentsOf: lab.dir.appendingPathComponent("client/replica.sealed"))
        #expect(sealed.range(of: Data("Синтетический локальный черновик".utf8)) == nil)
        #expect(space.records.isEmpty && space.queue.isEmpty)
        let reopened = try lab.workspace(lab.server())
        #expect(reopened.workPairPersistenceEnabled)
        let restored = DualChatPair()
        try restored.bindProfile(reopened.navigationIdentity, archive: reopened.savedWorkPair(confidential: false))
        #expect(restored.left.dialogue.draft == pair.left.dialogue.draft)
        #expect(restored.right.dialogue.draft == pair.right.dialogue.draft)
        #expect(!restored.left.dialogue.provider.capabilities.ready && !restored.right.dialogue.provider.capabilities.ready)
        try reopened.setWorkPairPersistence(false, confidential: false)
        let disabled = try lab.workspace(lab.server())
        #expect(!disabled.workPairPersistenceEnabled && disabled.savedWorkPair(confidential: false) == nil)
        #expect(restored.left.dialogue.hasDraft)
    }

    @Test func credentialProofIsStableOnlyInsideSameEncryptedProfile() throws {
        let lab = Lab(), another = Lab()
        defer { lab.clean(); another.clean() }
        let one = try lab.workspace(lab.server()), reopened = try lab.workspace(lab.server())
        let other = try another.workspace(another.server()), key = "fixture-credential"
        let first = try one.workPairGeminiAuthorization(key, confidential: false).proof
        #expect(first.count == 32 && first != Data(key.utf8))
        #expect(first == (try reopened.workPairGeminiAuthorization(key, confidential: false).proof))
        #expect(first != (try other.workPairGeminiAuthorization(key, confidential: false).proof))
        #expect(first != (try one.workPairGeminiAuthorization("another-fixture-key", confidential: false).proof))
        #expect(throws: DomainError.forbidden) { try one.workPairGeminiAuthorization(key, confidential: true) }
    }
}
