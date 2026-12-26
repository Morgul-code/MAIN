import Foundation
import Observation
import MainCore

@Observable @MainActor final class AgentExistingReviewGate {
    private(set) var step: AgentLoopStep?
    private(set) var candidates: [AgentExistingAction.Candidate] = []
    @ObservationIgnored private var continuation: CheckedContinuation<AgentExistingAction.Selection?, Never>?

    func ask(_ step: AgentLoopStep, candidates: [AgentExistingAction.Candidate]) async -> AgentExistingAction.Selection? {
        guard continuation == nil, !Task.isCancelled,
              candidates.contains(where: { $0.status == .selectable }) else { return nil }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { result in
                guard !Task.isCancelled else { result.resume(returning: nil); return }
                self.step = step
                self.candidates = candidates
                continuation = result
            }
        }, onCancel: { Task { @MainActor [weak self] in self?.resolve(nil, expected: step.key) } })
    }

    func resolve(_ selection: AgentExistingAction.Selection?, expected: AgentLoopKey? = nil) {
        guard let continuation, expected == nil || step?.key == expected else { return }
        let chosen = selection.flatMap { value in candidates.contains(where: { $0.selection == value && $0.status == .selectable }) ? value : nil }
        self.continuation = nil
        step = nil; candidates = []
        continuation.resume(returning: chosen)
    }
}
