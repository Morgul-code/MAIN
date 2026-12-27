import Foundation
import Observation

/// Independent workspaces. Each lane/model combination owns a separate
/// provider and Dialogue. A work pair owns the shared credential and explicit
/// consent. Optional encrypted plain-text history is separate from main memory.
package enum DualChatModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact = "Qwen3 1.7B"
    case balanced = "Qwen3.5 4B"
    case large = "Qwen3.5 9B"
    case geminiLite = "Gemini 3.5 Flash-Lite"
    case geminiFlash = "Gemini 3.8 Flash"
    case openRouter = "OpenRouter · Free"

    package var id: String { rawValue }
    package var isGemini: Bool { self == .geminiLite || self == .geminiFlash }
    package var isCloud: Bool { isGemini || self == .openRouter }

    @MainActor fileprivate func makeProvider() -> any AIProvider {
        switch self {
        case .compact, .balanced, .large:
            let local = LocalProvider()
            local.choose(self == .compact ? .compact : self == .balanced ? .balanced : .large)
            return local
        case .openRouter:
            return OpenRouterProvider()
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
    // Observation follows the active Dialogue and changes to the session map.
    // A model switch is non-destructive; old sessions remain only in this lane.
    private var dialogues: [DualChatModel: Dialogue] = [:]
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
    package var openRouter: OpenRouterProvider? { dialogue.provider as? OpenRouterProvider }
    @ObservationIgnored private var configurePassiveUsage: (@MainActor (ModelUsageTelemetry) -> Void)?
    package func bindPassiveUsageDispatch(_ configure: (@MainActor (ModelUsageTelemetry) -> Void)?) {
        configurePassiveUsage = configure
        if configure == nil {
            for chat in dialogues.values {
                for meter in [(chat.provider as? LocalProvider)?.telemetry, (chat.provider as? GeminiChatProvider)?.telemetry].compactMap({ $0 }) {
                    meter.bindPersistence(nil); meter.reset()
                }
            }
        }
    }
    @ObservationIgnored private var authorizeOpenRouter: (@MainActor (OpenRouterProvider) throws -> Void)?
    package private(set) var openRouterDispatchBound = false
    @ObservationIgnored private var routerCredential: String?
    private var routerProof: Data?
    private var routerSessionID: UUID?
    private var deferredRouter: WorkPairArchive.Session?
    private var expectedRouterModelID: String?
    package var hasDeferredRouterHistory: Bool { deferredRouter != nil }
    package var preferredRouterModelID: String? {
        deferredRouter?.routerModelID ?? expectedRouterModelID ?? openRouter?.selectedModelID
    }
    package var routerSelectionReady: Bool {
        guard let router = openRouter, let routerSessionID, router.sessionID == routerSessionID else { return false }
        return !hasDeferredRouterHistory && expectedRouterModelID == router.selectedModelID
    }
    package var canDispatch: Bool {
        dialogue.canSend && (selected != .openRouter || (openRouterDispatchBound && routerSelectionReady))
    }

    /// Register only an owner-scoped engineering budget guard. No default bypass.
    package func bindOpenRouterDispatch(_ authorize: (@MainActor (OpenRouterProvider) throws -> Void)?) {
        authorizeOpenRouter = authorize
        openRouterDispatchBound = authorize != nil
        if authorize == nil { dialogues[.openRouter]?.stop() }
    }

    package func configureOpenRouter(_ key: String) throws {
        try configureOpenRouter(key, proof: nil)
    }

    fileprivate func configureOpenRouter(_ key: String, proof: Data?) throws {
        guard let router = openRouter, !busy, !router.hasKey,
              proof.map({ $0.count == 32 }) ?? true else { throw Failure.denied }
        if let deferredRouter {
            guard let proof, deferredRouter.routerProof == proof else { throw Failure.identity }
            // Never overwrite a newly typed draft with restored content.
            guard dialogue.exchanges.isEmpty, !dialogue.hasDraft, !deferredRouter.draft.contains(key),
                  deferredRouter.rows.allSatisfy({ !$0.prompt.contains(key) && !$0.answer.contains(key) }) else { throw Failure.denied }
        }
        let pendingDraft = dialogue.draft
        try router.configure(key: key)
        do {
            if let deferredRouter, let modelID = deferredRouter.routerModelID {
                try dialogue.restorePlainSession(id: deferredRouter.id, draft: deferredRouter.draft,
                    rows: deferredRouter.rows.map { ($0.prompt, $0.answer) }, routerModelID: modelID)
                expectedRouterModelID = modelID
                self.deferredRouter = nil
            } else {
                dialogue.reset()
                dialogue.draft = pendingDraft
                expectedRouterModelID = router.selectedModelID
            }
        } catch {
            router.clear()
            throw error
        }
        routerCredential = key
        routerProof = proof
        routerSessionID = router.sessionID
    }

    fileprivate func loadDeferredRouter(_ session: WorkPairArchive.Session?) {
        deferredRouter = session
    }
    fileprivate func forgetDeferredRouter() {
        deferredRouter = nil
    }

    package func refreshOpenRouter() async throws {
        guard let router = openRouter, !busy, let routerSessionID, router.sessionID == routerSessionID else { throw Failure.denied }
        checking = true
        defer { checking = false }
        try await router.refreshCatalog()
        // The archived model ID is intentionally not accepted as a verified
        // route until a fresh free catalog contains that exact ID.
        if let saved = expectedRouterModelID, router.models.contains(where: { $0.id == saved }),
           router.selectedModelID != saved {
            try router.choose(saved)
        }
    }

    /// Another model cannot inherit this model’s ordinary history. Clear the
    /// selected OpenRouter conversation explicitly before changing model IDs.
    package func chooseOpenRouter(_ id: String) throws {
        guard let router = openRouter, !busy, let routerSessionID, router.sessionID == routerSessionID else { throw Failure.denied }
        guard id != router.selectedModelID else { return }
        guard !dialogue.hasDraft, dialogue.exchanges.isEmpty else { throw Failure.denied }
        try router.choose(id)
        expectedRouterModelID = router.selectedModelID
        dialogue.reset()
    }

    package func resetOpenRouter() {
        guard let router = openRouter, !busy else { return }
        dialogue.reset()
        router.clear()
        routerCredential = nil; routerProof = nil; routerSessionID = nil; expectedRouterModelID = nil; deferredRouter = nil
    }

    package var occupied: Bool {
        hasDeferredRouterHistory || dialogues.values.contains { $0.hasDraft || !$0.exchanges.isEmpty }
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

    fileprivate var cloudProviders: [GeminiChatProvider] {
        dialogues.values.compactMap { $0.provider as? GeminiChatProvider }
    }

    fileprivate func resetAll(to model: DualChatModel) {
        stopAll()
        for provider in cloudProviders { provider.clear() }
        for chat in dialogues.values { (chat.provider as? OpenRouterProvider)?.clear() }
        bindPassiveUsageDispatch(nil)
        bindOpenRouterDispatch(nil)
        routerCredential = nil; routerProof = nil; routerSessionID = nil; expectedRouterModelID = nil; deferredRouter = nil
        dialogues.removeAll()
        selected = model
        dialogues[model] = Dialogue(factory(model))
    }

    fileprivate func restore(_ session: WorkPairArchive.Session) throws {
        guard session.valid, session.model != .openRouter, !busy else { throw Failure.denied }
        let chat = dialogues[session.model] ?? Dialogue(factory(session.model))
        guard chat.provider.capabilities.mode == (session.model.isCloud ? .gemini : .local) else {
            throw Failure.denied
        }
        try chat.restorePlainSession(id: session.id, draft: session.draft,
                                     rows: session.rows.map { ($0.prompt, $0.answer) })
        dialogues[session.model] = chat
    }

    fileprivate func archiveSessions(cloudBinding: Data?, credential: String?) -> ([WorkPairArchive.Session], Int) {
        var entries: [WorkPairArchive.Session] = [], omitted = 0
        for model in DualChatModel.allCases {
            if model == .openRouter, let deferredRouter {
                // Untouched encrypted history stays sealed across local and
                // Gemini saves until the matching lane proof is supplied.
                entries.append(deferredRouter)
                continue
            }
            guard let dialogue = dialogues[model] else { continue }
            if model == .openRouter {
                guard let router = dialogue.provider as? OpenRouterProvider, let routerSessionID, router.sessionID == routerSessionID,
                      let proof = routerProof, let credential = routerCredential else {
                    omitted += dialogue.exchanges.count + (dialogue.hasDraft ? 1 : 0)
                    continue
                }
                let modelID = expectedRouterModelID ?? router.selectedModelID
                let (entry, dropped) = dialogue.workPairSession(model: model, credential: credential,
                    routerModelID: modelID, routerProof: proof)
                omitted += dropped
                if let entry { entries.append(entry) }
                continue
            }
            let eligibleMode = dialogue.provider.capabilities.mode == (model.isCloud ? .gemini : .local)
            // A cloud lifetime without proof of which account produced it is
            // never persisted or replayed after restart.
            guard eligibleMode, !model.isCloud || cloudBinding?.count == 32 else {
                if dialogue.hasDraft { omitted += 1 }
                omitted += dialogue.exchanges.count
                continue
            }
            let (entry, dropped) = dialogue.workPairSession(model: model, credential: credential)
            omitted += dropped
            if let entry { entries.append(entry) }
        }
        return (entries, omitted)
    }

    /// Explicit account reset removes only this lane's cloud conversations.
    fileprivate func resetCloud() {
        for model in DualChatModel.allCases where model.isGemini {
            if let chat = dialogues[model] {
                chat.stop()
                (chat.provider as? GeminiChatProvider)?.clear()
                dialogues.removeValue(forKey: model)
            }
        }
        if selected.isGemini { dialogues[selected] = Dialogue(factory(selected)) }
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
        if selected == .openRouter {
            guard let router = openRouter, let authorizeOpenRouter, routerSelectionReady, !Attachment.suspect(question) else { throw Failure.budget }
            try authorizeOpenRouter(router)
        }
        if gemini != nil {
            guard !Attachment.suspect(question) else { throw Failure.denied }
            let prepared = try chat.prepareGemini()
            try chat.approveGemini(prepared)
        }
        if let telemetry = local?.telemetry ?? gemini?.telemetry { configurePassiveUsage?(telemetry) }
        return chat.send(personal: .empty)
    }

    package func stop() { dialogue.stop() }

    fileprivate func stopAll() { dialogues.values.forEach { $0.stop() } }
    fileprivate func stopCloud() {
        for (model, chat) in dialogues where model.isGemini { chat.stop() }
    }

    /// Clear the selected conversation only when the owner explicitly asks;
    /// other models in the lane remain untouched.
    package func resetSelected() {
        guard !busy else { return }
        dialogue.reset()
        if selected == .openRouter { expectedRouterModelID = openRouter?.selectedModelID; deferredRouter = nil }
    }
}

/// The shared settings never own messages or provider session IDs. New
/// Gemini providers receive the one work-pair permission but are freshly
/// constructed with distinct session IDs and request approval state.
@MainActor private final class DualChatAccess {
    var key: String?
    var binding: Data?
    var confirmed = false
}

@Observable @MainActor package final class DualChatPair {
    package let left: DualChatLane
    package let right: DualChatLane
    @ObservationIgnored private let access: DualChatAccess
    package private(set) var hasGeminiKey = false
    package private(set) var geminiConfirmed = false
    package private(set) var boundProfile: UUID?
    private var deferredLeft: [WorkPairArchive.Session] = []
    private var deferredRight: [WorkPairArchive.Session] = []
    private var deferredBinding: Data?

    package var hasDeferredCloudHistory: Bool { !deferredLeft.isEmpty || !deferredRight.isEmpty }

    package convenience init() { self.init(factory: { $0.makeProvider() }) }

    init(factory: @escaping @MainActor (DualChatModel) -> any AIProvider) {
        let access = DualChatAccess()
        self.access = access
        let connectedFactory: @MainActor (DualChatModel) -> any AIProvider = { selected in
            let provider = factory(selected)
            (provider as? LocalProvider)?.telemetry.setContour(.engineering)
            (provider as? GeminiChatProvider)?.telemetry.setContour(.engineering)
            if let gemini = provider as? GeminiChatProvider, let key = access.key {
                // A fresh provider has no in-flight request. If configuration
                // is ever rejected, capabilities remain disabled (fail closed).
                if (try? gemini.configure(key: key)) != nil { gemini.allowFree(access.confirmed) }
            }
            return provider
        }
        left = DualChatLane(label: "A", selected: .compact, factory: connectedFactory)
        right = DualChatLane(label: "B", selected: .geminiLite, factory: connectedFactory)
    }

    package var occupied: Bool { left.occupied || right.occupied || hasDeferredCloudHistory }
    package var busy: Bool { left.busy || right.busy }

    /// A profile switch invalidates even hidden conversations and account
    /// credentials. Reopening the same profile never overwrites live drafts.
    package func bindProfile(_ profile: UUID, archive: WorkPairArchive?, now: Date = Date()) throws {
        guard boundProfile != profile else { return }
        // Never keep a previous profile visible while a request is stopping.
        invalidateProfile()
        if let archive {
            guard archive.valid, archive.saved <= now, archive.expires > now else { throw Failure.storage }
            do {
                left.resetAll(to: archive.left.selected)
                right.resetAll(to: archive.right.selected)
                for session in archive.left.sessions where !session.model.isCloud { try left.restore(session) }
                for session in archive.right.sessions where !session.model.isCloud { try right.restore(session) }
                deferredLeft = archive.left.sessions.filter { $0.model.isGemini }
                deferredRight = archive.right.sessions.filter { $0.model.isGemini }
                left.loadDeferredRouter(archive.left.sessions.first { $0.model == .openRouter })
                right.loadDeferredRouter(archive.right.sessions.first { $0.model == .openRouter })
                deferredBinding = archive.cloudBinding
            } catch {
                invalidateProfile()
                throw error
            }
        }
        boundProfile = profile
    }

    package func invalidateProfile() {
        stopAll()
        access.key = nil; access.binding = nil; access.confirmed = false
        hasGeminiKey = false; geminiConfirmed = false
        deferredLeft = []; deferredRight = []; deferredBinding = nil
        left.resetAll(to: .compact); right.resetAll(to: .geminiLite)
        boundProfile = nil
    }

    // Turning persistence off can explicitly discard deferred encrypted cloud
    // history without deleting active ordinary RAM chats or saved API keys.
    package func forgetDeferredArchive() {
        forgetDeferredGeminiArchive()
        left.forgetDeferredRouter(); right.forgetDeferredRouter()
    }
    private func forgetDeferredGeminiArchive() {
        deferredLeft = []; deferredRight = []; deferredBinding = nil
    }

    package func configureOpenRouter(_ authorization: WorkPairOpenRouterAuthorization, lane: DualChatLane) throws {
        guard boundProfile == authorization.profile, lane === left || lane === right,
              lane.label == authorization.lane else { throw Failure.identity }
        try lane.configureOpenRouter(authorization.key, proof: authorization.proof)
    }

    package func checkpoint(profile: UUID, now: Date = Date(), excludingCloud: Bool = false, excludingGemini: Bool = false,
                            removing lane: DualChatLane? = nil) throws -> WorkPairCheckpoint {
        guard boundProfile == profile, lane == nil || lane === left || lane === right else { throw Failure.identity }
        let a = left.archiveSessions(cloudBinding: access.binding, credential: access.key)
        let b = right.archiveSessions(cloudBinding: access.binding, credential: access.key)
        // Unopened cloud snapshots stay intact across periodic local saves.
        // Never merge sessions from a different key or duplicate one model.
        var leftSessions = (hasDeferredCloudHistory ? a.0.filter { !$0.model.isGemini } + deferredLeft : a.0)
        var rightSessions = (hasDeferredCloudHistory ? b.0.filter { !$0.model.isGemini } + deferredRight : b.0)
        if excludingCloud {
            leftSessions.removeAll { $0.model.isCloud }; rightSessions.removeAll { $0.model.isCloud }
        }
        if excludingGemini {
            leftSessions.removeAll { $0.model.isGemini }; rightSessions.removeAll { $0.model.isGemini }
        }
        if lane === left { leftSessions.removeAll { $0.model == left.selected } }
        if lane === right { rightSessions.removeAll { $0.model == right.selected } }
        let hasCloud = (leftSessions + rightSessions).contains { $0.model.isGemini }
        let archive = WorkPairArchive(saved: now, left: .init(selected: left.selected, sessions: leftSessions),
                                      right: .init(selected: right.selected, sessions: rightSessions),
                                      cloudBinding: hasCloud ? (deferredBinding ?? access.binding) : nil)
        guard archive.valid else { throw Failure.storage }
        return .init(archive: archive, omitted: a.1 + b.1)
    }

    /// Bound once to the owner's explicit key choice for this work pair.
    /// No implicit key change can make an old cloud conversation replay to
    /// another account. To change it the user must explicitly reset cloud chats.
    package func configureGemini(_ key: String) throws {
        try configureGemini(key, binding: nil)
    }

    package func configureGemini(_ authorization: WorkPairGeminiAuthorization) throws {
        guard boundProfile == authorization.profile else { throw Failure.identity }
        try configureGemini(authorization.key, binding: authorization.proof)
    }

    private func configureGemini(_ key: String, binding: Data?) throws {
        guard !busy, access.key == nil, !hasGeminiKey, GeminiProbe.isValidKey(key),
              binding.map({ $0.count == 32 }) ?? true else { throw Failure.denied }
        // Even a valid different key cannot display or send old cloud chat.
        // The user must explicitly reset that archive before changing keys.
        guard !hasDeferredCloudHistory || (deferredBinding != nil && binding == deferredBinding) else {
            throw Failure.identity
        }
        let providers = left.cloudProviders + right.cloudProviders
        do {
            for provider in providers {
                try provider.configure(key: key)
                provider.allowFree(false)
            }
        } catch {
            for provider in providers { provider.clear() }
            throw error
        }
        access.key = key; access.binding = binding; access.confirmed = false
        // New providers receive the just-configured key but not permission to
        // send. Restored plain exchanges are rebound to this fresh session.
        do {
            for session in deferredLeft { try left.restore(session) }
            for session in deferredRight { try right.restore(session) }
        } catch {
            access.key = nil; access.binding = nil; access.confirmed = false
            left.resetCloud(); right.resetCloud()
            throw error
        }
        forgetDeferredGeminiArchive()
        hasGeminiKey = true; geminiConfirmed = false
    }

    /// A single opt-in covers this account and its Gemini models, not the
    /// primary chat or other accounts. Revocation cancels in-flight calls and
    /// consumes every prepared approval, but retains drafts/history.
    package func allowGeminiFree(_ value: Bool) {
        if value { guard !busy, access.key != nil else { return } }
        if !value { left.stopCloud(); right.stopCloud() }
        access.confirmed = value && hasGeminiKey
        geminiConfirmed = access.confirmed
        for provider in left.cloudProviders + right.cloudProviders {
            provider.allowFree(access.confirmed)
        }
    }

    /// Requires explicit confirmation by the UI. Local chats are never erased.
    package func resetGemini() {
        guard !busy else { return }
        access.key = nil; access.binding = nil; access.confirmed = false
        hasGeminiKey = false; geminiConfirmed = false
        forgetDeferredGeminiArchive()
        left.resetCloud(); right.resetCloud()
    }

    package enum TransferIssue: Error, LocalizedError, Equatable, Sendable {
        case unsupported, busy, tooLong, privateData, lockedHistory
        package var errorDescription: String? {
            switch self {
            case .unsupported: "Передать можно только готовый обычный ответ модели."
            case .busy: "Дождитесь окончания ответа в соседней панели или остановите его."
            case .tooLong: "Текст вместе с черновиком превышает 4 000 символов. Скопируйте нужный фрагмент вручную."
            case .privateData: "В ответе обнаружен путь или возможный секрет. Перед переносом в облачную модель удалите его вручную."
            case .lockedHistory: "Сначала подключите сохранённый ключ этого чат-провайдера или явно сбросьте его архив."
            }
        }
    }

    /// Only a specified ordinary response from the currently displayed lane
    /// may be copied, and only into the other lane's current DRAFT. The
    /// receiving lane owns its own Send button; pair-level consent never sends on its behalf. Nothing here
    /// calls a provider, saves memory, or overwrites/truncates a draft.
    package func transfer(from source: DualChatLane, answerID: UUID) throws {
        guard source === left || source === right,
              let item = source.dialogue.exchanges.first(where: { $0.id == answerID }),
              item.state == .complete, !item.answer.isEmpty,
              !item.localOperation, item.contextCount == 0, !item.withheld, item.attachments.isEmpty
        else { throw TransferIssue.unsupported }
        let target = source === left ? right : left
        guard (!target.selected.isGemini || !hasDeferredCloudHistory),
              (target.selected != .openRouter || !target.hasDeferredRouterHistory) else { throw TransferIssue.lockedHistory }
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

    /// Hiding the view cancels in-flight calls. An opted-in local checkpoint
    /// may retain the eligible parts; otherwise they remain volatile.
    package func stopAll() {
        left.stopAll()
        right.stopAll()
    }
}
