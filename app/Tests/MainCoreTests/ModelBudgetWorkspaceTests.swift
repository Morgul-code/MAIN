import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor BudgetOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
}

private struct LegacyBudgetReplicaFixture: Codable {
    let personal: ModelBudgetPolicy
    let engineering: ModelBudgetPolicy
    let ledger: ModelBudgetLedger
    let unexpectedCost = false
}

private struct LegacyWorkspaceBudgetFixture: Codable {
    var format = 1
    let canonical: Snapshot
    let personal: Snapshot
    var pending: [PendingWrite] = []
    var localEvents: [Audit] = []
    var grants = Grants()
    var preferred = Mode.cloud.rawValue
    var autoConnect = false
    let modelBudgetState: LegacyBudgetReplicaFixture
}

@MainActor struct ModelBudgetWorkspaceTests {
    @Test func encryptedBudgetPolicyReservationAndSettlementSurviveRestart() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-budget-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = BudgetOfflineServer()
        let estimate = ModelUsageEstimate(inputBound: 7000, outputBound: 1500, price: .free)
        let cap = ModelBudgetCap(requests: 1, tokens: 100_000, costMicros: 0)
        let policy = ModelBudgetPolicy(cloudEnabled: true, limits: .init(daily: cap, monthly: cap))
        let workspace = try Workspace(directory: root, keys: keys, server: server)
        try workspace.setModelBudgetPolicy(policy, contour: .personal)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try workspace.reserveModelCall(estimate: estimate, module: .engineering, contour: .engineering)
        }
        let ticket = try workspace.reserveModelCall(estimate: estimate, module: .chat, contour: .personal)
        let reopened = try Workspace(directory: root, keys: keys, server: server)
        #expect(reopened.modelBudgetState.policy(.personal) == policy)
        let pending = reopened.modelBudgetState.ledger.totals(contour: .personal, at: Date())
        #expect(pending.pendingRequests == 1 && pending.chargedTokens == 8500)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try reopened.reserveModelCall(estimate: estimate, module: .chat, contour: .personal)
        }
        try reopened.finishModelCall(ticket: ticket,
            usage: .init(inputTokens: 10, outputTokens: 20, costMicros: 0), unexpectedBilling: false)
        let again = try Workspace(directory: root, keys: keys, server: server)
        #expect(again.modelBudgetState.ledger.totals(contour: .personal, at: Date()).chargedTokens == 30)
        #expect(throws: ModelBudgetError.alreadyFinished) {
            try again.finishModelCall(ticket: ticket, usage: .init(), unexpectedBilling: false)
        }
        try again.setModelBudgetPolicy(policy, contour: .engineering)
        let engineering = try again.reserveModelCall(estimate: estimate, module: .engineering, contour: .engineering)
        try again.finishModelCall(ticket: engineering, usage: .init(costMicros: 1), unexpectedBilling: true)
        let final = try Workspace(directory: root, keys: keys, server: server)
        #expect(final.modelBudgetState.unexpectedCost)
        #expect(final.modelBudgetState.ledger.totals(contour: .engineering, at: Date()).chargedMicros == 1)
        try final.setModelBudgetPolicy(.personal, contour: .personal)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try final.reserveModelCall(estimate: estimate, module: .chat, contour: .personal)
        }
        let sealed = try Data(contentsOf: root.appendingPathComponent("replica.sealed"))
        #expect(!String(decoding: sealed, as: UTF8.self).contains("modelBudgetState"))
    }
    @Test func oldSealedReplicaMigratesAndModulePoliciesSurviveNewSealedRestart() throws {
        let root = URL.temporaryDirectory.appendingPathComponent("main-module-budget-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = ProfileKeys(), server = BudgetOfflineServer()
        let estimate = ModelUsageEstimate(inputBound: 40, outputBound: 60, price: .free)
        let cap = ModelBudgetCap(requests: 2, tokens: 1000, costMicros: 0)
        let policy = ModelBudgetPolicy(cloudEnabled: true, limits: .init(daily: cap, monthly: cap))
        var legacyLedger = ModelBudgetLedger()
        let pending = try legacyLedger.reserve(estimate: estimate, module: .chat, contour: .personal, limits: policy.limits)
        let fixture = LegacyWorkspaceBudgetFixture(canonical: Snapshot(owner: keys.owner),
            personal: Snapshot(owner: keys.owner),
            modelBudgetState: .init(personal: policy, engineering: .engineering, ledger: legacyLedger))
        try ProtectedFiles.prepare(root)
        let file = root.appendingPathComponent("replica.sealed")
        let cipher = Cipher(keys.scoped("replica"), label: "v1")
        try ProtectedFiles.write(cipher.seal(fixture, context: keys.owner.uuidString), to: file)
        let migrated = try Workspace(directory: root, keys: keys, server: server)
        #expect(migrated.modelBudgetState.policy(.personal) == policy)
        #expect(migrated.modelBudgetState.moduleLimits(contour: .personal, module: .chat) == nil)
        #expect(migrated.modelBudgetState.ledger.totals(contour: .personal, at: Date()).pendingRequests == 1)
        let limit = ModelModuleBudgetLimits(daily: .init(requests: 1), monthly: .init(tokens: 100))
        try migrated.setModelModuleBudgetLimits(limit, contour: .personal, module: .chat, expected: nil)
        let reopened = try Workspace(directory: root, keys: keys, server: server)
        #expect(reopened.modelBudgetState.moduleLimits(contour: .personal, module: .chat) == limit)
        #expect(throws: ModelBudgetError.stalePolicy) {
            try reopened.setModelModuleBudgetLimits(nil, contour: .personal, module: .chat, expected: nil)
        }
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try reopened.reserveModelCall(estimate: estimate, module: .chat, contour: .personal)
        }
        try reopened.finishModelCall(ticket: pending, usage: .init(inputTokens: 10, outputTokens: 20), unexpectedBilling: false)
        _ = try reopened.reserveModelCall(estimate: estimate, module: .planning, contour: .personal)
        let final = try Workspace(directory: root, keys: keys, server: server)
        #expect(final.modelBudgetState.moduleLimits(contour: .personal, module: .chat) == limit)
        #expect(final.modelBudgetState.ledger.totals(contour: .personal, at: Date()).requests == 2)
        #expect(throws: ModelBudgetError.exhausted) {
            _ = try final.reserveModelCall(estimate: estimate, module: .career, contour: .personal)
        }
        var damaged = try Data(contentsOf: file)
        #expect(!String(decoding: damaged, as: UTF8.self).contains("modulePolicies"))
        damaged[damaged.startIndex] ^= 0x80
        try ProtectedFiles.write(damaged, to: file)
        #expect(throws: DomainError.damaged) { _ = try Workspace(directory: root, keys: keys, server: server) }
    }

}
