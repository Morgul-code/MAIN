import Foundation
import MainCore
import MainDomain

extension Client {
    /// An explicit owner work request in the normal composer. The chat
    /// stays on its current provider; tool orchestration is labelled local
    /// and never sends workspace data to the selected cloud provider.
    func startAgentChat(_ command: AgentChatCommand) {
        guard !locked, let space = workspace, !space.networked, !confidential, !inLab, mode != .demo else {
            actionMessage = "Локальный агент недоступен в этом режиме. Ничего не отправлено."; return
        }
        let goal = command.goal, profile = space.navigationIdentity, chatID = chat.conversationID
        let selected = local.model, selectedChat = chat.provider, startingGrants = space.grants
        let useLocalContext = space.agentUseLocalContext
        let readTasks = useLocalContext && space.grants.tasks
        let readProjects = space.agentLoopProjectRead
        let explicitMemory = goal.range(of: #"(?i)\b(?:учти|используй|посмотри|найди|возьми|прочитай)\b[^\n]{0,40}\bпамят\w*"#,
                                        options: .regularExpression) != nil
        let readMemory = explicitMemory && space.agentMemoryStanding && space.grants.memory
        let auto = space.agentAutoLocalCreation
        var tools: Set<AgentLoopTool> = [.finish]
        if readTasks { tools.formUnion([.readToday, .readTasks]) }
        if readProjects { tools.insert(.readProjects) }
        if readMemory { tools.insert(.readMemory) }
        if command.executeRequested && space.grants.tasks { tools.insert(.createTask) }
        if command.executeRequested && AgentMissionDraft.explicitlyRequestsProject(goal) { tools.insert(.createProject) }
        if explicitMemory && !readMemory {
            chat.localReply("Поручение MAIN", "Для работы с памятью включи постоянное локальное разрешение в настройках агента. Запрос модели не отправлен.")
            return
        }
        if tools == [.finish] {
            chat.localReply("Поручение MAIN", "Включи доступ к задачам или проектам в настройках агента. Обычная модель не получила этот запрос.")
            return
        }

        // Only literal, date-free user actions may use standing write consent.
        // Generated tasks are reviewed individually inline; nothing read from
        // memory or a tool result may expand the owner's authority.
        var exact = Set<AgentLoopAction>()
        if auto, command.executeRequested, let literal = try? AgentMissionDraft.literalPlan(goal) {
            for step in literal.steps where step.destination == .task && step.deadline.isEmpty && step.start.isEmpty && step.duration.isEmpty {
                exact.insert(.createTask(title: step.title))
            }
            if let title = literal.projectTitle { exact.insert(.createProject(title: title)) }
            exact = exact.filter { tools.contains($0.tool) }
        }
        guard let request = try? AgentLoopRequest(scope: profile, goal: goal, tools: tools,
                                                  exactStandingWrites: exact,
                                                  allowStandingMemory: readMemory) else {
            chat.localReply("Поручение MAIN", "Цель или параметры поручения недопустимы. Ничего не отправлено."); return
        }
        voice.willSubmit(goal)
        chat.draft = ""
        localTaskNavigation = nil; conversation = Conversation()
        agentChatStatus = "Локальный агент · подключаю " + selected.title
        agentChatTask = Task { @MainActor in
            var snapshot: (AgentLoopKey, Workspace.AgentChatReadSnapshot)?
            var memory: (AgentLoopKey, Workspace.AgentMemoryRead)?
            defer {
                if let memory { space.finishAgentMemoryRead(memory.1) }
                agentChatReview.resolve(false)
                agentChatStatus = nil; agentChatTask = nil
            }
            func current() -> Bool {
                self.workspace === space && space.navigationIdentity == profile &&
                    chat.conversationID == chatID && chat.provider === selectedChat &&
                    local.model == selected && !confidential && !inLab && !space.networked &&
                    space.grants == startingGrants && space.agentUseLocalContext == useLocalContext &&
                    space.agentLoopProjectRead == readProjects && space.agentAutoLocalCreation == auto &&
                    (!readMemory || space.agentMemoryStanding)
            }
            do {
                try await connectLocal()
                try Task.checkCancellation()
                guard current() else { return }
            } catch {
                if self.workspace === space, chat.conversationID == chatID, !confidential {
                    chat.localReply(goal, Task.isCancelled ? "Локальный агент остановлен." :
                        "Локальная Qwen недоступна. Ни данные, ни действия не передавались облачной модели. " + local.connectionDetail)
                }
                return
            }
            let environment = AgentLoopEnvironment(propose: { [self] input in
                guard current() else { throw Failure.cancelled }
                agentChatStatus = "Локальный агент · выбираю следующий инструмент"
                let read = snapshot
                let memoryRead = memory
                if let read, input.latestObservationKey != read.0 { throw Failure.denied }
                if let memoryRead, input.latestObservationKey != memoryRead.0 || input.latestObservationTool != .readMemory { throw Failure.denied }
                defer {
                    if let memoryRead { space.finishAgentMemoryRead(memoryRead.1) }
                    memory = nil; snapshot = nil
                }
                return try await local.proposeAgentLoop(input, valid: {
                    current() && (read.map { space.isAgentChatReadCurrent($0.1, confidential: false) } ?? true) &&
                    (memoryRead.map { space.isAgentMemoryReadCurrent($0.1, requestID: request.id, goal: goal, confidential: false) } ?? true)
                }, authorizeDispatch: {
                    memoryRead.map { space.consumeAgentMemoryDispatch($0.1, requestID: request.id, goal: goal, confidential: false) } ?? true
                })
            }, authorize: { [self] step in
                guard current() else { return .cancelled }
                agentChatStatus = "Локальный агент · " + step.action.tool.label
                switch step.action {
                case .readToday, .readTasks:
                    guard readTasks, space.agentUseLocalContext else { return .denied }
                    return .permit(.init(step: step, basis: .standingRead))
                case .readProjects:
                    guard readProjects, space.agentLoopProjectRead else { return .denied }
                    return .permit(.init(step: step, basis: .standingRead))
                case .readMemory:
                    guard readMemory, space.agentMemoryStanding else { return .denied }
                    return .permit(.init(step: step, basis: .standingMemoryRead))
                case .createTask, .createProject:
                    guard command.executeRequested else { return .denied }
                    if auto, space.agentAutoLocalCreation, exact.contains(step.action), !step.hasReadData {
                        return .permit(.init(step: step, basis: .exactOwnerStandingWrite))
                    }
                    guard await agentChatReview.ask(step), current() else { return .denied }
                    return .permit(.init(step: step, basis: .ownerReview))
                case .finish: return .denied
                }
            }, execute: { [self] step, permit in
                guard current(), !Task.isCancelled else { return .notExecuted }
                switch step.action {
                case .readToday, .readTasks, .readProjects:
                    let kind: Workspace.AgentChatReadScope = step.action == .readToday ? .today : step.action == .readTasks ? .tasks : .projects
                    let read = try space.agentChatRead(kind, confidential: false)
                    snapshot = (step.key, read)
                    return .read(.init(key: step.key, tool: step.action.tool,
                                       rows: read.lines.map { .init(text: $0) }, completenessUnknown: true))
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
                case .createTask(let title), .createProject(let title):
                    let isProject = step.action.tool == .createProject
                    let review: Workspace.AgentBatchReview
                    do {
                        review = try space.prepareAgentBatch(isProject ? [] : [.init(title: title, fromModel: true)], project: nil,
                                                            newProjectTitle: isProject ? title : nil, confidential: false)
                    } catch { return .notExecuted }
                    defer { space.cancelAgentBatch(review) }
                    guard current(), !Task.isCancelled else { return .notExecuted }
                    let outcome: Workspace.AgentBatchOutcome
                    if permit.basis == .exactOwnerStandingWrite {
                        outcome = try space.confirmAutomaticAgentMission(review, request: .init(goal: goal, executeRequested: true), confidential: false)
                    } else { outcome = try space.confirmAgentMission(review, confidential: false) }
                    if isProject {
                        guard outcome.projectCreated, let id = outcome.projectID,
                              space.projects(confidential: false).contains(where: { $0.id == id && $0.title == title })
                        else { return .uncertain }
                        return .committed(.init(key: step.key, tool: .createProject, target: id, operation: nil, title: title))
                    }
                    guard outcome.receipts.count == 1, let receipt = outcome.receipts.first, receipt.delivery == .device,
                          receipt.verb == .createTask, space.record(receipt.target)?.current?.text == title else { return .uncertain }
                    return .committed(.init(key: step.key, tool: .createTask, target: receipt.target, operation: receipt.operation, title: title))
                case .finish: return .notExecuted
                }
            }, isCurrent: current)
            let result = await agentLoop.run(request, environment: environment)
            guard self.workspace === space, chat.conversationID == chatID, !confidential else { return }
            // Do not surface stale private results if permissions switched
            // while a request was in flight. Real local mutations remain in DB.
            let reply = current() ? result.text : "Поручение остановлено: разрешения изменились. Проверь журнал локальных операций. Подтверждённых записей: \(result.receipts.count)."
            chat.localReply(goal, "Локальный агент · " + selected.title + "\n\n" + reply +
                            "\n\nОблачный чат не получил данные. Внешние сервисы не изменялись.")
        }
    }

    func cancelAgentChat() {
        agentLoop.cancel()
        agentChatReview.resolve(false)
        agentChatTask?.cancel()
    }
}
