import Foundation
import Observation
import MainCore

/// A visible inline review, never a hidden model permission. It cannot
/// mint or carry a Workspace receipt. Cancel resolves exactly once.
@Observable @MainActor final class AgentChatReviewGate {
    private(set) var pending: AgentLoopStep?
    @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?

    func ask(_ step: AgentLoopStep) async -> Bool {
        guard continuation == nil, !Task.isCancelled else { return false }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { result in
                guard !Task.isCancelled else { result.resume(returning: false); return }
                continuation = result
                pending = step
            }
        }, onCancel: { Task { @MainActor [weak self] in self?.resolve(false, expected: step.key) } })
    }

    func resolve(_ approved: Bool, expected: AgentLoopKey? = nil) {
        guard let continuation, expected == nil || pending?.key == expected else { return }
        self.continuation = nil
        pending = nil
        continuation.resume(returning: approved)
    }
}
