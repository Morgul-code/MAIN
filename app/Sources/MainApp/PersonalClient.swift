import Foundation
import AppKit
import MainCore
import MainDomain
import Observation

/// No copied record text. The local follow-up capability is valid only for
/// one current conversation, workspace generation and provider identity.
struct LocalTaskNavigation {
    var flow: LocalTaskFollowup
    let conversationID: UUID, profile: UUID, provider: ObjectIdentifier
    let mode: Mode, model: String, registration: String?, session: UUID?
    let generation: Int, grants: Grants, confidential: Bool
}

@MainActor extension Client {
    static func describe(_ error: Error) -> String {
        (error as? DomainError)?.title ?? (error as? Failure)?.message ?? DomainError.storage.title
    }

    func openWorkspace(at directory: URL, keys: ProfileKeys) async throws {
        gmailSession.clear()
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MAINServer")
        try ProtectedFiles.prepare(directory)
        let service = DevServer(binary: binary, directory: directory.appendingPathComponent("server"), key: keys.service)
        let state = try Workspace(directory: directory.appendingPathComponent("client"), keys: keys, server: service)
        workspace = state
        await state.sync()
    }

    func showCommandHelp() {
        guard !locked else { return }
        voice.stop()
        commandHelpOpen = true
    }

    func openLibrary(_ section: LibraryModel.Section) {
        guard !locked else { return }
        guard workspace != nil else { actionMessage = memoryIssue ?? DomainError.storage.title; return }
        panel.switchTo(section)
        panel.message = nil
        libraryOpen = true
    }

    func openMemorySource(_ source: PersonalContext.Source) {
        guard !locked else { return }
        let account = chat.provider as? PlanProvider
        guard let workspace, let record = workspace.recordForSource(source, mode: mode, audience: account?.audience,
                                                                        session: account?.sessionID, confidential: confidential),
              let data = record.current else {
            actionMessage = "Источник изменился, недоступен или больше не разрешён. Сверьте актуальные записи в разделе «Память»."
            return
        }
        panel.switchTo(data.isTask ? .tasks : .memories)
        panel.select(record)
        panel.message = "Источник из памяти · версия \(record.revision). Открыто для просмотра."
        actionMessage = nil
        libraryOpen = true
    }

    func togglePrivate() {
        guard !locked, !chat.hasDraft, chat.exchanges.isEmpty else { return }
        conversation = Conversation()
        localTaskNavigation = nil
        if confidential {
            confidential = false
            let previous = beforePrivate ?? .local
            beforePrivate = nil
            if previous != mode { apply(previous, remember: false) }
        } else {
            beforePrivate = mode
            confidential = true
            if mode != .local { apply(.local, remember: false) }
        }
    }

    func setRemember(_ value: Bool) {
        do {
            try plan.remember(value)
            try workspace?.useCloudOnLaunch(value)
        } catch { problem = .safe(error) }
    }

    private func localTaskScopeValid(_ state: LocalTaskNavigation) -> Bool {
        guard let space = workspace else { return false }
        let account = chat.provider as? PlanProvider
        return state.conversationID == chat.conversationID && state.profile == space.navigationIdentity &&
            state.provider == ObjectIdentifier(chat.provider) && state.mode == mode &&
            state.model == chat.provider.capabilities.model && state.registration == account?.audience &&
            state.session == chat.session && state.generation == space.generation &&
            state.grants == space.grants && state.confidential == confidential && state.flow.expires > Date()
    }

    private func beginLocalTaskScope(_ rows: [TaskTriage.Item], space: Workspace, now: Date) {
        let account = chat.provider as? PlanProvider
        localTaskNavigation = .init(flow: .init(rows, now: now), conversationID: chat.conversationID,
            profile: space.navigationIdentity, provider: ObjectIdentifier(chat.provider), mode: mode,
            model: chat.provider.capabilities.model, registration: account?.audience,
            session: chat.session, generation: space.generation,
            grants: space.grants, confidential: confidential)
    }

    private func localTaskFollowupRequest(_ question: String) -> LocalTaskFollowup.Request? {
        guard let state = localTaskNavigation, state.conversationID == chat.conversationID else { return nil }
        // If a permission/data scope changed, reserve only unmistakable
        // follow-ups so they receive an honest refresh request, not a model.
        guard localTaskScopeValid(state), let space = workspace else { return LocalTaskFollowup.explicitRequest(question) }
        if let explicit = LocalTaskFollowup.explicitRequest(question) { return explicit }
        let now = Date()
        return state.flow.request(question, review: space.taskTriage(confidential: confidential, now: now),
                                  records: space.operationalRecords(confidential: confidential, now: now), now: now)
    }

    private func replyLocalTaskFollowup(_ request: LocalTaskFollowup.Request, question: String) {
        guard var state = localTaskNavigation, localTaskScopeValid(state), let space = workspace else {
            localTaskNavigation = nil
            chat.localReply(question, "Контекст задач изменился или истёк. Напиши «Покажи задачи», и я сверю актуальный список на Mac. Ничего не отправлено модели.")
            return
        }
        let now = Date()
        let reply = state.flow.reply(request, review: space.taskTriage(confidential: confidential, now: now),
                                    records: space.operationalRecords(confidential: confidential, now: now), now: now)
        localTaskNavigation = state
        chat.localReply(question, reply)
    }

    private func localTaskWriteStatus(_ input: String) -> Bool {
        guard TaskWriteFollowup.isQuestion(input), let previous = chat.exchanges.last,
              previous.localOperation, !previous.archivedLocalOnly else { return false }
        return previous.prompt == "Команда задачи (не выполнена)" || SimpleTaskCommand.matches(previous.prompt)
    }

    private func replyTaskWriteStatus(_ question: String) {
        guard let previous = chat.exchanges.last, let workspace else {
            chat.localReply(question, "Локальная база сейчас недоступна. Ни сохранение, ни его отсутствие не подтверждены.")
            return
        }
        if let receipt = previous.receipt, receipt.verb == .createTask, receipt.delivery != .queued,
           let current = workspace.operationalRecords(confidential: confidential).first(where: { $0.id == receipt.target }),
           let data = current.current, data.isTask {
            chat.localReply(question, "Задача уже сохранена и видна в MAIN: «" + data.text + "» · " + Intent.reference(current) + ". Повторно не добавлял.")
            return
        }
        if previous.receipt?.delivery == .queued {
            chat.localReply(question, "Предыдущая операция в очереди; сохранение ещё не подтверждено. Повторно не добавлял.")
            return
        }
        let preference = workspace.autoCreateSimpleTasks ? "Автосохранение включено." : "Автосохранение выключено в настройках задач; доступно подтверждение перед записью."
        chat.localReply(question, "Предыдущая команда не получила подтверждения сохранения. " + preference +
                        " Уточни одну задачу и срок (например, «Добавь задачу проверить чертёж до завтра»). Повторно ничего не добавлял.")
    }

    var fileIssue: AttachmentIssue? {
        guard !chat.attachments.isEmpty else { return nil }
        if let issue = chat.attachmentIssue { return issue }
        let question = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return nil }
        var check = conversation
        guard !AgentRemoteChatCommand.matches(question), !AgentImageChatCommand.matches(question), !usesAgentChat(question), !AgentServiceWriteIngress.matchesCompletion(question), AgentServiceReadRequest.parse(question) == nil, AppCapabilitiesQuery.match(question) == nil, !AttentionDigest.matches(question), !AgentProjectReadIntent.matches(question), !AgentProjectReadIntent.matchesFile(question), !AgentMissionRequest.matches(question), MainRouteCommand.match(question) == nil, !ThoughtCaptureCommand.matches(question), !localTaskWriteStatus(question), localTaskFollowupRequest(question) == nil, !Intent.commandHelpMatches(question), PersonalContext.memoryAccessQuery(question) == nil, LocalTaskQuery.match(question) == nil, !TodoistCommand.matches(question), !CalendarChatRequest.matches(question), ChatHistoryCommand.match(question) == nil, !SimpleTaskCommand.matches(question), VoiceRateCommand.rate(question, current: voice.speed) == nil, !DayBrief.isRequest(question), ActionRequest.classify(question) == nil, !TaskTriage.isRequest(question), !GoalReview.isRequest(question),
              ModuleReviewQuery.match(question) == nil, !WeekReview.isRequest(question),
              !Dialogue.statusQuery(question), PersonalContext.exactQuery(question) == nil,
              !PersonalContext.explicitRecall(question), PersonalContext.candidateQuery(question) == nil,
              mode == .local || !Conversation.blocksRemote(question),
              case .chat = check.interpret(question, records: workspace?.operationalRecords(confidential: confidential) ?? [], confidential: confidential)
        else { return .command }
        return nil
    }

    var canSubmit: Bool {
        guard !locked, !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              chat.draft.count <= 4000 else { return false }
        if chat.reviewedContextDraft != nil { return chat.canSend && !confidential && !inLab && chat.attachments.isEmpty }
        if !chat.attachments.isEmpty { return chat.canSend && fileIssue == nil }
        if AgentRemoteChatCommand.matches(chat.draft) || AgentImageChatCommand.matches(chat.draft) || usesAgentChat(chat.draft) || AgentServiceWriteIngress.matchesCompletion(chat.draft) || AgentServiceReadRequest.parse(chat.draft) != nil || AppCapabilitiesQuery.match(chat.draft) != nil || AttentionDigest.matches(chat.draft) || AgentProjectReadIntent.matches(chat.draft) || AgentProjectReadIntent.matchesFile(chat.draft) || AgentMissionRequest.matches(chat.draft) || MainRouteCommand.match(chat.draft) != nil || ThoughtCaptureCommand.matches(chat.draft) || localTaskWriteStatus(chat.draft) || localTaskFollowupRequest(chat.draft) != nil || Intent.commandHelpMatches(chat.draft) || PersonalContext.memoryAccessQuery(chat.draft) != nil || LocalTaskQuery.match(chat.draft) != nil || LocalTaskQuery.recommendation(chat.draft) != nil || TodoistCommand.matches(chat.draft) || CalendarChatRequest.matches(chat.draft) || ChatHistoryCommand.match(chat.draft) != nil || SimpleTaskCommand.matches(chat.draft) || VoiceRateCommand.rate(chat.draft, current: voice.speed) != nil || DayBrief.isRequest(chat.draft) || TaskTriage.isRequest(chat.draft) || GoalReview.isRequest(chat.draft) || ModuleReviewQuery.match(chat.draft) != nil || WeekReview.isRequest(chat.draft) || Dialogue.statusQuery(chat.draft) || PersonalContext.exactQuery(chat.draft) != nil ||
            PersonalContext.explicitRecall(chat.draft) || PersonalContext.candidateQuery(chat.draft) != nil || ActionRequest.classify(chat.draft) != nil { return !chat.streaming }
        if chat.canSend { return true }
        var check = conversation
        if case .chat = check.interpret(chat.draft, records: workspace?.operationalRecords(confidential: confidential) ?? [], confidential: confidential) { return false }
        return true
    }

    private func appCapabilityReply(_ query: AppCapabilitiesQuery) -> String {
        if query == .models {
            let selected = chat.provider.capabilities.model
            let localStates = LocalProvider.Model.allCases.map { model in
                model.title + (local.catalogReachable ? (local.installed.contains(model) ? " · установлена" : " · не найдена в проверенном каталоге") : " · каталог не проверен")
            }
            return (["Выбранная модель MAIN: " + selected,
                     "Gemini: " + GeminiProbe.Model.allCases.map(\.title).joined(separator: ", ") + " (доступ зависит от аккаунта и тарифа).",
                     "ChatGPT: модели доступной регистрации.",
                     "OpenRouter: только бесплатные модели из проверенного каталога; выбранная " + openRouter.selectedModelID + ".",
                     "Локальные модели:"] + localStates + ["Это каталог MAIN, а не актуальный мировой рейтинг моделей."]).joined(separator: "\n")
        }
        let taskAccess = workspace?.grants.tasks == true
        let memoryAccess = workspace?.grants.memory == true
        var lines = ["Я работаю через инструменты приложения MAIN, а не напрямую через файлы или системную базу."]
        if query != .files {
            lines.append(taskAccess ? "Могу читать доступные локальные задачи и рекомендовать первую: «Просмотри задачи и посоветуй с чего начать». Могу создавать локальные задачи, менять название и срок, завершать задачи и создавать проект через поручение. Изменения проверяет MAIN. Например: «Создай проект Керамика» или «Создай проект Керамика и разбей его на задачи». Точные записи готовятся локально, а план предложит выбранная доступная модель после отдельного согласия на обезличенную цель. Для локального агентного цикла — «Автопилот: …» или «Спланируй мой день»." : "Доступ к задачам сейчас недоступен или выключен в разрешениях MAIN.")
            if query == .application {
                lines.append(memoryAccess ? "Доступна локальная память по разрешённым категориям, проекты, план и сводки." : "Чтение и запись памяти сейчас ограничены.")
                if !confidential && !inLab && mode != .demo {
                    lines.append("Могу прочитать подключённые Gmail, Todoist и выбранные календари после выдачи постоянного разрешения: /gmail, /todoist, /calendar. Запись во внешние сервисы пока выполняется через отдельные поддерживаемые команды.")
                }
            }
        }
        if query == .files || query == .application || query == .tasks {
            lines.append("Файлы могу получить только через явное вложение или выбор текстового файла в проекте. Нет произвольного доступа к диску, системным командам или редактированию исходных файлов.")
        }
        if confidential { lines.append("Сейчас включён конфиденциальный режим; внешние сервисы отключены.") }
        lines.append("Никаких запросов модели или изменений для этой справки не выполнялось.")
        return lines.joined(separator: "\n")
    }

    func submit() { submit(allowDayRoute: true) }

    private func submit(allowDayRoute: Bool, allowWebRoute: Bool = true) {
        guard canSubmit else { return }
        // A reviewed handoff is one plain message, never an action, agent
        // command, fresh memory search, automatic route, or extraction.
        if chat.reviewedContextDraft != nil {
            if mode == .gemini {
                do { let prepared = try chat.prepareGemini(); try chat.approveGemini(prepared) }
                catch { chat.discardReviewedContext(); actionMessage = Failure.safe(error).message; return }
            }
            sendQuestion(.empty)
            return
        }
        let draft = chat.draft
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // This is a local read and recommendation, not an external-agent
        // goal. Reserve it before general agent/model routing even when the
        // provider is unavailable or the task permission has been revoked.
        if chat.attachments.isEmpty, let query = LocalTaskQuery.recommendation(question) {
            voice.willSubmit(question)
            conversation = Conversation()
            localTaskNavigation = nil
            guard mode != .demo, let space = workspace else {
                chat.localReply(question, "Задачи MAIN сейчас недоступны. Это не означает, что задач нет. Ничего не отправлено модели.")
                return
            }
            let now = Date(), review = space.taskTriage(confidential: confidential, now: now)
            let list = query.answer(review, now: now)
            let rows = Array(query.rows(in: review, now: now).prefix(30))
            guard review.available, !rows.isEmpty else { chat.localReply(question, list); return }
            beginLocalTaskScope(rows, space: space, now: now)
            guard var state = localTaskNavigation, localTaskScopeValid(state) else { chat.localReply(question, list); return }
            let advice = state.flow.reply(.recommend, review: review, records: space.operationalRecords(confidential: confidential, now: now), now: now)
            localTaskNavigation = state
            chat.localReply(question, list + "\n\n" + advice)
            return
        }
        if chat.attachments.isEmpty, AttentionDigest.matches(question) {
            voice.willSubmit(question)
            localTaskNavigation = nil
            guard let space = workspace, !space.networked, !confidential, !inLab, mode != .demo else {
                chat.localReply(question, "Локальное наблюдение недоступно в этом режиме. Запрос модели не выполнялся.")
                return
            }
            let dialogue = chat.conversationID
            let profile = space.navigationIdentity
            let version = space.generation
            perform { [self] in
                @MainActor func current() -> Bool {
                    self.workspace === space && space.navigationIdentity == profile &&
                    space.generation == version && chat.conversationID == dialogue && !confidential && !inLab && !Task.isCancelled
                }
                guard current() else { return }
                do {
                    if AttentionDigest.requestsRefresh(question) {
                        _ = try await space.refreshLocalObservation(confidential: false)
                    }
                    guard current() else { return }
                    let page = try await space.localObservationPage(confidential: false)
                    guard current(), space.localObservationCurrent(page, confidential: false) else { return }
                    chat.localReply(question, AttentionDigest.render(status: page.status.health, pending: page.pending.count, assessment: page.attention))
                } catch {
                    guard current() else { return }
                    chat.localReply(question, "Не удалось обновить локальное наблюдение. Проверь разрешение источника. Никаких запросов модели.")
                }
            }
            return
        }
        if chat.attachments.isEmpty, AgentProjectReadIntent.matchesFile(question), !usesAgentChat(question) {
            voice.willSubmit(question)
            localTaskNavigation = nil
            guard let selection = AgentProjectReadIntent.file(question) else {
                chat.localReply("Просмотр файла", "Укажи импортированную копию: «Покажи файл «README.md» проекта «Название» страница 1». Ничего модели не отправлено.")
                return
            }
            guard let space = workspace, !space.networked, !confidential, !inLab, mode != .demo,
                  let result = try? space.agentChatRead(.projectFile(selection), confidential: false) else {
                chat.localReply("Просмотр файла", "Включи локальное чтение проектов. Произвольные файлы диска недоступны. Запрос модели не отправлен.")
                return
            }
            chat.localReply(question, result.lines.joined(separator: "\n") + "\nТолько Mac, без передачи модели.")
            return
        }
        if chat.attachments.isEmpty, AgentProjectReadIntent.matches(question), !usesAgentChat(question) {
            voice.willSubmit(question)
            localTaskNavigation = nil
            guard let title = AgentProjectReadIntent.title(question) else {
                chat.localReply("Просмотр проекта", "Укажи одно точное название в кавычках: «Покажи проект «Название»». Ничего модели не отправлено.")
                return
            }
            guard let space = workspace, !space.networked, !confidential, !inLab, mode != .demo,
                  let result = try? space.agentChatRead(.project(title), confidential: false) else {
                chat.localReply("Просмотр проекта", "Включи локальное чтение проектов в настройках агента. Запрос модели не отправлен.")
                return
            }
            chat.localReply(question, result.lines.joined(separator: "\n") + "\nТолько Mac, без передачи модели.")
            return
        }
        if allowWebRoute, chat.attachments.isEmpty,
           cloudWebSearch.start(self, question: question, ordinary: { [weak self] in
               self?.submit(allowDayRoute: true, allowWebRoute: false)
           }) { return }
        if chat.attachments.isEmpty, let query = AppCapabilitiesQuery.match(question) {
            voice.willSubmit(question)
            localTaskNavigation = nil
            chat.localReply(question, appCapabilityReply(query))
            return
        }
        if chat.attachments.isEmpty, AgentRemoteChatCommand.matches(question) {
            prepareRemoteAgentChat(question)
            return
        }
        if chat.attachments.isEmpty, AgentImageChatCommand.matches(question) {
            guard workspace != nil, !confidential, !inLab, mode != .demo,
                  let request = AgentImageChatCommand.parse(question) else {
                chat.localReply("Изображение", "Уточни описание без секретов; локальное или Cloudflare. Запрос не отправлен."); return
            }
            voice.stop(); voice.clearPreview(); chat.draft = ""
            imagePrompt = request.prompt
            if request.cloud { cloudflareImageOpen = true } else { localImageOpen = true }
            return
        }
        if allowDayRoute, mode == .cloud || mode == .gemini, !question.hasPrefix("/"),
           let command = AgentChatCommand.parse(question, armed: true), command.goal == question,
           !command.executeRequested, command.requestedServices.isSubset(of: ["calendar"]),
           command.wantsDayContext || Conversation.isAgendaQuery(question, todayOnly: true),
           cloudDay.start(self, question: question, reserved: true, ordinary: {}) { return }
        if chat.attachments.isEmpty, usesAgentChat(question) {
            guard let command = AgentChatCommand.parse(question, armed: agentChatEnabled || followsAgentChat(question)) else {
                chat.localReply("Поручение MAIN", "Уточни цель без паролей и лишних данных. Запрос модели не отправлен."); return
            }
            startAgentChat(command)
            return
        }
        if chat.attachments.isEmpty, AgentMissionRequest.matches(question) {
            guard let workspace, !workspace.networked, !confidential, !inLab, mode != .demo,
                  let request = AgentMissionRequest.parse(question) else {
                actionMessage = "Поручение недоступно или нужно уточнение. Ничего не отправлено модели."
                return
            }
            voice.stop(); voice.clearPreview(); chat.draft = ""
            localTaskNavigation = nil; conversation = Conversation()
            agentMissionRequest = request
            return
        }
        if chat.attachments.isEmpty, AgentServiceWriteIngress.matchesCompletion(question) {
            guard let workspace, !workspace.networked, !confidential, !inLab, mode != .demo,
                  let request = AgentServiceWriteRequest.parse(question), request.kind == .todoistComplete else {
                chat.localReply("Команда Todoist", "Уточни одну задачу: «Заверши задачу в Todoist: название». Запись не выполнялась."); return
            }
            voice.stop(); voice.clearPreview(); chat.draft = ""
            localTaskNavigation = nil; conversation = Conversation()
            agentServiceWriteRequest = request
            return
        }
        if chat.attachments.isEmpty, let request = AgentServiceReadRequest.parse(question) {
            guard let workspace, !workspace.networked, !confidential, !inLab, mode != .demo else {
                actionMessage = "Чтение сервисов недоступно в текущем режиме. Ничего не отправлено."; return
            }
            voice.stop(); voice.clearPreview(); chat.draft = ""
            localTaskNavigation = nil; conversation = Conversation()
            agentServiceReadRequest = request
            return
        }
        if chat.attachments.isEmpty, let route = MainRouteCommand.match(question) {
            guard workspace != nil else { actionMessage = "Локальный профиль недоступен."; return }
            if [.gmail, .calendar, .drive, .serviceWrite].contains(route) && (confidential || inLab || mode == .demo) {
                actionMessage = "Сервис недоступен в текущем режиме. Ничего не отправлено."; return
            }
            voice.stop(); voice.clearPreview(); chat.draft = ""
            localTaskNavigation = nil; conversation = Conversation()
            switch route {
            case .gmail: gmailDirectOpen = true
            case .calendar: calendarDirectOpen = true
            case .drive: driveMetadataOpen = true
            case .serviceWrite: agentServiceWriteRequest = .init(kind: .todoistCreate)
            case .today: openLibrary(.today)
            case .projects: openLibrary(.projects)
            case .automations: openLibrary(.automations)
            }
            return
        }
        if chat.attachments.isEmpty, ThoughtCaptureCommand.matches(question) {
            guard workspace != nil, let request = ThoughtCaptureCommand.request(question) else {
                actionMessage = "Откройте инбокс командой /мысль или уточните одну мысль. Ничего не отправлено."
                return
            }
            voice.stop(); voice.clearPreview(); chat.draft = ""
            localTaskNavigation = nil; conversation = Conversation()
            thoughtInboxRequest = request
            return
        }
        // The help command is interface navigation, not a message. The
        // question-mark button invokes the same sheet without touching draft.
        if chat.attachments.isEmpty, Intent.commandHelpMatches(question) {
            chat.draft = ""
            voice.clearPreview()
            showCommandHelp()
            return
        }
        if chat.attachments.isEmpty, localTaskWriteStatus(question) {
            localTaskNavigation = nil
            voice.willSubmit(question)
            replyTaskWriteStatus(question)
            return
        }
        // A follow-up refers only to the active local list. Other explicit
        // operations and ordinary conversation end that scope immediately.
        if chat.attachments.isEmpty, LocalTaskQuery.match(question) == nil, !TaskTriage.isRequest(question),
           !CalendarChatRequest.matches(question), !TodoistCommand.matches(question), !SimpleTaskCommand.matches(question),
           PersonalContext.memoryAccessQuery(question) == nil, ChatHistoryCommand.match(question) == nil,
           let follow = localTaskFollowupRequest(question) {
            voice.willSubmit(question)
            replyLocalTaskFollowup(follow, question: question)
            return
        }
        localTaskNavigation = nil
        // Treat calendar commands as local navigation to a typed review. No
        // calendar access/write is possible here; malformed commands also stay local.
        if chat.attachments.isEmpty, CalendarChatRequest.matches(question) {
            voice.stop()
            voice.clearPreview()
            conversation = Conversation()
            guard !confidential, !inLab, mode != .demo, workspace != nil, calendarChatDraft == nil else {
                chat.localReply("Команда календаря", "Календарь недоступен в текущем режиме. Ничего не отправлено и не записано.")
                return
            }
            guard let request = CalendarChatRequest.parse(question) else {
                chat.localReply("Команда календаря", CalendarChatRequest.instruction)
                return
            }
            chat.localReply(question, "Открыт черновик события. Выберите календарь, проверьте дату и время и подтвердите создание. Пока ничего не записано.")
            calendarChatDraft = request
            return
        }
        if chat.attachments.isEmpty, TodoistCommand.matches(question), TodoistCommand.title(question) == nil {
            // A malformed command can contain pasted credentials: do not
            // echo its text into a transcript, TTS, memory or provider.
            chat.localReply("Команда Todoist (не отправлена)",
                            "Не удалось выделить одну безопасную задачу без срока. Используйте «Добавь задачу в Todoist: проверить макет». Ничего не отправлено.")
            return
        }
        if chat.attachments.isEmpty, !TodoistCommand.matches(question), SimpleTaskCommand.matches(question), SimpleTaskCommand.draft(question) == nil {
            voice.stop(); voice.clearPreview()
            chat.localReply("Команда задачи (не выполнена)", SimpleTaskCommand.clarification)
            return
        }
        voice.willSubmit(question)
        if chat.attachments.isEmpty, TodoistCommand.matches(question) {
            submitTodoist(question, draft: draft)
            return
        }
        if chat.attachments.isEmpty, let query = LocalTaskQuery.match(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Задачи MAIN сейчас недоступны. Это не означает, что задач нет. Ничего не отправлено модели.")
                return
            }
            let now = Date(), review = workspace.taskTriage(confidential: confidential, now: now)
            beginLocalTaskScope(Array(query.rows(in: review, now: now).prefix(30)), space: workspace, now: now)
            chat.localReply(question, query.answer(review, now: now))
            return
        }
        if chat.attachments.isEmpty, let query = PersonalContext.memoryAccessQuery(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace, workspace.grants.memory else {
                chat.localReply(question, "Локальная память сейчас недоступна. Это не означает, что записей нет. Ничего не отправлено модели.")
                return
            }
            let reply = workspace.localDisplayMemory(query, mode: mode, confidential: confidential)
            chat.localReply(question, reply.answer, sources: reply.sources)
            return
        }
        if chat.attachments.isEmpty, let command = ChatHistoryCommand.match(question) {
            switch command {
            case .copy:
                let transcript = chat.transcript
                guard !transcript.isEmpty else { chat.localReply(question, "Пока нет сообщений для копирования."); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(transcript, forType: .string)
                chat.localReply(question, "Текущий чат скопирован в буфер обмена, с разделением реплик.")
            case .status:
                if confidential { chat.localReply(question, "Приватный чат не записывается в архив."); return }
                guard let space = workspace else { chat.localReply(question, "Локальный архив недоступен."); return }
                let exists = space.history(for: chat, confidential: false).contains { $0.id == chat.conversationID }
                let enabled = space.autoArchiveChat ? "Автосохранение включено." : "Автосохранение выключено."
                chat.localReply(question, enabled + (exists ? " Этот чат есть в левой панели." : " Пока архивной записи нет. Обычная завершённая переписка сохраняется, приватные и защищённые ответы не добавляются."))
            }
            return
        }
        if chat.attachments.isEmpty, let rate = VoiceRateCommand.rate(question, current: voice.speed) {
            voice.speed = rate
            chat.localReply(question, "Скорость речи · " + String(Int((rate * 100).rounded())) + "%.")
            return
        }
        if DayBrief.isRequest(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Сводка дня недоступна в демонстрационном режиме. Запрос модели не отправлен."); return
            }
            chat.localReply(question, workspace.dayBrief(confidential: confidential).text)
            return
        }
        if TaskTriage.isRequest(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Разбор задач недоступен в демонстрационном режиме. Запрос модели не отправлен.")
                return
            }
            let now = Date(), review = workspace.taskTriage(confidential: confidential, now: now)
            beginLocalTaskScope(Array(review.items.prefix(12)), space: workspace, now: now)
            chat.localReply(question, review.text)
            return
        }
        if GoalReview.isRequest(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Сводка целей недоступна в демонстрационном режиме. Запрос модели не отправлен.")
                return
            }
            chat.localReply(question, workspace.goalReview(confidential: confidential).text)
            return
        }
        if let query = ModuleReviewQuery.match(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Локальная сводка недоступна в демонстрационном режиме. Запрос модели не отправлен.")
                return
            }
            chat.localReply(question, query.text(workspace.moduleReview(confidential: confidential)))
            return
        }
        if WeekReview.isRequest(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Недельная сводка недоступна в демонстрационном режиме. Запрос модели не отправлен.")
                return
            }
            chat.localReply(question, workspace.weekReview(confidential: confidential).text)
            return
        }
        if let query = PersonalContext.candidateQuery(question) {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Поиск карточек недоступен. Запрос модели не отправлен."); return
            }
            let reply = workspace.localDisplayMemory(.browse(query), mode: mode, confidential: confidential)
            chat.localReply(question, reply.answer, sources: reply.sources)
            return
        }
        if Dialogue.statusQuery(question) {
            if conversation.hasAppointmentDraft {
                chat.localReply(question, "Это ещё черновик события. Уточняем параметры, после чего MAIN предложит сохранение. Ничего пока не записано.")
                return
            }
            // Journal lookups work even with a disconnected model. Do not
            // refresh external state or let an ambiguous status become a write.
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Локальный журнал недоступен. Исполнение не подтверждено.")
                return
            }
            chat.localReply(question, OperationStatus.reply(question, journal: workspace.journal,
                pending: Set(workspace.queue.map(\.id))))
            return
        }
        if let name = PersonalContext.exactQuery(question) {
            guard mode != .demo, let workspace else {
                chat.localReply(question, "Сверка записи недоступна."); return
            }
            let reply = workspace.localDisplayMemory(.exact(name), mode: mode, confidential: confidential)
            chat.localReply(question, reply.answer, sources: reply.sources)
            return
        }
        let recall = PersonalContext.explicitRecall(question)
        if recall {
            conversation = Conversation()
            guard mode != .demo, let workspace else {
                chat.localReply(question, PersonalContext.unconfirmedRecall); return
            }
            let reply = workspace.localDisplayMemory(.recall(question), mode: mode, confidential: confidential)
            chat.localReply(question, reply.answer, sources: reply.sources)
            return
        }
        if chat.attachments.isEmpty, mode != .demo, !inLab, let space = workspace,
           space.autoCreateSimpleTasks, SimpleTaskCommand.draft(question) != nil {
            do {
                if let receipt = try space.autoCreateSimpleTask(question, confidential: confidential) {
                    chat.invalidatePersonalContext(preserveTaskReceipts: true)
                    let saved = space.record(receipt.target)
                    conversation.committed(saved, confidential: confidential)
                    let title = saved?.current?.text ?? "Задача"
                    let deadline = saved?.current?.due.map { " · срок " + Intent.dateText($0) } ?? ""
                    chat.localReply(question, "Сохранено только на Mac · " + title + deadline, receipt: receipt)
                    return
                }
            } catch {
                chat.localReply(question, Client.describe(error) + " Ничего не добавлено.")
                return
            }
        }
        if NaturalFactRequest.matches(question), mode != .demo, let space = workspace, space.autoRememberOrdinary {
            do {
                if let receipt = try space.autoRememberExplicit(question, confidential: confidential) {
                    conversation = Conversation()
                    chat.invalidatePersonalContext(preserveTaskReceipts: true)
                    chat.localReply(question, "Запомнено только на Mac · точная фраза владельца.", receipt: receipt)
                    return
                }
            } catch {
                chat.localReply(question, Client.describe(error) + " Ничего не записано.")
                return
            }
        }
        if let action = ActionRequest.classify(question), action.kind == .clarify {
            chat.localReply(question, ActionResolver.clarification)
            return
        }
        let records = workspace?.operationalRecords(confidential: confidential) ?? []
        let autoEligible = workspace?.autoRememberOrdinary == true && !confidential && AutomaticMemory.candidate(question) != nil
        if chat.attachments.isEmpty, !conversation.hasAppointmentDraft, !autoEligible, !SimpleTaskCommand.matches(question), Intent.spokenPlan(question, deviceOnly: confidential) == nil,
           CandidateReader.likely(question), mode != .demo, !mode.isolatedCloud, chat.canSend, workspace != nil {
            extractProposal()
            return
        }
        let intent: Intent
        if let simple = SimpleTaskCommand.draft(question) {
            var d = simple
            if !confidential { d.sensitivity = .ordinary }
            intent = .propose(.init(.createTask, data: d, origin: .dialogue))
        } else { intent = conversation.interpret(question, records: records, confidential: confidential) }
        switch intent {
        case .chat:
            let action = ActionRequest.classify(question)
            // A task verb inside a continuation may describe the draft.
            // These requests already allow interpretation of the current
            // message alone. Local memory and other reserved commands do not.
            let taskInterpretation = action.map { $0.kind != .remember && $0.kind != .clarify } ?? false
            if allowDayRoute, mode == .cloud || mode == .gemini,
               taskInterpretation || !Conversation.blocksRemote(question),
               CloudDayPlanner.accepts(question),
               cloudDay.start(self, question: question, reserved: false,
                              ordinary: { [weak self] in self?.submit(allowDayRoute: false, allowWebRoute: false) }) { return }
            if let action {
                interpretAction(action)
                return
            }
            guard !confidential || mode == .local else { return }
            if mode == .gemini {
                do {
                    let prepared = try chat.prepareGemini()
                    // An explicit Send/Return authorizes the exact prepared
                    // payload in the consented session. Only the eye button
                    // opens the review sheet; legacy review preferences do not.
                    try chat.approveGemini(prepared)
                    sendQuestion(.empty)
                }
                catch { problem = .safe(error); actionMessage = Failure.safe(error).message }
                return
            }
            if mode == .openrouter {
                guard chat.attachments.isEmpty else { return }
                // Owner's explicit Send in a selected, connected free mode.
                // No retrieval or extraction of personal memory to OpenRouter.
                sendQuestion(.empty)
                return
            }
            if !chat.attachments.isEmpty { sendQuestion(.empty); return }
            if let workspace, mode != .demo {
                let provider = chat.provider, route = mode, shield = confidential
                let account = provider as? PlanProvider
                let audience = account?.audience, session = account?.sessionID
                busy = true
                // Esc must also cancel the pending send while the workspace refreshes.
                extraction = Task {
                    defer { extraction = nil; busy = false; searching = false }
                    guard !Task.isCancelled else { return }
                    let before = workspace.generation
                    if workspace.connected { await workspace.sync() }
                    if workspace.generation != before { chat.invalidatePersonalContext() }
                    @MainActor func current() -> Bool {
                        !Task.isCancelled && self.workspace === workspace && chat.provider === provider &&
                        mode == route && confidential == shield && chat.draft == draft &&
                        account?.audience == audience && account?.sessionID == session && chat.canSend
                    }
                    guard current() else { return }
                    if route == .local, !shield, !inLab, !workspace.networked, chat.provider === local {
                        let dialogue = chat.conversationID
                        let selected = local.model
                        let version = workspace.generation
                        let web = IntelligenceSearch(current: {
                            current() && !self.workPairOpen && !self.panel.editing && !self.integrations.busy
                        }, confirm: { preview in
                            let alert = NSAlert()
                            alert.messageText = "Отправить один публичный запрос?"
                            alert.informativeText = preview.mode.title + " · без оплаты, один запрос. Результаты получит локальная модель в этом чате. Проверь текст на личные данные.\n\n" + preview.query.text
                            alert.addButton(withTitle: "Отмена")
                            alert.addButton(withTitle: "Искать")
                            return alert.runModal() == .alertSecondButtonReturn
                        })
                        let loop = Intelligence(space: workspace, local: local, chatID: dialogue,
                            registry: modelProviderRegistry, search: web, appActions: true, confirmResume: { goal in
                            let alert = NSAlert()
                            alert.messageText = "Продолжить поручение из другого чата?"
                            alert.informativeText = goal
                            alert.addButton(withTitle: "Отмена")
                            alert.addButton(withTitle: "Продолжить")
                            return alert.runModal() == .alertSecondButtonReturn
                        }, current: {
                            current() && self.chat.conversationID == dialogue && !self.inLab &&
                            self.local.model == selected && workspace.generation == version
                        })
                        let prior = chat.exchanges.last
                        let context = prior?.state == .complete && prior?.withheld == false &&
                            prior?.archivedLocalOnly == false && prior?.attachments.isEmpty == true ? prior?.prompt ?? "" : ""
                        do {
                            if let result = try await loop.respond(question, previous: context, exercise: prior?.studyExercise) {
                                guard current(), chat.conversationID == dialogue else { return }
                                if let request = result.request {
                                    try performIntelligence(request, question: question, space: workspace,
                                                            current: { current() && self.chat.conversationID == dialogue &&
                                                                workspace.generation == version && !self.inLab })
                                } else {
                                    chat.localReply(question, result.text, exercise: result.exercise)
                                }
                                return
                            }
                        } catch {
                            guard !Task.isCancelled, self.workspace === workspace, chat.conversationID == dialogue,
                                  !confidential, chat.draft == draft else { return }
                            chat.localReply(question, "Не удалось проверить результат. " + Failure.safe(error).message)
                            return
                        }
                    }
                    guard current() else { return }
                    let eligible = workspace.hasIndexableEvidence(question, mode: route, audience: audience)
                    searching = eligible
                    let vectors = eligible ? await Runtime.shared.prepareSearch() : false
                    guard current(), let context = await workspace.evidence(question, mode: route,
                        audience: audience, session: session, useVectors: vectors, isCurrent: {
                            current() && (!vectors || Runtime.shared.running)
                        }), current() else { return }
                    sendQuestion(context)
                }
            } else { sendQuestion(.empty) }
        case .reply(let answer):
            var prefix = workspace?.connected == true ? "" : "Локальные данные могут быть неполными.\n"
            if let count = workspace?.queue.count, count > 0 { prefix += "В очереди изменений — \(count).\n" }
            chat.localReply(question, prefix + answer)
        case .propose(let operation):
            guard let workspace else { chat.localReply(question, DomainError.storage.title); return }
            do {
                try workspace.propose(operation)
                pendingPrompt = question
                confirming = true
            } catch { chat.localReply(question, Client.describe(error)) }
        }
    }

    private func submitTodoist(_ question: String, draft: String) {
        guard !confidential, !inLab, mode != .demo, let space = workspace, !busy else {
            chat.localReply(question, "Запись в Todoist недоступна в текущем режиме. Ничего не отправлено.")
            return
        }
        let provider = chat.provider, route = mode, conversationID = chat.conversationID
        let account = provider as? PlanProvider, gemini = provider as? GeminiChatProvider
        let session = account?.sessionID ?? gemini?.sessionID
        let audience = account?.audience, selectedModel = provider.capabilities.model
        func current() -> Bool {
            workspace === space && chat.conversationID == conversationID && chat.provider === provider &&
            mode == route && !confidential && !inLab && chat.draft == draft && chat.attachments.isEmpty &&
            account?.audience == audience && (account?.sessionID ?? gemini?.sessionID) == session &&
            provider.capabilities.model == selectedModel
        }
        conversation = Conversation()
        busy = true
        extraction = Task {
            defer { extraction = nil; busy = false }
            guard !Task.isCancelled, current() else { return }
            let answer = await TodoistChatWrite.perform(question, namespace: profileNamespace)
            // Even when Esc cancelled the transfer, the service may already
            // have accepted it. Do not lose the service's outcome or imply
            // definite failure. Never retry a potentially accepted write.
            if current() {
                chat.localReply(question, answer)
            } else {
                actionMessage = "Результат операции Todoist в другом диалоге не показан. Проверьте Todoist перед повтором."
            }
        }
    }

    private func interpretAction(_ action: ActionRequest) {
        let prompt = chat.draft
        guard chat.attachments.isEmpty, action.kind != .clarify else {
            chat.localReply(prompt, ActionResolver.clarification); return
        }
        guard !inLab, mode != .demo, let space = workspace else {
            chat.localReply(prompt, "Локальные действия сейчас недоступны. Ничего не изменено."); return
        }
        if action.kind == .remember && mode != .local {
            // An explicit memory command can contain personal information.
            // Keep it local even when a cloud model is selected.
            conversation = Conversation()
            switch ActionResolver.localMemory(action) {
            case .propose(let operation):
                do {
                    try space.propose(operation)
                    pendingPrompt = prompt
                    confirming = true
                } catch { chat.localReply(prompt, Client.describe(error)) }
            case .reply(let answer): chat.localReply(prompt, answer)
            case .chat: chat.localReply(prompt, ActionResolver.clarification)
            }
            return
        }
        guard !confidential || mode == .local else {
            chat.localReply(prompt, "Конфиденциальное поручение не отправлено. Уточни его локально."); return
        }
        if mode == .openrouter {
            chat.localReply(prompt, "Для поручения с данными MAIN используй «Автопилот: …». Облачное предложение доступно по отдельной команде «Облачный агент: …» с проверкой цели. Запрос не отправлен.")
            return
        }
        guard chat.canSend else {
            chat.localReply(prompt, "Для свободной формулировки поручения нужна подключённая модель. Можно использовать точную местную команду из /помощь."); return
        }
        let provider = chat.provider, route = mode, shield = confidential
        let account = provider as? PlanProvider
        let gemini = provider as? GeminiChatProvider
        let session = account?.sessionID ?? gemini?.sessionID
        let audience = account?.audience, selectedModel = provider.capabilities.model
        let version = space.generation
        func current() -> Bool {
            !Task.isCancelled && workspace === space && space.generation == version &&
                chat.provider === provider && mode == route && confidential == shield &&
                chat.draft == prompt && chat.attachments.isEmpty && account?.audience == audience &&
                (account?.sessionID ?? gemini?.sessionID) == session &&
                provider.capabilities.model == selectedModel
        }
        conversation = Conversation()
        busy = true
        extraction = Task {
            defer { extraction = nil; busy = false }
            do {
                guard current() else { return }
                // Exactly one interpretation request, without surrounding
                // conversation, memory, or the task database.
                let raw = try await provider.proposeAction(action)
                guard current() else { return }
                switch ActionResolver.resolve(raw, request: action,
                        records: space.operationalRecords(confidential: shield), confidential: shield) {
                case .propose(let operation):
                    try space.propose(operation)
                    pendingPrompt = prompt
                    confirming = true
                case .reply(let answer): chat.localReply(prompt, answer)
                case .chat: chat.localReply(prompt, ActionResolver.clarification)
                }
            } catch {
                guard current() else { return }
                chat.localReply(prompt, Client.describe(error) + " Ничего не изменено.")
            }
        }
    }

    func extractProposal() {
        guard chat.reviewedContextDraft == nil else { return }
        guard !AgentRemoteChatCommand.matches(chat.draft), !AgentImageChatCommand.matches(chat.draft), !usesAgentChat(chat.draft), !AgentServiceWriteIngress.matchesCompletion(chat.draft), !localTaskWriteStatus(chat.draft), localTaskFollowupRequest(chat.draft) == nil, !SimpleTaskCommand.matches(chat.draft) else {
            actionMessage = "Это локальная команда MAIN; используй обычную отправку."; return
        }
        guard chat.attachments.isEmpty, chat.canSend, !locked, mode != .demo, !mode.isolatedCloud, !CandidateReader.readOnly(chat.draft), let workspace else { return }
        let prompt = chat.draft
        localTaskNavigation = nil
        let provider = chat.provider, route = mode, shield = confidential
        let account = provider as? PlanProvider
        let audience = account?.audience, session = account?.sessionID
        func current() -> Bool {
            !Task.isCancelled && self.workspace === workspace && chat.provider === provider &&
                mode == route && confidential == shield && chat.draft == prompt &&
                account?.audience == audience && account?.sessionID == session
        }
        conversation = Conversation()
        busy = true
        extraction = Task {
            defer { extraction = nil; busy = false }
            do {
                guard current() else { return }
                let op = try await CandidateReader.propose(prompt, using: provider, confidential: shield)
                guard current() else { return }
                if let op {
                    try workspace.propose(op)
                    pendingPrompt = prompt
                    confirming = true
                } else {
                    chat.localReply(prompt, "Модель не нашла однозначного предложения. Изменений нет.")
                }
            } catch {
                guard current() else { return }
                if let failure = error as? Failure {
                    chat.localReply(prompt, failure.message)
                    if mode == .cloud { fallback = failure.message }
                } else if error as? DomainError == .invalid {
                    chat.localReply(prompt, "Не удалось подтвердить точную цитату или параметры. Изменений нет. Уточните формулировку.")
                } else { chat.localReply(prompt, Client.describe(error)) }
            }
        }
    }

    func previewGeminiDraft() {
        guard !locked, fileIssue == nil, mode == .gemini, !confidential, !inLab, chat.canSend else { return }
        let question = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        var check = conversation
        guard !AgentRemoteChatCommand.matches(question), !AgentImageChatCommand.matches(question), !usesAgentChat(question), !AgentServiceWriteIngress.matchesCompletion(question), AgentServiceReadRequest.parse(question) == nil, AppCapabilitiesQuery.match(question) == nil, !AttentionDigest.matches(question), !AgentChatCommand.blocksIsolatedProjectRead(question), !AgentMissionRequest.matches(question), MainRouteCommand.match(question) == nil, !ThoughtCaptureCommand.matches(question), !localTaskWriteStatus(question), localTaskFollowupRequest(question) == nil, !SimpleTaskCommand.matches(question), PersonalContext.memoryAccessQuery(question) == nil, LocalTaskQuery.match(question) == nil, !TodoistCommand.matches(question), !Intent.commandHelpMatches(question), ActionRequest.classify(question) == nil, case .chat = check.interpret(question, records: workspace?.operationalRecords(confidential: confidential) ?? [], confidential: confidential) else {
            actionMessage = "Это локальная команда MAIN; она не отправляется Gemini."; return
        }
        do { geminiApproval = try chat.prepareGemini() }
        catch { actionMessage = Failure.safe(error).message }
    }

    func cancelGeminiApproval() {
        voice.cancelReview()
        gemini.cancelApproval(); geminiApproval = nil
    }

    func sendGeminiApproved(_ prepared: GeminiChatProvider.Prepared) {
        guard geminiApproval == prepared, mode == .gemini, !confidential, !inLab,
              !localTaskWriteStatus(chat.draft), localTaskFollowupRequest(chat.draft) == nil else {
            cancelGeminiApproval(); return
        }
        do {
            try chat.approveGemini(prepared)
            if voice.preview { voice.willSubmit(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)) }
            geminiApproval = nil
            localTaskNavigation = nil
            sendQuestion(.empty)
        } catch { cancelGeminiApproval(); actionMessage = Failure.safe(error).message }
    }

    private func sendQuestion(_ context: PersonalContext) {
        // Tool-only models may still be selected for an explicit structured
        // proposal, but a normal prompt must not spend any quota on them.
        if let router = chat.provider as? OpenRouterProvider, router.selectedModelSupportsChat == false {
            notice = OpenRouterProvider.unsupportedChatMessage
            voice.cancelReview()
            return
        }
        let session = chat.conversationID, selected = chat.provider, space = workspace
        let reviewed = chat.reviewedContextDraft != nil
        guard let request = chat.send(personal: context), let sentID = chat.exchanges.last?.id else {
            if reviewed { chat.discardReviewedContext(); actionMessage = "Контекст устарел или доступ изменился. Ничего не отправлено. Подготовьте его заново." }
            return
        }
        Task {
            await request.value
            guard chat.conversationID == session, chat.provider === selected,
                  let completed = chat.exchanges.first(where: { $0.id == sentID }) else { return }
            if mode == .cloud, chat.exchanges.last?.id == sentID, case let .failed(failure) = completed.state,
               [.offline, .quota, .expired, .restricted, .provider, .scope].contains(failure) { fallback = failure.message }
            if mode == .openrouter, chat.exchanges.last?.id == sentID, case let .failed(failure) = completed.state,
               [.offline, .quota, .expired, .restricted, .provider, .interrupted, .scope, .budget, .unsupported].contains(failure) {
                // Only the typed quota failure uses the provider's fixed,
                // sanitized diagnostic; no response body or key is displayed.
                let reason: String
                if failure == .quota, let diagnostic = openRouter.lastIssue, diagnostic.hasPrefix("OpenRouter: ") {
                    reason = String(diagnostic.dropFirst("OpenRouter: ".count))
                } else { reason = failure.message }
                if completed.answer.isEmpty, chat.draft == completed.prompt, chat.attachments.isEmpty {
                    switchFromOpenRouterToLocal(reason: reason)
                } else {
                    notice = "OpenRouter: " + reason + " Выбери локальную модель для продолжения."
                }
                return
            }
            if completed.state == .complete, let space, workspace === space {
                if mode != .demo && !completed.localOperation && completed.attachments.isEmpty && completed.contextCount == 0 {
                    do {
                        if try space.autoRemember(completed.prompt, confidential: confidential) {
                            chat.markAutomaticallyRemembered(sentID)
                        }
                    } catch { actionMessage = "Автопамять не сохранена: " + Client.describe(error) }
                }
                if !chat.streaming {
                    do { try space.autoArchive(chat, confidential: confidential) }
                    catch { archiveMessage = Client.describe(error); actionMessage = "Диалог не сохранён автоматически. Проверьте раздел истории." }
                }
            }
        }
    }

    /// Keep the pre-existing explicit review for remote/owner-offline database
    /// writes. The no-sheet action must never bypass this separate authority.
    func taskCompletionNeedsReview(_ displayed: Record, in space: Workspace) -> Bool {
        space.networked || (!space.connected && displayed.current?.sensitivity != .device)
    }

    @discardableResult
    func requestVisibleTaskCompletion(_ displayed: Record, in space: Workspace) async -> Bool {
        guard taskCompletionNeedsReview(displayed, in: space) else {
            return await changeVisibleTaskCompletion(displayed, in: space)
        }
        guard workspace === space, libraryOpen, panel.section == .tasks else { return false }
        guard !locked, !confirming, pendingPrompt == nil, !panel.editing, !integrations.busy else {
            panel.message = "Закончите текущую операцию."; return false
        }
        guard let live = space.record(displayed.id), live == displayed, var data = live.current,
              data.isTask, !space.isQueued(live.id), !confidential || data.sensitivity == .device else {
            panel.message = "Задача изменилась или недоступна."; return false
        }
        guard data.done || space.taskTriage(confidential: confidential).items.first(where: { $0.id == live.id })?.blocked != true
        else { panel.message = "Проверьте зависимость или связанный источник."; return false }
        panel.select(live)
        data.audience = nil
        data.done.toggle()
        panel.draft = data
        panel.propose(in: space)
        panel.draft = live.current ?? data
        return false // only staged; never report completion before review
    }

    /// Called only by the explicit task completion button in the task list,
    /// priority cards, or an already opened detail. No chat/agent route.
    @discardableResult
    func changeVisibleTaskCompletion(_ displayed: Record, in space: Workspace) async -> Bool {
        guard workspace === space, libraryOpen, panel.section == .tasks else { return false }
        guard !locked, !confirming, pendingPrompt == nil, !panel.editing, !integrations.busy else {
            panel.message = "Закончите текущую операцию."; return false
        }
        let profile = space.navigationIdentity
        let wasSelected = panel.current?.id == displayed.id
        do {
            let result = try await space.changeTaskCompletionFromOwnerClick(displayed, scope: profile,
                                                                            confidential: confidential)
            guard workspace === space else { return false }
            chat.invalidatePersonalContext()
            localTaskNavigation = nil
            guard libraryOpen, panel.section == .tasks else { return false }
            switch result {
            case .confirmed(let receipt):
                guard let saved = space.record(receipt.target), saved.revision == receipt.revision,
                      let done = saved.current?.done else {
                    panel.message = "Запись изменилась. Сверьте актуальный список."; return false
                }
                // Do not open a detail or change any list/triage filter. Only
                // refresh the same detail if it was explicitly opened already.
                if wasSelected, panel.current?.id == displayed.id, !panel.editing { panel.select(saved) }
                panel.message = done ? "Задача выполнена." : "Задача возвращена в работу."
                return true
            case .queued:
                panel.message = "Операция в очереди. Исполнение не подтверждено."
                return false
            }
        } catch {
            guard workspace === space, libraryOpen, panel.section == .tasks else { return false }
            if space.isQueued(displayed.id) { chat.invalidatePersonalContext(); localTaskNavigation = nil }
            panel.message = Client.describe(error)
            return false
        }
    }

    func cancelProposal() {
        guard let workspace else { return }
        var result = "Отменено. Изменений нет."
        do { try workspace.cancel() } catch { result = Client.describe(error) }
        if let prompt = pendingPrompt { chat.localReply(prompt, result) }
        else { panel.message = result }
        pendingPrompt = nil
        confirming = false
    }

    func commit(_ approval: Approval) async {
        guard let workspace, !workspace.busy else { return }
        let op = approval.operation
        let text = op.data?.text ?? workspace.record(op.target)?.current?.text ?? ""
        let result: String
        var receipt: ActionReceipt?
        do {
            let delivery = try await workspace.confirm(approval)
            receipt = workspace.receipt
            guard delivery == .queued || (receipt?.operation == op.id && receipt?.target == op.target && receipt?.delivery == delivery)
            else { throw DomainError.unavailable }
            let details = op.data.map(Modules.detail) ?? ""
            var hint = op.data.map { Modules.advice($0, records: workspace.usableRecords) } ?? ""
            if op.origin == .model, op.data?.isTask == true, op.data?.booking == nil, delivery != .queued {
                hint = "Время начала не назначено. Сколько минут нужно на задачу?"
            }
            let title = delivery.rawValue + " · " + (op.verb.deleting ? "Запись удалена" : text)
            if delivery == .queued {
                result = "Операция в очереди. Исполнение не подтверждено. Проверьте раздел синхронизации."
            } else {
                result = pendingPrompt == nil ? title : [title, details, hint].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            chat.invalidatePersonalContext(preserveTaskReceipts: op.verb.creating)
            let saved = workspace.record(op.target)
            conversation.committed(pendingPrompt != nil && delivery != .queued ? saved : nil, confidential: confidential)
            panel.select(saved)
        } catch {
            receipt = nil
            if workspace.isQueued(op.target) { chat.invalidatePersonalContext() }
            result = Client.describe(error)
        }
        if let prompt = pendingPrompt {
            chat.localReply(op.verb.deleting ? op.verb.rawValue : prompt, result, receipt: receipt)
        } else { panel.message = result }
        pendingPrompt = nil
        confirming = false
    }

    func sync(submit: Bool) async {
        guard let workspace else { return }
        panel.imported = []
        await workspace.sync(submit: submit)
        chat.invalidatePersonalContext()
        panel.select(nil)
        if let issue = workspace.issue { panel.message = issue.title }
        else if !workspace.queue.isEmpty { panel.message = "Проверьте очередь. Осталось операций — \(workspace.queue.count)." }
        else { panel.message = "Синхронизация завершена." }
    }
}

@Observable @MainActor final class LibraryModel {
    enum Section: String, CaseIterable {
        case today = "Сегодня", plan = "План", tasks = "Задачи", projects = "Проекты", automations = "Автоматизации"
        case study = "Учёба", jobs = "Карьера", sport = "Борьба"
        case memories = "Память", journal = "Журнал", sync = "База", integrations = "Сервисы"
        var kind: Kind? {
            switch self {
            case .study: .course
            case .jobs: .job
            case .sport: .workout
            case .tasks: .task
            default: nil
            }
        }
    }
    enum TaskScope: String, CaseIterable {
        case open = "Открытые", today = "Сегодня", completed = "Готовые", all = "Все"
    }
    var taskScope: TaskScope = .open
    var date = Date()
    var days = 1
    var stack = ""
    var level = ""
    var format: WorkFormat?
    var stage: Stage?
    var minutes = 45
    var section: Section = .memories
    var search = ""
    var category: MemoryCategory?
    var filterKind: Kind?
    var filterPrivate: Sensitivity?
    var current: Record?
    var draft = Draft()
    var editing = false
    var message: String?
    var promptDiscard: UUID?
    var imported: [Workspace.ExportItem] = []
    var importing = false
    var confirmExport = false
    var confirmBackup = false

    func switchTo(_ next: Section) {
        section = next
        taskScope = .open
        search = ""
        stack = ""
        level = ""
        format = nil
        stage = nil
        category = nil
        filterKind = nil
        filterPrivate = nil
        imported = []
        message = nil
        select(nil)
    }

    func select(_ record: Record?) {
        current = record
        draft = record?.current ?? Draft.entry(section.kind ?? .fact, title: section == .sport ? "Борьба" : "")
        editing = false
        importing = false
    }

    func start(_ record: Record?, confidential: Bool) {
        select(record)
        if record == nil && confidential { draft.sensitivity = .device }
        draft.audience = nil
        editing = true
        message = nil
    }

    func startTask(_ data: Draft) {
        switchTo(.tasks)
        draft = data
        editing = true
    }

    func propose(in workspace: Workspace, deleting: Bool = false) {
        let verb: Verb
        if deleting { verb = draft.isTask ? .removeTask : .forget }
        else if current == nil { verb = draft.isTask ? .createTask : .remember }
        else { verb = draft.isTask ? .editTask : .revise }
        do {
            try workspace.propose(Mutation(verb, data: deleting ? nil : draft, existing: current,
                                           origin: importing ? .profile : .editor))
            message = nil
        } catch { message = Client.describe(error) }
    }
}

extension Client {
    /// Executed synchronously on the original turn. Tool output and model notes
    /// cannot authorize a mutation or supply a conversation identifier.
    func performIntelligence(_ request: IntelligenceResult.Request, question: String, space: Workspace,
                             current: () -> Bool) throws {
        guard current(), workspace === space, !confidential, mode == .local, !inLab, !space.networked,
              chat.attachments.isEmpty, chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) == question
        else { throw Failure.denied }
        let id = chat.conversationID
        func consent(_ message: String) -> Bool {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "Отмена")
            alert.addButton(withTitle: "Подтвердить")
            return alert.runModal() == .alertSecondButtonReturn
        }
        switch request {
        case .authorizedRead:
            guard let command = AgentChatCommand.parse(question, armed: true), !command.executeRequested,
                  AgentChatCommand.naturalCreation(question) == nil,
                  command.requestsMemory || (command.wantsServiceRead && !command.requestedServices.isEmpty)
            else { throw Failure.denied }
            busy = false
            startAgentChat(command)
        case .newChat:
            busy = false
            chat.draft = ""
            switchChat()
            guard chat.conversationID != id else {
                chat.draft = question
                throw Failure.denied
            }
            actionMessage = "Открыт новый чат."
        case .studyPreference(let showTheory):
            let format = showTheory ? "начинать с теории" : "начинать с практики"
            guard consent("Запомнить учебное предпочтение · " + format + "?"), current() else { return }
            try space.setStudyPreference(showTheory: showTheory)
            chat.localReply(question, "Сохранено учебное предпочтение · " + format)
        case .eraseStudy:
            guard consent("Удалить все оценки и незавершённое упражнение на этом Mac?"), current() else { return }
            try space.eraseStudy()
            chat.localReply(question, "Учебный прогресс удалён.")
        case .save:
            guard space.autoArchiveChat || (consent("Сохранить доступную часть этого чата в локальном архиве?") && current()) else { return }
            do { try space.archive(chat, confidential: false) }
            catch DomainError.duplicate { /* Confirm using the archive below. */ }
            guard space.history(for: chat, confidential: false).contains(where: { $0.id == id })
            else { throw Failure.denied }
            chat.localReply(question, "Доступная часть чата сохранена в локальном архиве.")
        case .rename(let title):
            guard question.contains(title), space.history(for: chat, confidential: false).contains(where: { $0.id == id })
            else {
                chat.localReply(question, "Для переименования нужна сохранённая копия этого чата.")
                return
            }
            try space.renameDialogue(id, name: title, chat: chat, confidential: false)
            guard space.history(for: chat, confidential: false).contains(where: { $0.id == id && $0.title == title })
            else { throw Failure.denied }
            chat.localReply(question, "Новое название в архиве · " + title)
        }
    }
}
