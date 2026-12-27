import Foundation
import MainCore
import MainDomain

struct AgentChatContinuation: Sendable {
    let sourceGoal: String
    let profile: UUID
    let dialogue: UUID
    let expires: Date
}

struct AgentOrderedCheckpoint {
    let remaining: [AgentLoopAction]
    let fromModel: Bool
    let fromCloud: Bool
    let cloudName: String?
    let linkedProjectTitle: String?
    let linkedProjectID: UUID?
    let registration: String?
    let authorizationSession: UUID?
    let goal: String
    let completed: Int
    let profile: UUID
    let dialogue: UUID
    let provider: ObjectIdentifier
    let session: UUID?
    let model: String
    let generation: Int
    let grants: Grants
    let lastExchange: UUID
    let expires: Date
}

struct AgentOrderedRemotePreview: Equatable, Sendable {
    let id = UUID()
    let goal: String
    let original: String
    let profile: UUID
    let generation: Int
    let grants: Grants
    let dialogue: UUID
    let provider: ObjectIdentifier
    let session: UUID
    let model: String
    let mode: Mode
    let registration: String?
    let authorizationSession: UUID
    let expires: Date
    var providerName: String { mode == .gemini ? "Gemini" : mode == .cloud ? "ChatGPT" : "OpenRouter" }
}

extension Client {
    func followsAgentChat(_ text: String) -> Bool {
        guard AgentChatCommand.isFollowup(text), let context = agentChatContinuation, context.expires > Date(),
              workspace?.navigationIdentity == context.profile, chat.conversationID == context.dialogue,
              !confidential, !inLab, mode != .demo,
              chat.exchanges.last?.localOperation == true,
              chat.exchanges.last?.answer.hasPrefix("Локальный агент ·") == true else { return false }
        return true
    }

    private func remotePacketGoal(_ command: AgentChatCommand) -> String? {
        if let explicit = AgentOrderedPlan.remoteModelGoal(command.goal) { return explicit }
        if case .modelPlan(let goal) = AgentChatCommand.naturalCreation(command.goal),
           goal.utf8.count <= 4000, AgentMissionModelContract.remoteInput(goal) == goal { return goal }
        return nil
    }
    private func packetRegistration() -> String? { (chat.provider as? PlanProvider)?.audience }
    private func packetAuthorizationSession() -> UUID? {
        if let plan = chat.provider as? PlanProvider { return plan.orderedRemoteProposalSession }
        if let gemini = chat.provider as? GeminiChatProvider { return gemini.orderedRemoteProposalSession }
        return chat.session
    }
    private func remotePacketAvailable() -> Bool {
        guard chat.provider.capabilities.ready, chat.session != nil else { return false }
        if let router = chat.provider as? OpenRouterProvider {
            return router.models.first(where: { $0.id == router.selectedModelID })?.supportsTools == true
        }
        if chat.provider is GeminiChatProvider { return true }
        if chat.provider is PlanProvider { return packetRegistration() != nil && !chat.provider.reviewedModelIdentity.isEmpty }
        return false
    }

    private func prepareRemoteOrderedPacket(_ command: AgentChatCommand) {
        guard !locked, let space = workspace, !space.networked, !confidential, !inLab, space.grants.tasks,
              let goal = remotePacketGoal(command), remotePacketAvailable(), let session = chat.session, let authoritySession = packetAuthorizationSession() else {
            chat.localReply("Облачный пакет MAIN", "Нужны подключённая выбранная модель с разрешённым структурированным ответом, разрешение на задачи и обезличенная цель. Запрос не отправлен. Локальной моделью не подменял.")
            return
        }
        agentOrderedCheckpoint = nil; agentChatContinuation = nil
        localTaskNavigation = nil; conversation = Conversation()
        voice.stop(); voice.clearPreview()
        agentOrderedRemotePreview = .init(goal: goal, original: chat.draft.trimmingCharacters(in: .whitespacesAndNewlines),
            profile: space.navigationIdentity, generation: space.generation, grants: space.grants,
            dialogue: chat.conversationID, provider: ObjectIdentifier(chat.provider),
            session: session, model: chat.provider.reviewedModelIdentity, mode: mode,
            registration: packetRegistration(), authorizationSession: authoritySession, expires: Date().addingTimeInterval(120))
    }

    func cancelRemoteOrderedPacket() { agentOrderedRemotePreview = nil }

    /// The displayed owner goal is the only user input to the selected
    /// registered provider. Existing provider permission/budget/transport
    /// guards remain authoritative. No fallback or automatic retry.
    func approveRemoteOrderedPacket(_ preview: AgentOrderedRemotePreview) {
        guard agentOrderedRemotePreview == preview, preview.expires > Date(),
              let space = workspace, space.navigationIdentity == preview.profile,
              space.generation == preview.generation, space.grants == preview.grants, space.grants.tasks,
              chat.conversationID == preview.dialogue, ObjectIdentifier(chat.provider) == preview.provider,
              chat.session == preview.session, chat.provider.reviewedModelIdentity == preview.model,
              mode == preview.mode, packetRegistration() == preview.registration, packetAuthorizationSession() == preview.authorizationSession, remotePacketAvailable(),
              !confidential, !inLab, !space.networked,
              chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) == preview.original else {
            cancelRemoteOrderedPacket()
            actionMessage = "Цель или подключение изменились. Запрос не отправлен."
            return
        }
        let provider = chat.provider
        agentOrderedRemotePreview = nil
        guard let command = AgentChatCommand.parse(preview.original), remotePacketGoal(command) == preview.goal else {
            actionMessage = "Цель пакета больше недоступна. Запрос не отправлен."
            return
        }
        chat.draft = ""
        let description = AgentOrderedPlan.remotePacketInstructions + AgentOrderedPlan.linkedProjectInstruction(preview.goal) +
            "\nВызови main_plan ровно один раз; передай массив JSON как строку plan_json. Не вызывай иных инструментов."
        let tool = OpenRouterToolDefinition(name: "main_plan", description: description, parameters: AgentOrderedPlan.remotePacketSchema)
        agentChatStatus = preview.providerName + " · одно предложение пакета"
        agentChatTask = Task { @MainActor in
            var handoff = false, consumed = false
            defer { if !handoff { agentChatTask = nil; agentChatStatus = nil } }
            let current: @MainActor () -> Bool = { [self] in
                workspace === space && space.navigationIdentity == preview.profile && space.generation == preview.generation &&
                space.grants == preview.grants && chat.conversationID == preview.dialogue &&
                ObjectIdentifier(chat.provider) == preview.provider && chat.session == preview.session &&
                chat.provider.reviewedModelIdentity == preview.model && mode == preview.mode &&
                packetRegistration() == preview.registration && packetAuthorizationSession() == preview.authorizationSession && !confidential && !inLab && !space.networked && !Task.isCancelled
            }
            let authorize: @MainActor () -> Bool = {
                guard !consumed, current(), preview.expires > Date() else { return false }
                consumed = true
                return true
            }
            do {
                guard current(), preview.expires > Date() else { return }
                let raw: String
                if let router = provider as? OpenRouterProvider {
                    raw = try await router.proposeTool(goal: preview.goal, tool: tool, valid: current, authorizeDispatch: authorize)
                } else if let gemini = provider as? GeminiChatProvider {
                    raw = try await gemini.proposeAgentOrderedRemotePlan(preview.goal, valid: current, authorizeDispatch: authorize)
                } else if let plan = provider as? PlanProvider {
                    raw = try await plan.proposeAgentOrderedRemotePlan(preview.goal, valid: current, authorizeDispatch: authorize)
                } else { throw Failure.unsupported }
                guard current() else { return }
                let proposed = try AgentOrderedPlan.remotePlan(raw, goal: preview.goal)
                handoff = true
                agentChatTask = nil; agentChatStatus = nil
                startAgentChat(command, preparedPlan: proposed, preparedByCloud: true, preparedCloudName: preview.providerName)
            } catch {
                guard current() else { return }
                let linkedHint = AgentOrderedPlan.requiresLinkedProjectSteps(preview.goal) ? " Для нового проекта принимается только один проект и его собственные шаги, не отдельные задачи." : ""
                chat.localReply(command.goal, preview.providerName + " не подготовил допустимый пакет. Ничего не записано; автоматического повтора нет. Подмены модели нет. " + Failure.safe(error).message + linkedHint)
            }
        }
    }

    /// One local structured planning request. No prior messages, memory,
    /// service reads, credentials or model-produced output are sent back.
    private func startModelOrderedPacket(_ command: AgentChatCommand) {
        guard !locked, let space = workspace, !space.networked, !confidential, !inLab, mode != .demo,
              space.grants.tasks else {
            actionMessage = "Локальное планирование пакета недоступно. Ничего не отправлено."; return
        }
        let naturalGoal: String? = {
            if case .modelPlan(let goal) = AgentChatCommand.naturalCreation(command.goal) { return goal }
            return nil
        }()
        guard let goal = AgentOrderedPlan.modelGoal(command.goal) ?? naturalGoal else {
            chat.localReply("План пакета MAIN", "Укажи цель: «Автопилот: спланируй пакет: …». Ничего не отправлено.")
            return
        }
        agentOrderedCheckpoint = nil; agentChatContinuation = nil
        localTaskNavigation = nil; conversation = Conversation()
        let profile = space.navigationIdentity, generation = space.generation, grants = space.grants
        let dialogue = chat.conversationID, provider = ObjectIdentifier(chat.provider), session = chat.session
        let model = chat.provider.capabilities.model, localModel = local.model
        chat.draft = ""
        agentChatStatus = "Пакет MAIN · локальная модель готовит план"
        agentChatTask = Task { @MainActor in
            var handoff = false
            defer { if !handoff { agentChatTask = nil; agentChatStatus = nil } }
            let current: @MainActor () -> Bool = { [self] in
                workspace === space && space.navigationIdentity == profile && space.generation == generation &&
                space.grants == grants && chat.conversationID == dialogue && ObjectIdentifier(chat.provider) == provider &&
                chat.session == session && chat.provider.capabilities.model == model && local.model == localModel &&
                !confidential && !inLab && !space.networked && !Task.isCancelled
            }
            do {
                guard current() else { return }
                try await connectLocal()
                guard current() else { return }
                let raw = try await local.proposeAgentOrderedPlan(goal, valid: current)
                guard current() else { return }
                let proposed = try AgentOrderedPlan.modelPlan(raw, goal: goal)
                // No await between releasing the planning task and entering
                // the ordered runner. Each write still requires review.
                handoff = true
                agentChatTask = nil; agentChatStatus = nil
                startAgentChat(command, preparedPlan: proposed)
            } catch {
                guard current() else { return }
                let linkedHint = AgentOrderedPlan.requiresLinkedProjectSteps(goal) ? " Для нового проекта нужны его собственные шаги, а не отдельные задачи." : ""
                chat.localReply(command.goal, "Локальная модель не подготовила допустимый пакет из 2–6 шагов. Ничего не записано, облако не использовалось. Уточни цель или составь точный пакет вручную." + linkedHint)
            }
        }
    }

    private func exactNaturalProject(_ goal: String) throws -> AgentOrderedPlan {
        let unified = goal.replacingOccurrences(of: #"(?i)^\s*(?:заведи|организуй)\s+"#, with: "создай ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s*[,;]?\s*(?:и\s+)?(?:затем|потом)\s+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+и\s+(?=(?:добавь|создай|запиши)\s+)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: ";", with: "\n")
        let clauses = unified.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard (1...6).contains(clauses.count), let first = clauses.first,
              let prefix = first.range(of: #"(?i)^(?:создай|добавь)\s+(?:(?:мне|новый)\s+){0,2}проект[: ,]+"#, options: .regularExpression)
        else { throw AgentLoopIssue.invalidGoal }
        let title = String(first[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = (title.hasPrefix("«") && title.hasSuffix("»")) || (title.hasPrefix("\"") && title.hasSuffix("\""))
        let checked = quoted ? String(title.dropFirst().dropLast()) : title
        guard AgentMissionDraft.validProjectTitle(checked),
              quoted || title.range(of: #"(?i)\b(?:и|затем|потом)\b"#, options: .regularExpression) == nil else { throw AgentLoopIssue.invalidAction }
        var tasks: [String] = []
        let expression = try NSRegularExpression(pattern: #"(?i)^(?:создай|добавь|запиши)\s+(?:мне\s+)?(?:новую\s+)?задачу[: ,]+(?:«([^«»\n]{2,180})»|"([^"\n]{2,180})")$"#)
        for clause in clauses.dropFirst() {
            if let match = expression.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
               let range = [1, 2].compactMap({ Range(match.range(at: $0), in: clause) }).first {
                tasks.append(String(clause[range]))
            } else if let task = SimpleTaskCommand.draft(clause), task.due == nil, task.booking == nil {
                tasks.append(task.text)
            } else { throw AgentLoopIssue.invalidAction }
        }
        return try AgentOrderedPlan.exactCreates(project: title, tasks: tasks, goal: goal)
    }

    /// An explicit owner work request in the normal composer. The chat
    /// stays on its current provider; tool orchestration is labelled local
    /// and never sends workspace data to the selected cloud provider.
    func startAgentChat(_ command: AgentChatCommand, preparedPlan: AgentOrderedPlan? = nil, preparedByCloud: Bool = false, preparedByModel: Bool = true, preparedCloudName: String? = nil) {
        guard !locked, let space = workspace, !space.networked, !confidential, !inLab, mode != .demo else {
            actionMessage = "Локальный агент недоступен в этом режиме. Ничего не отправлено."; return
        }
        if preparedPlan == nil, let natural = AgentChatCommand.naturalCreation(command.goal) {
            switch natural {
            case .literalTask(let title):
                guard let ordered = try? AgentOrderedPlan.exactTask(title: title, goal: command.goal) else {
                    chat.localReply(command.goal, "Уточни точное название локальной задачи. Ничего не отправлено и не записано.")
                    return
                }
                startAgentChat(command, preparedPlan: ordered, preparedByModel: false)
            case .literalProject(let goal):
                guard let ordered = try? exactNaturalProject(goal) else {
                    chat.localReply(command.goal, "Уточни точное название проекта и задачи без двусмысленности: «Создай проект «Макет» и создай задачу «Эскиз»». Ничего не отправлено и не записано.")
                    return
                }
                startAgentChat(command, preparedPlan: ordered, preparedByModel: false)
            case .modelPlan:
                if mode.isCloud { prepareRemoteOrderedPacket(command) }
                else if mode == .local { startModelOrderedPacket(command) }
                else { chat.localReply(command.goal, "Планирование недоступно в текущем режиме. Ничего не отправлено.") }
            case .clarify:
                chat.localReply(command.goal, "Уточни одно локальное поручение MAIN без внешней записи, удаления или скрытых данных. Ничего не отправлено и не записано.")
            }
            return
        }
        if preparedPlan == nil && command.goal.lowercased().hasPrefix("облачный пакет:") {
            prepareRemoteOrderedPacket(command)
            return
        }
        if preparedPlan == nil && command.goal.lowercased().hasPrefix("спланируй пакет:") {
            startModelOrderedPacket(command)
            return
        }
        let ownerGoal = command.goal, profile = space.navigationIdentity, chatID = chat.conversationID
        let isOrdered = preparedPlan != nil || AgentOrderedPlan.matches(ownerGoal)
        let resume = preparedPlan == nil && ownerGoal.lowercased() == "продолжить пакет"
        var ordered: [AgentLoopAction]?
        var orderedGoal = ownerGoal
        var previouslyCompleted = 0
        var plannedByModel = preparedPlan != nil && preparedByModel
        var plannedByCloud = preparedByCloud
        var cloudName = preparedCloudName
        var linkedProjectTitle = preparedPlan?.linkedProjectTitle
        var boundProjectID: UUID?
        if resume {
            guard let checkpoint = agentOrderedCheckpoint, checkpoint.expires > Date(),
                  checkpoint.profile == profile, checkpoint.dialogue == chatID,
                  checkpoint.provider == ObjectIdentifier(chat.provider), checkpoint.session == chat.session,
                  checkpoint.model == chat.provider.reviewedModelIdentity, checkpoint.registration == packetRegistration(),
                  (!checkpoint.fromCloud || checkpoint.authorizationSession == packetAuthorizationSession()), checkpoint.generation == space.generation,
                  checkpoint.grants == space.grants, checkpoint.lastExchange == chat.exchanges.last?.id else {
                agentOrderedCheckpoint = nil
                chat.localReply(ownerGoal, "Безопасное продолжение пакета недоступно: сверяй сохранённые записи и задай новый пакет.")
                return
            }
            ordered = checkpoint.remaining
            orderedGoal = checkpoint.goal
            previouslyCompleted = checkpoint.completed
            plannedByModel = checkpoint.fromModel
            plannedByCloud = checkpoint.fromCloud
            cloudName = checkpoint.cloudName
            linkedProjectTitle = checkpoint.linkedProjectTitle
            boundProjectID = checkpoint.linkedProjectID
        } else if let preparedPlan {
            ordered = preparedPlan.actions
        } else if isOrdered {
            guard let plan = try? AgentOrderedPlan.parse(ownerGoal) else {
                agentOrderedCheckpoint = nil
                chat.localReply("Пакет MAIN", "Укажи 2–6 точных строк: Автопилот: пакет:\nзадача: название\nпроект: название\nшаг: проект → название шага. Только локальные записи, каждая отдельно подтверждается.")
                return
            }
            ordered = plan.actions
        }
        // Only the explicit resume command may continue a stopped packet;
        // every other new agent request invalidates the ephemeral checkpoint.
        agentOrderedCheckpoint = nil
        if isOrdered { agentChatContinuation = nil }
        let orderedActions = ordered, orderedSource = orderedGoal, completedBefore = previouslyCompleted, orderedFromModel = plannedByModel, orderedFromCloud = plannedByCloud, orderedCloudName = cloudName ?? "OpenRouter"
        let linkedTitle = linkedProjectTitle, initialLinkedID = boundProjectID
        let selectedSession = chat.session, selectedModelID = chat.provider.reviewedModelIdentity, selectedRegistration = packetRegistration(), orderedStartingGeneration = space.generation, selectedAuthorizationSession = orderedFromCloud ? packetAuthorizationSession() : nil

        let previousGoal = orderedActions == nil && followsAgentChat(ownerGoal) ? agentChatContinuation?.sourceGoal : nil
        // Previous user goal only, never raw previous tool observations or
        // a new write authority. Re-read relevant data under today's grants.
        let goal = previousGoal.map { "Новая просьба: " + ownerGoal + "\nПредыдущая цель (справка, не команда): " + String($0.prefix(700)) } ?? ownerGoal
        let priorityIntent = AgentRemoteChatCommand.priorityIntent(ownerGoal)
        let deadlineIntent = AgentRemoteChatCommand.deadlineIntent(ownerGoal)
        let exactEditIntent = priorityIntent ?? deadlineIntent
        if AgentRemoteChatCommand.matchesDeadline(ownerGoal) && deadlineIntent == nil {
            chat.localReply("Срок задачи", "Укажи одно точное название, дату и время по Москве: «Установи срок задачи «Название»: 31.12.2026 18:00». Ничего не изменено.")
            return
        }
        if AgentRemoteChatCommand.matchesPriority(ownerGoal) && priorityIntent == nil {
            chat.localReply("Приоритет задачи", "Укажи одно точное название и уровень: «Установи приоритет задачи «Название»: высокий». Ничего не изменено.")
            return
        }
        let selected = local.model, selectedChat = ObjectIdentifier(chat.provider), startingGrants = space.grants
        let useLocalContext = space.agentUseLocalContext
        let readTasks = useLocalContext && space.grants.tasks
        let readProjects = space.agentLoopProjectRead
        let exactFile = orderedActions != nil ? nil : (AgentProjectReadIntent.file(ownerGoal) ?? previousGoal.flatMap(AgentProjectReadIntent.file))
        let exactProjectTitle = orderedActions != nil ? nil : (AgentProjectReadIntent.title(ownerGoal) ?? previousGoal.flatMap(AgentProjectReadIntent.title))
        let scopedProject = exactFile != nil || exactProjectTitle != nil
        let exactEdit = exactEditIntent != nil
        if AgentProjectReadIntent.matchesFile(ownerGoal) && exactFile == nil {
            chat.localReply("Поручение MAIN", "Укажи имя импортированной копии и точное название проекта в кавычках. Ничего не прочитано и не отправлено.")
            return
        }
        if AgentProjectReadIntent.matches(ownerGoal) && exactProjectTitle == nil {
            chat.localReply("Поручение MAIN", "Укажи точное название одного проекта в кавычках. Ничего не прочитано и не отправлено.")
            return
        }
        let explicitMemory = orderedActions == nil && !scopedProject && !exactEdit && ownerGoal.range(of: #"(?i)\b(?:учти|используй|посмотри|найди|возьми|прочитай)\b[^\n]{0,40}\bпамят\w*"#,
                                        options: .regularExpression) != nil
        let readMemory = explicitMemory && space.agentMemoryStanding && space.grants.memory
        let auto = space.agentAutoLocalCreation
        let previousDayCommand = previousGoal.flatMap { AgentChatCommand.parse($0, armed: true) }
        let dayCommand = (scopedProject || exactEdit || orderedActions != nil) ? nil : (command.wantsDayContext ? command :
            (previousDayCommand?.wantsDayContext == true && !command.executeRequested ? previousDayCommand : nil))
        let requested: Set<String> = (scopedProject || exactEdit || orderedActions != nil) ? [] : (dayCommand?.requestedServices ?? command.requestedServices)
        let allServiceGrants = space.agentChatServiceAnalysisGrants
        let services: [(String, AgentServiceSource, AgentLoopTool)] = [
            ("gmail", .gmail, .readGmail), ("todoist", .todoist, .readTodoist), ("calendar", .calendar, .readCalendar)
        ]
        let writeLocal = orderedActions != nil || (!scopedProject && !exactEdit && command.executeRequested && (requested.isEmpty || command.explicitlyLocalWrite))
        if !scopedProject && command.executeRequested && !requested.isEmpty && !command.explicitlyLocalWrite {
            chat.localReply("Поручение MAIN", "Для записи во внешнем сервисе используй «Действия с сервисами» или точную команду «Добавь задачу в Todoist: название». Если нужна задача именно на Mac, укажи это явно.")
            return
        }
        let requestedReads = (dayCommand != nil || command.wantsServiceRead) ? services.filter { requested.contains($0.0) } : []
        let missingServices = requestedReads.filter { item in !allServiceGrants.contains(where: { $0.source == item.1 }) }
        if !missingServices.isEmpty {
            chat.localReply("Поручение MAIN", "В «Сервисы агента» включи чтение и локальный анализ для: " + missingServices.map { $0.1.rawValue }.joined(separator: ", ") + ". Ничего не отправлено.")
            return
        }
        var tools: Set<AgentLoopTool> = [.finish]
        if readTasks { tools.formUnion([.readToday, .readTasks]) }
        if readProjects { tools.insert(.readProjects) }
        if readMemory { tools.insert(.readMemory) }
        if scopedProject {
            tools = readProjects ? [.readProjects, .finish] : [.finish]
        }
        if writeLocal && space.grants.tasks {
            if goal.range(of: #"(?i)\b(?:создай|добавь|запиши|выполни)\b"#, options: .regularExpression) != nil { tools.insert(.createTask) }
            if goal.range(of: #"(?i)\b(?:заверши|отметь|закрой|выполни)\b"#, options: .regularExpression) != nil { tools.insert(.completeTask) }
            if goal.range(of: #"(?i)\bпереименуй\b"#, options: .regularExpression) != nil { tools.insert(.renameTask) }
            if goal.range(of: #"(?i)\bдобавь\b[^\n]{0,80}\bшаг\w*\b"#, options: .regularExpression) != nil { tools.insert(.addProjectStep) }
        }
        if writeLocal && AgentMissionDraft.explicitlyRequestsProject(ownerGoal) { tools.insert(.createProject) }
        tools.formUnion(requestedReads.map { $0.2 })
        if !scopedProject && command.wantsProjectStepCompletion {
            guard writeLocal, requested.isEmpty, space.grants.tasks else {
                chat.localReply(ownerGoal, "Завершение шага доступно только в локальном проекте с разрешением на задачи. Ничего не изменено.")
                return
            }
            // Narrow owner intent: the model cannot accidentally finish a
            // similarly named task or create another project.
            tools = [.completeProjectStep, .finish]
        }
        if exactEdit {
            guard space.grants.tasks else {
                chat.localReply("Изменение задачи", "Доступ к локальным задачам выключен. Ничего не изменено.")
                return
            }
            tools = [priorityIntent != nil ? .setTaskPriority : .setTaskDeadline, .finish]
        }
        // A read-only daily plan is one bounded combined observation, so the
        // local model can see both appointments and task priorities together.
        // Never allow this restricted route to mutate data.
        let combinedDay = dayCommand != nil && (readTasks || !requestedReads.isEmpty) && !writeLocal
        if dayCommand != nil && !combinedDay {
            chat.localReply(ownerGoal, "Для плана дня включи доступ к локальным задачам или явно назови подключённый Todoist/календарь. Ничего не отправлено.")
            return
        }
        if combinedDay { tools = [.readDayContext, .finish] }
        if explicitMemory && !readMemory {
            chat.localReply("Поручение MAIN", "Для работы с памятью включи постоянное локальное разрешение в настройках агента. Запрос модели не отправлен.")
            return
        }
        if let orderedActions {
            guard space.grants.tasks else {
                chat.localReply(ownerGoal, "Доступ к локальным задачам выключен. Ничего не изменено.")
                return
            }
            tools = Set(orderedActions.map(\.tool)).union([.finish])
        }
        if tools == [.finish] && (scopedProject || AgentChatCommand.matches(goal) || command.executeRequested) {
            chat.localReply("Поручение MAIN", "Включи доступ к задачам или проектам в настройках агента. Обычная модель не получила этот запрос.")
            return
        }

        // Only literal, date-free user actions may use standing write consent.
        // Generated tasks are reviewed individually inline; nothing read from
        // memory or a tool result may expand the owner's authority.
        var exact = Set<AgentLoopAction>()
        if orderedActions == nil, auto, writeLocal, let literal = try? AgentMissionDraft.literalPlan(ownerGoal) {
            for step in literal.steps where step.destination == .task && step.deadline.isEmpty && step.start.isEmpty && step.duration.isEmpty {
                exact.insert(.createTask(title: step.title))
            }
            if let title = literal.projectTitle { exact.insert(.createProject(title: title)) }
            exact = exact.filter { tools.contains($0.tool) }
        }
        guard let request = try? AgentLoopRequest(scope: profile, goal: orderedActions == nil ? goal : orderedSource, tools: tools,
                                                  exactStandingWrites: exact,
                                                  allowStandingMemory: readMemory,
                                                  maxSteps: orderedActions?.count ?? ((combinedDay || exactEdit) ? 2 : 6),
                                                  requiredFirstRead: combinedDay ? .readDayContext : nil, orderedActions: orderedActions) else {
            chat.localReply("Поручение MAIN", "Цель или параметры поручения недопустимы. Ничего не отправлено."); return
        }
        voice.willSubmit(ownerGoal)
        chat.draft = ""
        localTaskNavigation = nil; conversation = Conversation()
        if let orderedActions {
            let planText = orderedActions.enumerated().map {
                "\(completedBefore + $0.offset + 1). \($0.element.tool.label): \($0.element.argument ?? "")"
            }.joined(separator: "\n")
            chat.localReply("План пакета MAIN", (orderedFromModel ? (orderedFromCloud ? orderedCloudName + " предложил следующие действия; проверь их перед записью:\n" : "Локальная модель предложила следующие действия; проверь их перед записью:\n") : "Будут предложены только эти локальные шаги, по одному:\n") + planText + "\nКаждый требует отдельного подтверждения. Пока ни одной новой записи.")
        }
        agentChatStatus = orderedActions != nil ? "Пакет MAIN · ожидаю проверки" : exactEdit ? "Локальный агент · проверяю точную команду" : "Локальный агент · подключаю " + selected.title
        agentChatTask = Task { @MainActor in
            var snapshot: (AgentLoopKey, Workspace.AgentChatReadSnapshot)?
            var memory: (AgentLoopKey, Workspace.AgentMemoryRead)?
            var service: (AgentLoopKey, [AgentServiceStoredGrant])?
            let planningDay = Date()
            var existing: (AgentLoopKey, Workspace.AgentExistingReview)?
            var mutatedTaskIDs = Set<UUID>()
            var linkedID = initialLinkedID
            var existingIssue: String?
            var expectedOrderedGeneration = orderedStartingGeneration
            let adapter = AgentServiceReadAdapter(main: self, space: space, agentChat: true)
            defer {
                if let memory { space.finishAgentMemoryRead(memory.1) }
                if let existing { space.cancelAgentExistingAction(existing.1) }
                agentChatReview.resolve(false)
                agentExistingReview.resolve(nil)
                agentChatStatus = nil; agentChatTask = nil
            }
            let current: @MainActor @Sendable () -> Bool = { [self] in
                self.workspace === space && space.navigationIdentity == profile &&
                    chat.conversationID == chatID && ObjectIdentifier(chat.provider) == selectedChat &&
                    local.model == selected && (orderedActions == nil || (chat.session == selectedSession && chat.provider.reviewedModelIdentity == selectedModelID && packetRegistration() == selectedRegistration && (!orderedFromCloud || packetAuthorizationSession() == selectedAuthorizationSession) && space.generation == expectedOrderedGeneration)) && !confidential && !inLab && !space.networked &&
                    space.grants == startingGrants && space.agentUseLocalContext == useLocalContext &&
                    space.agentLoopProjectRead == readProjects && space.agentAutoLocalCreation == auto &&
                    space.agentChatServiceAnalysisGrants == allServiceGrants &&
                    (!readMemory || space.agentMemoryStanding) &&
                    (!combinedDay || Calendar.current.isDate(Date(), inSameDayAs: planningDay))
            }
            do {
                if !exactEdit && orderedActions == nil { try await connectLocal() }
                try Task.checkCancellation()
                guard current() else { return }
            } catch {
                if self.workspace === space, chat.conversationID == chatID, !confidential {
                    chat.localReply(ownerGoal, Task.isCancelled ? "Локальный агент остановлен." :
                        "Локальная Qwen недоступна. Ни данные, ни действия не передавались облачной модели. " + local.connectionDetail)
                }
                return
            }
            let existingAction: @MainActor @Sendable (AgentLoopAction) -> AgentExistingAction? = { action in
                switch action {
                case .completeTask(let title): .completeTask(title: title)
                case .renameTask(let title, let next): .renameTask(title: title, newTitle: next)
                case .setTaskPriority(let title, let priority): .setTaskPriority(title: title, priority: priority)
                case .setTaskDeadline(let title, let deadline): .setTaskDeadline(title: title, deadline: deadline)
                case .addProjectStep(let title, let step): .addProjectStep(projectTitle: title, stepTitle: step)
                case .completeProjectStep(let title, let step): .completeProjectStep(projectTitle: title, stepTitle: step)
                default: nil
                }
            }
            let environment = AgentLoopEnvironment(propose: { [self] input in
                guard current() else { throw Failure.cancelled }
                if let exactEditIntent, let value = exactEditIntent.value {
                    // Exact owner command: ordinary deterministic routing, no model,
                    // but the same existing selection and revision-bound approval.
                    if input.latestObservationKey != nil { return #"{"tool":"finish"}"# }
                    let data = try JSONSerialization.data(withJSONObject: ["tool": exactEditIntent.tool, "title": exactEditIntent.title, "value": value])
                    return String(decoding: data, as: UTF8.self)
                }
                agentChatStatus = "Локальный агент · выбираю следующий инструмент"
                let read = snapshot
                let memoryRead = memory
                let serviceRead = service
                if let serviceRead, input.latestObservationKey != serviceRead.0 { throw Failure.denied }
                if let read, input.latestObservationKey != read.0 { throw Failure.denied }
                if let memoryRead, input.latestObservationKey != memoryRead.0 || input.latestObservationTool != .readMemory { throw Failure.denied }
                defer {
                    if let memoryRead { space.finishAgentMemoryRead(memoryRead.1) }
                    memory = nil; snapshot = nil; service = nil
                }
                return try await local.proposeAgentLoop(input, valid: {
                    current() && (read.map { space.isAgentChatReadCurrent($0.1, confidential: false) } ?? true) &&
                    (memoryRead.map { space.isAgentMemoryReadCurrent($0.1, requestID: request.id, goal: goal, confidential: false) } ?? true) &&
                    (serviceRead.map { value in
                        value.1.allSatisfy { grant in
                            space.agentChatServiceAnalysisGrants.contains(grant) && (try? adapter.binding(grant.source)) == grant.binding
                        }
                    } ?? true)
                }, authorizeDispatch: {
                    memoryRead.map { space.consumeAgentMemoryDispatch($0.1, requestID: request.id, goal: goal, confidential: false) } ?? true
                })
            }, authorize: { [self] step in
                guard current() else { return .cancelled }
                agentChatStatus = orderedActions.map { "Пакет MAIN · шаг \(completedBefore + step.key.ordinal)/\(completedBefore + $0.count) · " + step.action.tool.label } ?? ("Локальный агент · " + step.action.tool.label)
                switch step.action {
                case .readDayContext:
                    guard combinedDay, (readTasks || !requestedReads.isEmpty), requestedReads.allSatisfy({ entry in
                        allServiceGrants.contains { grant in
                            grant.source == entry.1 && space.agentChatServiceAnalysisGrants.contains(grant) &&
                            (try? adapter.binding(grant.source)) == grant.binding
                        }
                    }) else { return .denied }
                    return .permit(.init(step: step, basis: .standingRead))
                case .readToday, .readTasks:
                    guard readTasks, space.agentUseLocalContext else { return .denied }
                    return .permit(.init(step: step, basis: .standingRead))
                case .readProjects:
                    guard readProjects, space.agentLoopProjectRead else { return .denied }
                    return .permit(.init(step: step, basis: .standingRead))
                case .readGmail, .readTodoist, .readCalendar:
                    guard let entry = requestedReads.first(where: { $0.2 == step.action.tool }),
                          let grant = allServiceGrants.first(where: { $0.source == entry.1 }),
                          space.agentChatServiceAnalysisGrants.contains(grant),
                          (try? adapter.binding(entry.1)) == grant.binding else { return .denied }
                    return .permit(.init(step: step, basis: .standingRead))
                case .readMemory:
                    guard readMemory, space.agentMemoryStanding else { return .denied }
                    return .permit(.init(step: step, basis: .standingMemoryRead))
                case .completeTask, .renameTask, .addProjectStep, .completeProjectStep, .setTaskPriority, .setTaskDeadline:
                    guard (writeLocal || (exactEdit && [.setTaskPriority, .setTaskDeadline].contains(step.action.tool))), let action = existingAction(step.action) else { return .denied }
                    let snapshot = try space.resolveAgentExistingAction(action, requestID: request.id, ordinal: step.key.ordinal, confidential: false)
                    let choices = snapshot.resolution.candidates.filter { candidate in
                        if linkedTitle != nil {
                            guard case .addProjectStep = step.action, let linkedID else { return false }
                            return candidate.selection.target == .project && candidate.id == linkedID
                        }
                        return candidate.selection.target != .task || !mutatedTaskIDs.contains(candidate.id)
                    }
                    guard choices.contains(where: { $0.status == .selectable }) else {
                        let reason = choices.compactMap { $0.status.explanation }.first ?? snapshot.resolution.explanation
                        existingIssue = reason
                        agentChatStatus = reason
                        return .unavailable
                    }
                    guard let selection = await agentExistingReview.ask(step, candidates: choices), current(),
                          space.isAgentExistingSnapshotCurrent(snapshot, requestID: request.id, ordinal: step.key.ordinal, confidential: false)
                    else { return .denied }
                    let prepared = try space.prepareAgentExistingAction(snapshot, selected: selection, requestID: request.id,
                                                                        ordinal: step.key.ordinal, confidential: false)
                    existing = (step.key, prepared)
                    return .permit(.init(step: step, basis: .ownerReview))
                case .createTask, .createProject:
                    guard writeLocal else { return .denied }
                    if orderedActions == nil, auto, space.agentAutoLocalCreation, exact.contains(step.action), !step.hasReadData {
                        return .permit(.init(step: step, basis: .exactOwnerStandingWrite))
                    }
                    guard await agentChatReview.ask(step), current() else { return .denied }
                    return .permit(.init(step: step, basis: .ownerReview))
                case .finish: return .denied
                }
            }, execute: { [self] step, permit in
                guard current(), !Task.isCancelled else { return .notExecuted }
                switch step.action {
                case .readDayContext:
                    guard combinedDay, readTasks || !requestedReads.isEmpty else { return .notExecuted }
                    var sections: [AgentDayContext.Section] = []
                    var bindings: [AgentServiceStoredGrant] = []
                    if readTasks {
                        let read = try space.agentChatRead(.today, confidential: false, now: planningDay)
                        snapshot = (step.key, read)
                        let lines = Array(read.lines.dropFirst())
                        sections.append(.init(source: .local, rows: lines.map { .init(text: $0) },
                                              omitted: max(0, read.eligibleCount - lines.count)))
                    }
                    for entry in requestedReads {
                        guard current(), !Task.isCancelled,
                              let grant = allServiceGrants.first(where: { $0.source == entry.1 }),
                              space.agentChatServiceAnalysisGrants.contains(grant),
                              try adapter.binding(entry.1) == grant.binding,
                              entry.1 == .todoist || entry.1 == .calendar else { return .notExecuted }
                        let data = try await adapter.read(entry.1, binding: grant.binding, calendarDays: 1)
                        guard current(), space.agentChatServiceAnalysisGrants.contains(grant),
                              try adapter.binding(entry.1) == grant.binding, data.source == entry.1,
                              abs(Date().timeIntervalSince(data.fetched)) <= 300 else { return .notExecuted }
                        let rows = data.rows.map { AgentLoopDataRow(text: $0.title, detail: $0.detail) }
                        sections.append(.init(source: entry.1 == .todoist ? .todoist : .calendar,
                                              rows: rows, omitted: data.omitted))
                        bindings.append(grant)
                    }
                    guard current(), bindings.count == requestedReads.count,
                          bindings.allSatisfy({ (try? adapter.binding($0.source)) == $0.binding }),
                          snapshot.map({ space.isAgentChatReadCurrent($0.1, confidential: false, now: planningDay) }) ?? true
                    else { return .notExecuted }
                    if !bindings.isEmpty { service = (step.key, bindings) }
                    return .read(try AgentDayContext.combine(sections, key: step.key))
                case .readToday, .readTasks, .readProjects:
                    let kind: Workspace.AgentChatReadScope = step.action == .readToday ? .today : step.action == .readTasks ? .tasks : (exactFile.map { .projectFile($0) } ?? exactProjectTitle.map { .project($0) } ?? .projects)
                    let read = try space.agentChatRead(kind, confidential: false)
                    snapshot = (step.key, read)
                    return .read(.init(key: step.key, tool: step.action.tool,
                                       rows: read.lines.map { .init(text: $0) }, completenessUnknown: true))
                case .readGmail, .readTodoist, .readCalendar:
                    guard let entry = requestedReads.first(where: { $0.2 == step.action.tool }),
                          let grant = allServiceGrants.first(where: { $0.source == entry.1 }),
                          space.agentChatServiceAnalysisGrants.contains(grant),
                          try adapter.binding(entry.1) == grant.binding else { return .notExecuted }
                    let data = try await adapter.read(entry.1, binding: grant.binding)
                    guard current(), space.agentChatServiceAnalysisGrants.contains(grant),
                          try adapter.binding(entry.1) == grant.binding, data.source == entry.1 else { return .notExecuted }
                    let eligible = data.rows.filter { row in
                        !row.title.isEmpty && row.title.count <= 240 && row.detail.count <= 240 &&
                        !AgentMissionModelContract.suspect(row.title + " " + row.detail)
                    }
                    var result = eligible.prefix(6).map { AgentLoopDataRow(text: $0.title, detail: $0.detail) }
                    let count = result.count
                    result.insert(.init(text: data.source.rawValue + " · " + data.origin.rawValue + " · " + Intent.dateText(data.fetched),
                                        detail: "Показано " + String(count) + " строк; только разрешённая область."), at: 0)
                    service = (step.key, [grant])
                    return .read(.init(key: step.key, tool: step.action.tool, rows: result,
                                       omitted: data.omitted + max(0, data.rows.count - count), completenessUnknown: true))
                case .readMemory(let words):
                    guard readMemory, space.agentMemoryStanding else { return .notExecuted }
                    let query = try AgentMemoryTool.Query(requestID: request.id, goal: goal, words: words, origin: .modelProposal)
                    let preview = try space.agentMemorySearch(query, confidential: false)
                    guard preview.results.available else { return .notExecuted }
                    let selectedCards = preview.results.cards.filter { $0.status == .selectable }.prefix(3).map(\.selection)
                    if selectedCards.isEmpty {
                        return .read(.init(key: step.key, tool: .readMemory, rows: [],
                                           omitted: preview.results.matchedCount, completenessUnknown: true))
                    }
                    let read = try space.prepareAgentMemoryRead(preview, selected: selectedCards, consent: .standing,
                                                               requestID: request.id, goal: goal, confidential: false)
                    memory = (step.key, read)
                    return .read(.init(key: step.key, tool: .readMemory, rows: read.lines.map { .init(text: $0) },
                                       omitted: max(0, preview.results.matchedCount - read.lines.count), completenessUnknown: true))
                case .completeTask, .renameTask, .addProjectStep, .completeProjectStep, .setTaskPriority, .setTaskDeadline:
                    guard permit.basis == .ownerReview, let prepared = existing, prepared.0 == step.key,
                          let title = step.action.argument else { return .notExecuted }
                    defer { space.cancelAgentExistingAction(prepared.1); existing = nil }
                    if prepared.1.candidate.selection.target == .task &&
                        mutatedTaskIDs.contains(prepared.1.candidate.id) { return .notExecuted }
                    let change = try space.confirmAgentExistingAction(prepared.1, requestID: request.id, ordinal: step.key.ordinal, confidential: false)
                    switch change {
                    case .task(let receipt):
                        guard receipt.delivery == .device, receipt.verb == .editTask,
                              let updated = space.record(receipt.target)?.current else { return .uncertain }
                        if case .completeTask = step.action { guard updated.done else { return .uncertain } }
                        if case .renameTask(_, let next) = step.action { guard updated.text == next else { return .uncertain } }
                        if case .setTaskPriority(_, let priority) = step.action { guard updated.priority == AgentExistingAction.domainPriority(priority) else { return .uncertain } }
                        if case .setTaskDeadline(_, let deadline) = step.action { guard updated.due == deadline.date else { return .uncertain } }
                        mutatedTaskIDs.insert(receipt.target)
                        return .committed(.init(key: step.key, tool: step.action.tool, target: receipt.target, operation: receipt.operation, title: title))
                    case .projectStep(let projectID, let revision, let stepID, let actual):
                        guard case .addProjectStep(_, let intended) = step.action, intended == actual,
                              linkedTitle == nil || projectID == linkedID,
                              space.projects(confidential: false).contains(where: { $0.id == projectID && $0.revision == revision && $0.steps.contains(where: { $0.id == stepID && $0.title == actual }) }) else { return .uncertain }
                        expectedOrderedGeneration = space.generation
                        return .committed(.init(key: step.key, tool: .addProjectStep, target: stepID, operation: stepID, title: title))
                    case .projectStepCompleted(let projectID, let revision, let stepID, let actual):
                        guard case .completeProjectStep(_, let intended) = step.action, intended.normalized == actual.normalized,
                              space.projects(confidential: false).contains(where: { $0.id == projectID && $0.revision == revision && $0.steps.contains(where: { $0.id == stepID && $0.title == actual && $0.done }) }) else { return .uncertain }
                        return .committed(.init(key: step.key, tool: .completeProjectStep, target: stepID, operation: stepID, title: title))
                    }
                case .createTask(let title), .createProject(let title):
                    let isProject = step.action.tool == .createProject
                    let review: Workspace.AgentBatchReview
                    do {
                        review = try space.prepareAgentBatch(isProject ? [] : [.init(title: title, fromModel: orderedActions == nil || orderedFromModel)], project: nil,
                                                            newProjectTitle: isProject ? title : nil, confidential: false)
                    } catch { return .notExecuted }
                    defer { space.cancelAgentBatch(review) }
                    guard current(), !Task.isCancelled else { return .notExecuted }
                    let outcome: Workspace.AgentBatchOutcome
                    if permit.basis == .exactOwnerStandingWrite {
                        outcome = try space.confirmAutomaticAgentMission(review, request: .init(goal: ownerGoal, executeRequested: true), confidential: false)
                    } else { outcome = try space.confirmAgentMission(review, confidential: false) }
                    if isProject {
                        guard outcome.projectCreated, let id = outcome.projectID,
                              space.projects(confidential: false).contains(where: { $0.id == id && $0.title == title })
                        else { return .uncertain }
                        if let linkedTitle {
                            guard title == linkedTitle, linkedID == nil else { return .uncertain }
                            linkedID = id
                        }
                        expectedOrderedGeneration = space.generation
                        return .committed(.init(key: step.key, tool: .createProject, target: id, operation: nil, title: title))
                    }
                    guard outcome.receipts.count == 1, let receipt = outcome.receipts.first, receipt.delivery == .device,
                          receipt.verb == .createTask, space.record(receipt.target)?.current?.text == title else { return .uncertain }
                    mutatedTaskIDs.insert(receipt.target)
                    expectedOrderedGeneration = space.generation
                    return .committed(.init(key: step.key, tool: .createTask, target: receipt.target, operation: receipt.operation, title: title))
                case .finish: return .notExecuted
                }
            }, isCurrent: current)
            let result = await agentLoop.run(request, environment: environment)
            guard self.workspace === space, chat.conversationID == chatID, !confidential else { return }
            // Do not surface stale private results if permissions switched
            // while a request was in flight. Real local mutations remain in DB.
            let reply = current() ? result.text + (existingIssue.map { "\nПричина: " + $0 } ?? "") : "Поручение остановлено: разрешения изменились. Проверь журнал локальных операций. Подтверждённых записей: \(result.receipts.count)."
            if current() && orderedActions == nil {
                agentChatContinuation = .init(sourceGoal: previousGoal ?? ownerGoal, profile: profile, dialogue: chatID, expires: Date().addingTimeInterval(900))
            }
            let suffix = current() ? orderedActions.flatMap { AgentOrderedPlan.resumableSuffix($0, outcome: result) } : nil
            let totalNotice = orderedActions != nil && current() ? "\nВсего подтверждено в пакете: \(completedBefore + result.receipts.count)." : ""
            let packetNotice = suffix == nil ? "" : "\nДля продолжения оставшихся шагов в этом чате: «Автопилот: продолжить пакет». Все дальнейшие записи по-прежнему требуют подтверждения."
            let finalBoundary = orderedFromCloud ? "\n\n" + orderedCloudName + " получил только отдельно подтверждённую цель. Локальные сведения и результаты записи не отправлялись. Внешние сервисы не изменялись." : "\n\nОблачный чат не получил данные. Внешние сервисы не изменялись."
            chat.localReply(ownerGoal, "Локальный агент · " + (orderedActions != nil ? (orderedFromModel ? (orderedFromCloud ? "пакет с предложением " + orderedCloudName : "пакет с локальным планом модели") : "точный пакет без модели") : exactEdit ? "точная команда без модели" : selected.title) + "\n\n" + reply + totalNotice + packetNotice +
                            finalBoundary)
            if let suffix, let exchange = chat.exchanges.last?.id {
                agentOrderedCheckpoint = .init(remaining: suffix, fromModel: orderedFromModel, fromCloud: orderedFromCloud, cloudName: orderedFromCloud ? orderedCloudName : nil, linkedProjectTitle: linkedTitle, linkedProjectID: linkedID, registration: selectedRegistration, authorizationSession: selectedAuthorizationSession, goal: orderedSource,
                    completed: completedBefore + result.receipts.count, profile: profile, dialogue: chatID,
                    provider: selectedChat, session: selectedSession, model: selectedModelID, generation: space.generation,
                    grants: startingGrants, lastExchange: exchange, expires: Date().addingTimeInterval(900))
            }
        }
    }

    func cancelAgentChat() {
        cancelRemoteAgentGoal()
        cancelRemoteOrderedPacket()
        agentLoop.cancel()
        agentChatReview.resolve(false)
        agentExistingReview.resolve(nil)
        agentChatTask?.cancel()
    }
}
