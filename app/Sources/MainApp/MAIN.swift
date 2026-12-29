import SwiftUI
import MainCore
import MainDomain

@main struct MainApp: App {
    @NSApplicationDelegateAdaptor(MainDelegate.self) var delegate
    private let main = Client()
    var body: some Scene {
        Window("MAIN", id: "main") {
            Group {
                if CommandLine.arguments.contains(where: ["--audit31","--audit32"].contains) {
                    VStack(spacing: 16) {
                        Text(CommandLine.arguments.contains("--audit32") ? "MAIN · Аудит M3.2" : "MAIN · Аудит M3.1").font(.title)
                        Text("Временная база с вымышленными данными")
                        Text(CommandLine.arguments.contains("live") ?
                             "Вход через браузер. По завершении MAIN закроет тестовый сеанс." :
                             "Только локальная модель. Вход в ChatGPT выключен.")
                        Text("Окно закроется после завершения проверки.").foregroundStyle(.secondary)
                    }
                } else { Content(main: main) }
            }
                .frame(minWidth: 660, minHeight: 540)
                .tint(Theme.accent)
                .disclosureGroupStyle(FullWidthDisclosureStyle())
                .preferredColorScheme(.dark)
                .task { await main.launch() }
        }
        // Launch a new chat window even after an immediate restart without restoring old UI state.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1060, height: 740)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Модели и голос…") { main.openSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(main.locked || CommandLine.arguments.contains(where: ["--audit31","--audit32"].contains))
            }
            CommandMenu("MAIN") {
                Button("Палитра команд…") { main.openCommandPalette() }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(main.locked || main.panel.editing)
                Button("Разделить чат") { main.openWorkPair() }
                    .disabled(main.locked || main.confidential || main.inLab || main.panel.editing)
            }
        }
    }
}

@Observable @MainActor final class Client {
    let chat: Dialogue
    let voice: VoiceSession
    let mock = MockProvider()
    let local: LocalProvider
    let engineeringReviewTelemetry: ModelUsageTelemetry = {
        let meter = ModelUsageTelemetry(provider: .ollama)
        meter.setContour(.engineering)
        return meter
    }()
    @ObservationIgnored private var engineeringReviewSession: EngineeringLocalReviewer?
    var engineeringReviewer: EngineeringLocalReviewer {
        if let engineeringReviewSession { return engineeringReviewSession }
        let meter = engineeringReviewTelemetry
        let reviewer = EngineeringLocalReviewer(hooks: .init(begin: { meter.begin(.engineering) },
            finish: { ticket, status, sample in
                let completion: ModelUsageCompletion = switch status {
                case .completed: .completed
                case .failed: .failed
                case .cancelled: .cancelled
                }
                meter.finish(ticket, completion: completion, sample: .init(inputTokens: sample.inputTokens,
                    outputTokens: sample.outputTokens, totalTokens: sample.totalTokens))
            }))
        engineeringReviewSession = reviewer
        return reviewer
    }
    let gemini: GeminiChatProvider
    let openRouter: OpenRouterProvider
    let plan: PlanProvider
    let profileNamespace: ProfileNamespace
    var geminiVault: GeminiKeychain { GeminiKeychain(namespace: profileNamespace) }
    private(set) var geminiSavedKeyLoaded = false
    var openRouterVault: OpenRouterKeychain { OpenRouterKeychain(namespace: profileNamespace) }
    var mode: Mode { chat.provider.capabilities.mode }
    var settings = false
    var notice: String?
    var problem: Failure?
    var busy = false
    var importing: Task<Void, Never>?
    func cancelImport() {
        importing?.cancel()
        importing = nil
    }
    var locked: Bool { openRouter.busy || remoteAgentPreview != nil || agentOrderedRemotePreview != nil || agentChatTask != nil || importing != nil || calendarChatDraft != nil || voice.capturing || geminiApproval != nil || busy || chat.streaming || plan.busy || workspace?.busy == true || workspace?.approval != nil }
    var workspace: Workspace? {
        didSet {
            openRouter.bindBudget(to: workspace)
            if oldValue !== workspace {
                agentOrderedCheckpoint = nil
                agentOrderedRemotePreview = nil
                chat.discardReviewedContext()
                resetProviderUsageTelemetry()
                engineeringReviewSession = nil
                if oldValue != nil { gemini.clear(); geminiSavedKeyLoaded = false }
            }
        }
    }
    var labDevice: String?
    var inLab: Bool { labDevice != nil }
    let panel = LibraryModel()
    let integrations = Integrations()
    var conversation = Conversation()
    var localTaskNavigation: LocalTaskNavigation?
    var focus = FocusSession()
    var extraction: Task<Void, Never>?
    var searching = false
    var libraryOpen = false
    var commandHelpOpen = false
    var commandPaletteOpen = false
    var workPairOpen = false
    var calendarChatDraft: CalendarChatRequest?
    var gmailDirectOpen = false
    var calendarDirectOpen = false
    var thoughtInboxRequest: ThoughtCaptureRequest?
    var agentMissionRequest: AgentMissionRequest?
    var agentServiceReadRequest: AgentServiceReadRequest?
    var localImageOpen = false
    var cloudflareImageOpen = false
    var imagePrompt = ""
    var cloudflarePreviewOpen = false
    var driveMetadataOpen = false
    var agentServiceWriteRequest: AgentServiceWriteRequest?
    let cloudDay = CloudDayHost()
    let cloudWebSearch = CloudWebSearchHost()
    let agentLoop = AgentLoop()
    let agentChatReview = AgentChatReviewGate()
    let agentExistingReview = AgentExistingReviewGate()
    var agentChatTask: Task<Void, Never>?
    var agentChatArmed = false
    var remoteAgentPreview: RemoteAgentGoalPreview?
    var agentOrderedRemotePreview: AgentOrderedRemotePreview?
    var agentChatContinuation: AgentChatContinuation?
    var agentOrderedCheckpoint: AgentOrderedCheckpoint?
    var agentChatEnabled: Bool { agentChatArmed && !confidential && !inLab && mode != .demo && workspace?.networked == false }
    func usesAgentChat(_ text: String) -> Bool {
        AgentChatCommand.matches(text) || followsAgentChat(text) || (agentChatEnabled && !Conversation.blocksRemote(text))
    }
    var agentChatStatus: String?
    var historyOpen = false
    var selectedDialogue: UUID?
    var archiveMessage: String?
    var savingHistory = false
    var deletingHistory = false
    var pendingPrompt: String?
    let gmailSession = GmailSession()
    var confidential = false {
        didSet {
            if confidential != oldValue { resetProviderUsageTelemetry() }
            if confidential { gmailSession.clear(); chat.discardReviewedContext() }
        }
    }
    var fallback: String?
    var memoryIssue: String?
    var confirming = false
    var beforePrivate: Mode?
    var newChat = false
    var voiceSettings = false
    var voiceConsent = false
    var archive: [SavedDialogue] {
        workspace?.history(for: chat, confidential: confidential) ?? []
    }

    var temporaryArchive: [TemporaryDialogue] {
        guard !confidential, let workspace else { return [] }
        return chat.temporaryChats(profile: workspace.navigationIdentity)
    }

    /// Includes hidden same-key OpenRouter model buffers. Provider changes
    /// must never silently discard an unrelated parked draft.
    var hasParkedConversations: Bool {
        !temporaryArchive.isEmpty ||
            (workspace.map { chat.hasOpenRouterTemporaryChats(profile: $0.navigationIdentity) } ?? false)
    }

    func switchChat(to id: UUID? = nil, allowDiscard: Bool = false) {
        guard !locked, !panel.editing, !integrations.busy else { return }
        if id == chat.conversationID {
            workPairOpen = false; libraryOpen = false; historyOpen = false
            return
        }
        // Private/demo/no-profile conversations must not persist across modes.
        // Retain a visible safeguard only for those exceptional cases.
        if confidential || mode == .demo || workspace == nil {
            guard id == nil else { return }
            guard allowDiscard || (!chat.hasDraft && chat.exchanges.isEmpty) else { newChat = true; return }
            chat.reset()
            finishChatSwitch(notice: nil)
            return
        }
        guard let workspace else { return }
        let profile = workspace.navigationIdentity
        let now = Date()
        let temporary = id.map { target in chat.temporaryChats(profile: profile, now: now).contains { $0.id == target } } ?? false
        if let id, !temporary {
            guard chat.provider.capabilities.ready, archive.contains(where: { $0.id == id && $0.canResume(with: chat) }) else {
                actionMessage = "Этот чат недоступен или срок временного хранения истёк."
                return
            }
        }
        do {
            let parked = chat.parkCurrent(profile: profile, confidential: false, preserving: id, now: now)
            if parked.blocked { actionMessage = parked.notice; return }
            if let id {
                if temporary {
                    guard chat.resumeTemporary(id, profile: profile, confidential: false, now: now) else {
                        actionMessage = "Временный чат уже недоступен."
                        return
                    }
                } else { try workspace.resumeDialogue(id, chat: chat, confidential: false, now: now) }
            } else { chat.startNextChat() }
            finishChatSwitch(notice: parked.notice)
        } catch {
            if historyOpen { archiveMessage = Self.describe(error) }
            else { actionMessage = Self.describe(error) }
        }
    }

    private func finishChatSwitch(notice: String?) {
        agentChatArmed = false
        agentChatContinuation = nil
        agentOrderedCheckpoint = nil
        voice.stop()
        voice.clearPreview()
        conversation = Conversation()
        localTaskNavigation = nil
        workPairOpen = false; libraryOpen = false; historyOpen = false
        selectedDialogue = nil; archiveMessage = nil; newChat = false
        actionMessage = notice
    }

    func openWorkPair() {
        guard !locked, !panel.editing, !confidential, !inLab, !integrations.busy else { return }
        voice.stop()
        libraryOpen = false
        workPairOpen = true
    }

    func openCommandPalette() {
        guard !locked, !panel.editing, !integrations.busy, calendarChatDraft == nil else { return }
        voice.stop()
        commandPaletteOpen = true
    }

    var leave = false
    var pendingAction: LocalAction.Approval?
    var actionMessage: String?
    private var actions = LocalAction(directory: Bundle.main.bundleURL.deletingLastPathComponent()
        .appendingPathComponent("private"))
    var geminiApproval: GeminiChatProvider.Prepared?
    var pendingMode: Mode?
    var pendingTemporary = false
    var authorizing = false
    private var active: Task<Void, Never>?
    private var launched = false
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!

    init(plan: PlanProvider? = nil, voice: VoiceSession = VoiceSession(), gemini: GeminiChatProvider = GeminiChatProvider(), local: LocalProvider = LocalProvider(), openRouter: OpenRouterProvider = OpenRouterProvider(), profileNamespace: ProfileNamespace? = nil) {
        self.local = local
        self.voice = voice
        self.gemini = gemini
        self.openRouter = openRouter
        let root = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("private/daily-v1")
        let namespace = profileNamespace ?? ProfileNamespace(directory: root)
        self.profileNamespace = namespace
        self.plan = plan ?? PlanProvider(scopedService: namespace.accountService)
        chat = Dialogue(local)
        voice.onSend = { [weak self] in self?.sendRecognition() }
        voice.onListen = { [weak self] in self?.listenAgain() }
        voice.onBargeIn = { [weak self] in self?.listenAfterBargeIn() }
        chat.onReply = { [weak self, weak voice] item in
            voice?.received(item)
            guard let self, item.localOperation, item.state == .complete, let space = self.workspace else { return }
            if item.receipt?.verb == .createTask {
                do { try space.autoArchive(self.chat, confidential: self.confidential) }
                catch { self.archiveMessage = Self.describe(error) }
            }
        }
    }

    // Every recognized turn goes through submit(), including all existing
    // consent, local command, attachment and review gates.
    var foreground: () -> Bool = { MacDictation.foreground }

    func sendOrFinish() {
        voiceConsent = false
        if voice.phase == .recording { voice.finish(send: true) }
        else if !locked {
            if voice.conversational && voice.reviewRequired { sendRecognition() }
            else if !voice.conversational { submit() }
        }
    }

    private func sendRecognition() {
        guard foreground(), canDictate, canSubmit else {
            if !foreground() || !voice.microphoneEnabled { voice.stop() }
            else { voice.pauseConversation("Текст оставлен в черновике. Проверьте модель и сообщение.") }
            return
        }
        submit()
        if voice.conversational {
            let work = extraction ?? agentChatTask, turn = voice.stateToken
            Task { [weak self] in
                await work?.value
                guard let self, voice.stateToken == turn, voice.conversational, voice.phase == .idle, !chat.streaming else { return }
                // Local commands and provider failures may return without a
                // playable response. Do not silently end the active session.
                if !voice.reviewRequired && !confirming && pendingAction == nil && geminiApproval == nil {
                    voice.pauseConversation("Разговор на паузе. Нажмите микрофон или отправьте черновик.")
                }
            }
        }
    }

    func listenAgain() {
        guard foreground(), canDictate, !locked, !chat.hasDraft, !voice.muted,
              mode != .demo, chat.provider.capabilities.ready else {
            if !foreground() || !voice.microphoneEnabled || voice.muted { voice.stop() }
            else { voice.pauseConversation("Разговор на паузе. Проверьте черновик, модель и звук.") }
            return
        }
        voice.begin(in: chat, conversationMode: true)
    }

    func listenAfterBargeIn() {
        // Interrupting stand-alone playback is an explicit microphone gesture,
        // not an automatic model turn. It can leave a review draft even in demo
        // mode or while a model is unavailable. Conversational turns still
        // require a ready model.
        guard foreground(), canDictate, !locked, !chat.hasDraft, !voice.muted,
              !voice.conversational || (mode != .demo && chat.provider.capabilities.ready) else {
            if !foreground() || !voice.microphoneEnabled || voice.muted { voice.stop() }
            else { voice.pauseConversation("Разговор на паузе. Проверьте черновик, модель и звук.") }
            return
        }
        voice.begin(in: chat, conversationMode: voice.conversational, reviewBeforeSend: true)
    }

    var canDictate: Bool {
        guard voice.microphoneEnabled, !voiceSettings, !settings, !libraryOpen, !historyOpen, !confirming, !commandHelpOpen, !commandPaletteOpen, !workPairOpen,
              !newChat, pendingAction == nil, geminiApproval == nil, workspace?.approval == nil else { return false }
        if voice.capturing { return voice.phase == .recording }
        return !locked || chat.streaming || extraction != nil
    }

    func toggleDictation() {
        voiceConsent = false
        if voice.phase == .speaking { voice.interruptSpeaking(); return }
        guard canDictate else { return }
        if voice.phase == .recording { voice.finish(); return }
        let loop = voice.conversational
        if loop && chat.hasDraft && !voice.reviewRequired {
            interrupt()
            return
        }
        extraction?.cancel()
        voice.begin(in: chat, conversationMode: loop, reviewBeforeSend: voice.reviewRequired)
    }

    func interrupt() {
        cancelAgentChat()
        cancelImport()
        voice.stop()
        extraction?.cancel()
        if chat.streaming, !chat.hasDraft, let current = chat.exchanges.last {
            chat.draft = current.prompt
            chat.attachments = current.attachments
        }
        chat.stop()
    }

    func launch() async {
        guard !launched else { return }
        launched = true
        let args = CommandLine.arguments
        if args.contains("--ux-audit") { return }
        if args.contains("--check-m42") || args.contains("--check-m81") { return }
        if args.contains("--smoke-m3") || args.contains("--audit31") || args.contains("--audit32") { return }
        if args.contains("--server-lab") {
            guard args.count == 3, args[1] == "--server-lab", ["A", "B"].contains(args[2]) else { exit(64) }
            labDevice = args[2]
            chat.reset(to: mock)
            let root = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".build/m3-lab")
            actions = LocalAction(directory: root.appendingPathComponent("devices/" + args[2]))
            do {
                workspace = try Workspace.lab(at: root, name: args[2])
                await sync(submit: false)
                openLibrary(.sync)
            } catch { memoryIssue = Client.describe(error) }
            return
        }
        if CommandLine.arguments.contains("--smoke-m2") { await M2Smoke.run(self); return }
        if CommandLine.arguments.contains("--smoke-m1") { await M1Smoke.run(self); return }
        if CommandLine.arguments.contains("--check-restart") { return }
        let smoke = CommandLine.arguments.contains("--smoke")
        if !smoke {
            let root = profileNamespace.directory
            do {
                let keys = try profileNamespace.openKeys()
                try await openWorkspace(at: root, keys: keys)

            } catch { memoryIssue = Client.describe(error) }
        }
        if CommandLine.arguments.contains("--connect") {
            apply(.cloud)
            settings = true
            if plan.restored && !plan.loggedIn { signIn() }
            return
        }
        if let workspace {
            // Diagnostics never become the default provider.
            local.choose(workspace.preferredLocalModel)
            gemini.choose(workspace.preferredGeminiModel)
            if workspace.preferred == .gemini {
                chat.reset(to: gemini)
                restoreGeminiIfAllowed()
            }
            if workspace.preferred == .openrouter {
                chat.reset(to: openRouter)
                restoreOpenRouterIfSaved()
            }
            if workspace.preferred == .cloud {
                busy = true
                if workspace.autoConnect {
                    do { try await plan.resumeIfAllowed() }
                    catch { problem = .safe(error) }
                }
                if plan.capabilities.ready { chat.reset(to: plan) }
                else {
                    fallback = problem?.message ?? "Для ChatGPT нужен вход и разрешение на использование плана."
                }
                busy = false
            }
        }
        if mode == .local {
            busy = true
            do { try await connectLocal() } catch { problem = .localMissing }
            busy = false
        }
        if smoke { await Smoke.run(self) }
    }

    func connectLocal() async throws {
        if (try? await local.check()) != nil { return }
        if local.catalogReachable {
            notice = local.connectionDetail
            throw Failure.localMissing
        }
        do { try await Runtime.shared.start() }
        catch {
            notice = Runtime.shared.diagnostic ?? local.connectionDetail
            throw error
        }
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(180))
            if (try? await local.check()) != nil { return }
        }
        notice = local.connectionDetail
        if let detail = Runtime.shared.diagnostic { notice = detail }
        throw Failure.localMissing
    }

    func openSettings() {
        guard !locked, !panel.editing, !voiceSettings, !historyOpen else { return }
        notice = nil
        problem = nil
        voice.stop()
        settings = true
        if mode == .cloud { restore() }
    }

    func proposeTask() {
        guard !locked else { return }
        do {
            if try actions.exists() {
                actionMessage = "Уже сохранена на этом Mac · " + LocalAction.sample.title
            } else {
                pendingAction = try actions.propose(LocalAction.sample, permitted: !locked)
            }
        } catch { actionMessage = "Не удалось прочитать запись локальной задачи." }
    }

    func confirmTask(_ approval: LocalAction.Approval) {
        do {
            let result = try actions.confirm(approval, permitted: !locked)
            actionMessage = result == .created ? "Сохранена на этом Mac · " + approval.payload.title : "Задача уже есть."
        } catch LocalAction.Issue.expired {
            actionMessage = "Время подтверждения истекло. Откройте задачу заново."
        } catch { actionMessage = "Не удалось подтвердить запись. Проверьте локальную папку." }
        pendingAction = nil
    }

    func denyTask() {
        actions.deny()
        pendingAction = nil
        actionMessage = "Отменено. Задача не создана."
    }

    func restore() {
        do { try plan.restore() } catch { problem = .safe(error) }
    }

    func chooseLocal(_ model: LocalProvider.Model) {
        guard !locked else { return }
        setLocalModel(model)
        if mode != .local { change(to: .local) }
        if pendingMode != nil || (!local.capabilities.ready && !busy) { openSettings() }
    }

    func setLocalModel(_ model: LocalProvider.Model) {
        guard !locked else { return }
        guard model != local.model else { return }
        if mode == .local && hasParkedConversations {
            notice = "Сначала закончи или сохрани временные беседы этой модели."
            return
        }
        do {
            try workspace?.setLocalModel(model)
            if mode == .local { chat.clearTemporaryChats(); localTaskNavigation = nil }
            local.choose(model)
            workspace?.search.clear()
            if mode == .local { perform { try await self.connectLocal() } }
        } catch { memoryIssue = Client.describe(error) }
    }

    func chooseGemini(_ model: GeminiProbe.Model) {
        guard !locked, !inLab, !confidential else { return }
        setGeminiModel(model)
        if mode != .gemini { change(to: .gemini) }
        if !gemini.capabilities.ready || pendingMode != nil { openSettings() }
    }

    func setGeminiModel(_ model: GeminiProbe.Model) {
        guard !locked, !inLab, !confidential else { return }
        if mode == .gemini && model != gemini.model {
            guard !hasParkedConversations else { notice = "Сначала закончи или сохрани временные беседы этой модели."; return }
            chat.clearTemporaryChats(); localTaskNavigation = nil
        }
        gemini.choose(model)
        do {
            if let workspace {
                try workspace.setGeminiPreferences(model: model, loadKey: workspace.geminiLoadSavedKey)
            }
        } catch { memoryIssue = Client.describe(error) }
    }

    func setGeminiLoadKey(_ enabled: Bool) {
        guard !locked, !inLab, !confidential, let workspace else { return }
        do {
            if enabled {
                guard try geminiVault.load() != nil else { notice = "Сначала сохраните ключ в Связке ключей."; return }
            }
            try workspace.setGeminiPreferences(model: gemini.model, loadKey: enabled)
        } catch { notice = GeminiProbe.Issue.keychain.message }
    }

    /// Local-only credential management. No provider request is made by
    /// saving, restoring, or confirming the tariff.
    @discardableResult func loadSavedGeminiCredential(remember: Bool = true, readMode: KeychainReadMode = .interactive) throws -> Bool {
        guard !locked, !inLab, !confidential, let saved = try geminiVault.loadCredential(mode: readMode) else { return false }
        notice = nil
        try gemini.configure(key: saved.key)
        geminiSavedKeyLoaded = true
        gemini.allowFree(saved.freeTierConfirmed)
        if remember { setGeminiLoadKey(true) }
        return true
    }

    func configureGeminiCredential(_ key: String, save: Bool) throws {
        guard !locked, !inLab, !confidential else { throw Failure.denied }
        notice = nil
        if save {
            try geminiVault.save(key)
            guard try loadSavedGeminiCredential() else { throw GeminiProbe.Issue.keychain }
        } else {
            try gemini.configure(key: key)
            geminiSavedKeyLoaded = false
        }
    }

    func setGeminiFree(_ enabled: Bool) {
        guard !locked, !inLab, !confidential, gemini.hasKey else { return }
        notice = nil
        // Revoking is immediately effective in memory, even if the OS
        // refuses the persistent write. Do not silently restore it on launch.
        if !enabled { gemini.allowFree(false) }
        if geminiSavedKeyLoaded {
            do {
                guard let saved = try geminiVault.loadCredential(), gemini.matchesCredential(saved.key) else {
                    throw GeminiProbe.Issue.keychain
                }
                try geminiVault.setFreeTierConfirmed(enabled, for: saved.key)
            } catch {
                gemini.allowFree(false)
                if !enabled { setGeminiLoadKey(false) }
                notice = "Не удалось сохранить изменение Free tier в Связке ключей. Запросы отключены в текущем сеансе; проверь настройку после перезапуска."
                return
            }
        }
        gemini.allowFree(enabled)
        if enabled && geminiSavedKeyLoaded { setGeminiLoadKey(true) }
    }

    func clearGeminiCredential() throws {
        guard !locked, !inLab, !confidential else { throw Failure.denied }
        setGeminiLoadKey(false)
        gemini.clear(); geminiSavedKeyLoaded = false
        try geminiVault.erase()
    }

    /// Diagnostics can explicitly replace or delete the shared saved key.
    /// Never carry an old main-chat confirmation onto that replacement.
    func geminiVaultChanged() {
        guard geminiSavedKeyLoaded else { return }
        guard let saved = try? geminiVault.loadCredential(), gemini.matchesCredential(saved.key) else {
            gemini.clear(); geminiSavedKeyLoaded = false
            return
        }
        gemini.allowFree(saved.freeTierConfirmed)
    }

    private func restoreGeminiIfAllowed() {
        guard mode == .gemini, !inLab, !confidential, !gemini.hasKey,
              workspace?.geminiLoadSavedKey == true else { return }
        do { try loadSavedGeminiCredential(remember: false, readMode: .silent) }
        catch { notice = GeminiProbe.Issue.keychain.message }
    }

    /// Saving a key was an explicit choice. Restore only the local credential;
    /// never perform a catalog/API request during app launch or mode switching.
    private func restoreOpenRouterIfSaved() {
        guard mode == .openrouter, !inLab, !confidential, !openRouter.hasKey else { return }
        do {
            if let key = try openRouterVault.load(mode: .silent) {
                try openRouter.configure(key: key)
                do {
                    try workspace?.attachOpenRouterSavedPreference(key: key, to: openRouter, confidential: false)
                } catch {
                    openRouter.requireExplicitModelSelection()
                    notice = "Сохранённый выбор модели не восстановлен. Выбери бесплатную модель после проверки."
                }
            }
        } catch { notice = "Не удалось восстановить ключ OpenRouter. Открой настройки." }
    }

    func openRouterSessionChanged() {
        guard mode == .openrouter, !chat.streaming else { return }
        chat.clearTemporaryChats()
        chat.reset(to: openRouter)
        localTaskNavigation = nil
        conversation = Conversation()
        workspace?.search.clear()
    }

    /// The cloud request is not automatically repeated. If there is no
    /// partial answer and no new input, switch to local and preserve the
    /// exact draft; the owner may resend locally. Partial replies stay visible.
    func switchFromOpenRouterToLocal(reason: String) {
        guard chat.reviewedContextDraft == nil else { return }
        guard mode == .openrouter, !locked, !confidential else { return }
        let draft = chat.draft
        guard chat.attachments.isEmpty else { return }
        // Automatic fallback may preserve the fresh unsent draft, but it
        // must never clear a completed conversation or another model's buffer.
        guard !hasParkedConversations, !chat.exchanges.contains(where: { $0.state == .complete }) else {
            notice = "OpenRouter: " + reason + " Черновик и история сохранены. Выбери локальную модель вручную после сохранения нужных диалогов."
            return
        }
        apply(.local, remember: false)
        chat.draft = draft
        notice = "OpenRouter: " + reason + " Переключено на локальную модель. Черновик сохранён; автоматически не отправлен."
    }

    func change(to chosen: Mode) { change(to: chosen, temporary: false) }

    func change(to chosen: Mode, temporary: Bool) {
        guard !locked, mode != chosen else { return }
        if !chat.exchanges.isEmpty || chat.hasDraft || hasParkedConversations {
            pendingTemporary = temporary
            pendingMode = chosen
        } else { apply(chosen, remember: !temporary) }
    }

    func apply(_ chosen: Mode, remember: Bool = true) {
        guard !(inLab && chosen.isCloud), !(confidential && chosen.isCloud) else {
            pendingMode = nil
            notice = "В сетевом стенде доступны только демо и локальная модель."
            return
        }
        voice.stop()
        voice.clearPreview()
        notice = nil
        problem = nil
        pendingMode = nil
        conversation = Conversation()
        localTaskNavigation = nil
        pendingTemporary = false
        fallback = nil
        if remember {
            confidential = false
            beforePrivate = nil
            do { try workspace?.setPreferred(chosen) } catch { memoryIssue = Self.describe(error) }
        }
        if mode == .cloud { plan.allowIncludedUsage(false) }
        // Tariff confirmation concerns the loaded key, not the selected model.
        // The prepared payload is still invalidated when leaving Gemini.
        if mode == .gemini && chosen != .gemini { gemini.leaveChat() }
        workspace?.search.clear()
        if chosen != .local { Runtime.shared.stop() }
        switch chosen {
        case .demo: chat.reset(to: mock)
        case .local:
            chat.reset(to: local)
            perform { try await self.connectLocal() }
        case .gemini:
            chat.reset(to: gemini)
            restoreGeminiIfAllowed()
        case .openrouter:
            chat.reset(to: openRouter)
            restoreOpenRouterIfSaved()
        case .cloud:
            chat.reset(to: plan)
            restore()
            if plan.remembered && !plan.capabilities.ready {
                perform { try await self.plan.resumeIfAllowed() }
            }
        }
    }

    func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !locked else { return }
        problem = nil
        notice = nil
        busy = true
        active = Task {
            defer { busy = false; active = nil; authorizing = false }
            do { try await action() }
            catch {
                problem = .safe(error)
                report("operation failed · " + Failure.safe(error).message)
            }
        }
    }

    func signIn() {
        guard !inLab else { return }
        workspace?.search.clear()
        authorizing = true
        perform {
            try await self.plan.signIn {
                let opened = NSWorkspace.shared.open($0)
                self.report(opened ? "browser opened" : "browser unavailable")
                return opened
            }
            self.chat.reset()
            self.report(self.plan.permitted ? "identity and plan verified" : "identity only")
            if !self.plan.permitted { self.problem = .scope }
        }
    }
    func cancelSignIn() { active?.cancel() }

    func checkPlan() {
        guard !locked, mode == .cloud, !chat.hasDraft, chat.exchanges.isEmpty,
              plan.capabilities.ready else { return }
        settings = false
        chat.draft = "Ответь одним словом «Готово»."
        guard let request = chat.send() else { return }
        Task {
            await request.value
            switch chat.exchanges.last?.state {
            case .complete: report("cloud test completed")
            case .failed(let reason): report("cloud test failed · " + reason.message)
            default: report("cloud test interrupted")
            }
        }
    }

    // Explicit connection check only. No account data, URLs, response content or raw errors.
    func report(_ status: String) {
        guard CommandLine.arguments.contains("--connect") else { return }
        FileHandle.standardOutput.write(Data(("MAIN · " + status + "\n").utf8))
    }

    func signOut() {
        workspace?.search.clear()
        Runtime.shared.stop()
        conversation = Conversation()
        localTaskNavigation = nil
        chat.reset()
        perform {
            let revoked = try await self.plan.signOut()
            try self.workspace?.useCloudOnLaunch(false)
            self.report(revoked ? "session revoked" : "local sign-out only")
            self.notice = revoked ? "Вы вышли. Сеанс отозван, токены удалены с этого Mac." :
                "Локальный выход выполнен. Отзыв не подтверждён. Отключите MAIN в настройках ChatGPT."
        }
    }
}
