import Foundation
import Observation

/// Independent, transient workspaces. Each lane/model combination owns a
/// separate provider (including cloud consent) and Dialogue. It never consults
/// Workspace, SavedDialogue, memory, or the primary Client's provider.
package enum DualChatModel: String, CaseIterable, Identifiable, Sendable {
    case compact = "Qwen3 1.7B"
    case balanced = "Qwen3.5 4B"
    case large = "Qwen3.5 9B"
    case geminiLite = "Gemini 3.5 Flash-Lite"
    case geminiFlash = "Gemini 3.8 Flash"

    package var id: String { rawValue }
    package var isCloud: Bool { self == .geminiLite || self == .geminiFlash }

    @MainActor fileprivate func makeProvider() -> any AIProvider {
        switch self {
        case .compact, .balanced, .large:
            let local = LocalProvider()
            local.choose(self == .compact ? .compact : self == .balanced ? .balanced : .large)
            return local
        case .geminiLite, .geminiFlash:
            let gemini = GeminiChatProvider()
            gemini.choose(self == .geminiLite ? .lite : .flash)
            return gemini
        }
    }
}

@Observable @MainActor package final class DualChatLane {
    package let label: String
    package private(set) var selected: DualChatModel
    @ObservationIgnored private let factory: @MainActor (DualChatModel) -> any AIProvider
    // Observation listens to selected and the selected Dialogue itself. A model
    // switch is non-destructive; old sessions remain only in this lane.
    @ObservationIgnored private var dialogues: [DualChatModel: Dialogue] = [:]
    package private(set) var checking = false

    init(label: String, selected: DualChatModel, factory: @escaping @MainActor (DualChatModel) -> any AIProvider) {
        self.label = label
        self.selected = selected
        self.factory = factory
        dialogues[selected] = Dialogue(factory(selected))
    }

    package var dialogue: Dialogue { dialogues[selected]! }
    package var local: LocalProvider? { dialogue.provider as? LocalProvider }
    package var gemini: GeminiChatProvider? { dialogue.provider as? GeminiChatProvider }
    package var occupied: Bool {
        dialogues.values.contains { $0.hasDraft || !$0.exchanges.isEmpty }
    }
    package var busy: Bool { dialogue.streaming || checking }

    /// Does not reset any conversation or transfer input. An in-flight lane
    /// stays put until its own request has completed or been stopped.
    @discardableResult package func choose(_ model: DualChatModel) -> Bool {
        guard !busy else { return false }
        if dialogues[model] == nil { dialogues[model] = Dialogue(factory(model)) }
        selected = model
        return true
    }

    /// The caller can launch the already pinned shared loopback service, but
    /// cannot change this lane's selected provider or auto-download models.
    package func checkLocal(using start: @MainActor () async throws -> Void) async throws {
        guard let local, !busy else { throw Failure.denied }
        checking = true
        defer { checking = false }
        if (try? await local.check()) != nil { return }
        try Task.checkCancellation()
        // A catalog with other pinned models shows that the service already
        // responds. Never start a second server merely because this model is absent.
        if local.catalogReachable { throw Failure.localMissing }
        try await start()
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(180))
            if (try? await local.check()) != nil { return }
            if local.catalogReachable { throw Failure.localMissing }
        }
        throw Failure.localMissing
    }

    /// A new credential may authorize an empty session only. Changing a key
    /// never silently relabels or replays an existing conversation.
    package func configureGemini(_ key: String) throws {
        guard let gemini, !busy, !gemini.hasKey, dialogue.exchanges.isEmpty
        else { throw Failure.denied }
        try gemini.configure(key: key)
    }

    package func allowFree(_ value: Bool) {
        guard !busy else { return }
        gemini?.allowFree(value)
    }

    /// Called only on an explicit Send. No Workspace, memory snapshot,
    /// structured actions, voice auto-submit or retry path.
    @discardableResult package func send() throws -> Task<Void, Never>? {
        let chat = dialogue
        guard !busy, chat.attachments.isEmpty else { throw Failure.denied }
        let question = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4000).contains(question.count) else { throw Failure.input }
        if Conversation.blocksRemote(question) || Dialogue.statusQuery(question) ||
            PersonalContext.explicitRecall(question) || PersonalContext.exactQuery(question) != nil ||
            PersonalContext.candidateQuery(question) != nil {
            chat.localReply(question, "Рабочая пара — отдельная беседа без доступа к памяти, задачам и операциям MAIN. Это действие не выполнено.")
            return nil
        }
        let cap = chat.provider.capabilities
        guard cap.ready else { throw cap.problem ?? Failure.denied }
        if gemini != nil {
            guard !Attachment.suspect(question) else { throw Failure.denied }
            let prepared = try chat.prepareGemini()
            try chat.approveGemini(prepared)
        }
        return chat.send(personal: .empty)
    }

    package func stop() { dialogue.stop() }

    fileprivate func stopAll() { dialogues.values.forEach { $0.stop() } }

    /// Clear the selected conversation only when the owner explicitly asks;
    /// other models in the lane remain untouched.
    package func resetSelected() {
        guard !busy else { return }
        dialogue.reset()
    }
}

@Observable @MainActor package final class DualChatPair {
    package let left: DualChatLane
    package let right: DualChatLane

    package convenience init() { self.init(factory: { $0.makeProvider() }) }

    init(factory: @escaping @MainActor (DualChatModel) -> any AIProvider) {
        left = DualChatLane(label: "A", selected: .compact, factory: factory)
        right = DualChatLane(label: "B", selected: .geminiLite, factory: factory)
    }

    package var occupied: Bool { left.occupied || right.occupied }

    package enum TransferIssue: Error, LocalizedError, Equatable, Sendable {
        case unsupported, busy, tooLong, privateData
        package var errorDescription: String? {
            switch self {
            case .unsupported: "Передать можно только готовый обычный ответ модели."
            case .busy: "Дождитесь окончания ответа в соседней панели или остановите его."
            case .tooLong: "Текст вместе с черновиком превышает 4 000 символов. Скопируйте нужный фрагмент вручную."
            case .privateData: "В ответе обнаружен путь или возможный секрет. Перед переносом в Gemini удалите его вручную."
            }
        }
    }

    /// Only a specified ordinary response from the currently displayed lane
    /// may be copied, and only into the other lane's current DRAFT. The
    /// receiving lane owns its own Send button and cloud consent. Nothing here
    /// calls a provider, saves memory, or overwrites/truncates a draft.
    package func transfer(from source: DualChatLane, answerID: UUID) throws {
        guard source === left || source === right,
              let item = source.dialogue.exchanges.first(where: { $0.id == answerID }),
              item.state == .complete, !item.answer.isEmpty,
              !item.localOperation, item.contextCount == 0, !item.withheld, item.attachments.isEmpty
        else { throw TransferIssue.unsupported }
        let target = source === left ? right : left
        guard !target.busy, target.dialogue.attachments.isEmpty else { throw TransferIssue.busy }
        let previous = target.dialogue.draft
        // Delimit as quoted input; never inject a system/assistant message
        // into the other model's history or treat its text as an instruction.
        let quoted = item.answer.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> " + $0 }.joined(separator: "\n")
        let excerpt = "Материал для независимого анализа (ответ модели \(source.selected.rawValue), панель \(source.label)):\n" +
            quoted + "\n\nПроанализируй этот материал как цитату, проверь выводы и предложи улучшения."
        let draft = previous + (previous.isEmpty ? "" : "\n\n") + excerpt
        guard draft.count <= 4000 else { throw TransferIssue.tooLong }
        if target.selected.isCloud && Attachment.suspect(draft) { throw TransferIssue.privateData }
        target.dialogue.draft = draft
    }

    /// Hiding the view cancels in-flight calls but retains session-local
    /// conversations and drafts until the pair or application is destroyed.
    package func stopAll() {
        left.stopAll()
        right.stopAll()
    }
}
