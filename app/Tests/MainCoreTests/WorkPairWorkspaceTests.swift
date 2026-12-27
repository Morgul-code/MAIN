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

    @Test func routerArchiveProofAndEncryptedDraftSurviveWorkspaceRestartOnlyForExactLaneAndKey() throws {
        let lab = Lab(), another = Lab()
        defer { lab.clean(); another.clean() }
        let one = try lab.workspace(lab.server()), reopened = try lab.workspace(lab.server())
        let other = try another.workspace(another.server()), key = "fixture-router-credential"
        let a = try one.workPairOpenRouterAuthorization(key, lane: "A", confidential: false)
        let b = try one.workPairOpenRouterAuthorization(key, lane: "B", confidential: false)
        #expect(a.proof.count == 32 && a.proof != Data(key.utf8) && a.proof != b.proof)
        #expect(a.proof == (try reopened.workPairOpenRouterAuthorization(key, lane: "A", confidential: false).proof))
        #expect(a.proof != (try other.workPairOpenRouterAuthorization(key, lane: "A", confidential: false).proof))
        #expect(a.proof != (try one.workPairOpenRouterAuthorization("different-fixture-key", lane: "A", confidential: false).proof))
        #expect(a.proof != (try one.workPairGeminiAuthorization(key, confidential: false).proof))
        #expect(throws: DomainError.forbidden) { try one.workPairOpenRouterAuthorization(key, lane: "C", confidential: false) }
        #expect(throws: DomainError.forbidden) { try one.workPairOpenRouterAuthorization(key, lane: "A", confidential: true) }

        let pair = DualChatPair()
        try pair.bindProfile(one.navigationIdentity, archive: nil)
        #expect(pair.left.choose(.openRouter))
        try pair.configureOpenRouter(a, lane: pair.left)
        pair.left.dialogue.draft = "Synthetic private left draft"
        let item = try pair.checkpoint(profile: one.navigationIdentity)
        #expect(throws: DomainError.forbidden) {
            try one.saveWorkPair(item.archive, profile: one.navigationIdentity, confidential: false)
        }
        try one.setWorkPairPersistence(true, confidential: false)
        try one.saveWorkPair(item.archive, profile: one.navigationIdentity, confidential: false)
        let sealed = try Data(contentsOf: lab.dir.appendingPathComponent("client/replica.sealed"))
        #expect(sealed.range(of: Data("Synthetic private left draft".utf8)) == nil && sealed.range(of: Data(key.utf8)) == nil)
        let second = try lab.workspace(lab.server())
        let restored = DualChatPair()
        try restored.bindProfile(second.navigationIdentity, archive: second.savedWorkPair(confidential: false))
        #expect(restored.left.hasDeferredRouterHistory && !restored.left.dialogue.hasDraft)
        #expect(throws: Failure.identity) { try restored.configureOpenRouter(a, lane: restored.left) }
        let authorization = try second.workPairOpenRouterAuthorization(key, lane: "A", confidential: false)
        try restored.configureOpenRouter(authorization, lane: restored.left)
        #expect(restored.left.dialogue.draft == "Synthetic private left draft")
        #expect(!restored.left.canDispatch && restored.right.dialogue.draft.isEmpty)
        try second.setWorkPairPersistence(false, confidential: false)
        let disabled = try lab.workspace(lab.server())
        #expect(!disabled.workPairPersistenceEnabled && disabled.savedWorkPair(confidential: false) == nil)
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
