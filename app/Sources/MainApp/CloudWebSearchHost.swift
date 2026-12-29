import AppKit
import MainCore
import MainDomain

/// One public search route per profile. No key is placed in defaults;
/// saved keys remain isolated in the existing Keychain entries.
@MainActor final class CloudWebSearchHost {
    var transport: any PublicWebSearchTransport = PublicWebSearchHTTP()
    var credentialOverride: ((PublicWebSearchMode) throws -> PublicWebSearchCredential?)?
    var modeOverride: PublicWebSearchMode?
    var review: @MainActor (String) -> Bool = { text in
        let alert = NSAlert()
        alert.messageText = "Публичный веб-поиск"
        alert.informativeText = text
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Искать")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func setting(_ main: Client) -> String {
        "MAIN.publicSearch.chatMode.v1." + main.profileNamespace.scope
    }
    func mode(_ main: Client) -> PublicWebSearchMode {
        if let modeOverride { return modeOverride }
        return UserDefaults.standard.string(forKey: setting(main)).flatMap(PublicWebSearchMode.init(rawValue:)) ?? .keyless
    }
    func setMode(_ value: PublicWebSearchMode, main: Client) {
        UserDefaults.standard.set(value.rawValue, forKey: setting(main))
    }
    private func credential(_ value: PublicWebSearchMode, main: Client) throws -> PublicWebSearchCredential? {
        if let credentialOverride { return try credentialOverride(value) }
        guard value.requiresKey else { return nil }
        guard let key = try PublicWebSearchKeychain(namespace: main.profileNamespace, mode: value).load(mode: .silent) else {
            throw PublicWebSearchIssue.credential
        }
        // The Search settings only save a keyed route after the owner
        // confirms its free tariff. Each exact query is separately reviewed.
        return try PublicWebSearchCredential(key: key, mode: value, confirmedFreeNoPayment: true)
    }

    func start(_ main: Client, question: String, ordinary: @escaping @MainActor () -> Void) -> Bool {
        guard CloudPublicSearch.matches(question), main.mode.isCloud, main.chat.attachments.isEmpty else { return false }
        let explicit = CloudPublicSearch.explicit(question)
        guard !main.locked, !main.inLab, !main.confidential, !main.workPairOpen,
              main.chat.reviewedContextDraft == nil, !main.panel.editing, !main.integrations.busy,
              let space = main.workspace, !space.networked, main.chat.canSend,
              let descriptor = main.currentModelDescriptor,
              let adapter = main.modelProviderRegistry.resolve(descriptor.id),
              adapter === main.chat.provider, CloudPublicSearch.supported(adapter),
              let destination = main.chat.reviewedContextScope(profile: space.navigationIdentity) else {
            if explicit {
                main.chat.localReply(question, "Автоматический публичный поиск недоступен для этой модели или режима. Выберите GPT, Gemini Flash-Lite либо бесплатную OpenRouter-модель с инструментами. Интернет не проверен.")
                return true
            }
            return false
        }
        // A public query is not a request to use private chat history.
        guard (try? PublicWebSearchQuery(question)) != nil else {
            if explicit {
                main.chat.localReply(question, PublicWebSearchIssue.invalidQuery.errorDescription ?? "Нужен короткий публичный запрос.")
                return true
            }
            return false
        }
        let selected = mode(main), chat = main.chat.conversationID, draft = main.chat.draft, session = main.chat.session
        let profile = space.navigationIdentity, version = space.generation
        let key: PublicWebSearchCredential?
        do { key = try credential(selected, main: main) }
        catch {
            main.chat.localReply(question, "Поиск не выполнен. " + (PublicWebSearchIssue.credential.errorDescription ?? "") +
                " Проверьте раздел Сервисы → Веб-поиск.")
            return true
        }
        @MainActor func identityCurrent() -> Bool {
            !Task.isCancelled && main.workspace === space && space.navigationIdentity == profile &&
                space.generation == version && !main.confidential && !main.inLab && !main.workPairOpen &&
                !main.panel.editing && !main.integrations.busy && main.chat.attachments.isEmpty &&
                main.chat.reviewedContextDraft == nil && main.chat.conversationID == chat && main.chat.draft == draft &&
                main.chat.provider === adapter && main.chat.session == session &&
                self.mode(main) == selected
        }
        @MainActor func current() -> Bool {
            identityCurrent() && main.currentModelDescriptor == descriptor &&
                main.chat.reviewedContextScope(profile: profile) == destination
        }
        @MainActor func credentialCurrent() -> Bool {
            // Keychain mutation via this app is locked during the operation.
            // Revalidate the exact credential before each new dispatch.
            guard current() else { return false }
            if !selected.requiresKey { return key == nil }
            if let credentialOverride { return (try? credentialOverride(selected)) != nil }
            guard let saved = try? PublicWebSearchKeychain(namespace: main.profileNamespace, mode: selected).load(mode: .silent) else { return false }
            return key?.matchesSavedKey(saved) == true
        }
        let search = IntelligenceSearch(mode: selected, credential: key, transport: transport,
            current: current, confirm: { preview in
                guard credentialCurrent(), preview.mode == selected else { return false }
                let message = """
                \(selected.title) получит только запрос:

                \(preview.query.text)

                Выбранная модель \(descriptor.title) получит публичные выдержки для ответа. Личная память и история не передаются. Один поисковый и до двух модельных запросов на реплику. Проверьте, что строка не содержит личных данных.
                """
                return self.review(message) && credentialCurrent()
            })
        main.voice.willSubmit(question)
        main.agentChatStatus = "Подбираю публичный запрос"
        main.agentChatTask = Task {
            var handedOff = false
            defer { if !handedOff { main.agentChatStatus = nil; main.agentChatTask = nil } }
            do {
                guard current() else { return }
                let loop = try CloudPublicSearch(space: space, adapter: adapter, registry: main.modelProviderRegistry,
                    search: search, chat: chat, current: { current() })
                let outcome = try await loop.run(question)
                guard current() else { return }
                switch outcome {
                case .ordinary:
                    handedOff = true
                    main.agentChatStatus = nil; main.agentChatTask = nil
                    ordinary()
                case .answer(let answer):
                    guard main.chat.publicWebReply(question, answer) else {
                        main.chat.localReply(question, "Ответ по источникам не прошёл проверку.")
                        return
                    }
                    do { try space.autoArchive(main.chat, confidential: false) }
                    catch { main.archiveMessage = Client.describe(error) }
                case .unavailable(let reason):
                    main.chat.localReply(question, reason)
                }
            } catch {
                guard identityCurrent(), adapter.reviewedModelIdentity == destination.model else { return }
                let issue = (error as? PublicWebSearchIssue)?.errorDescription ?? Failure.safe(error).message
                main.chat.localReply(question, "Интернет-ответ не подтверждён. " + issue)
            }
        }
        return true
    }
}
