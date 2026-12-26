import Foundation
import MainDomain
import Testing
@testable import MainCore

private actor BudgetOfflineServer: ServerConnection {
    func configure(_ grants: Grants) {}
    func disconnect() {}
    func call(_ route: Request.Route) async throws -> Response { throw DomainError.unavailable }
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
}
